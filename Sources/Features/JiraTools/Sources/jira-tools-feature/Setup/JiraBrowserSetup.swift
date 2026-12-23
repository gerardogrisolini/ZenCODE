import FeatureKit
import Foundation
import ToolCore

/// Result of a successful Jira setup: the stored configuration, the validated
/// API token, and the resolved account display name.
struct JiraAuthenticatedConfiguration: Sendable {
    let configuration: JiraStoredConfiguration
    let apiToken: String
    let accountName: String

    /// Checks the credentials against the Jira REST API without changing local state.
    init(configuration: JiraStoredConfiguration, apiToken: String) async throws {
        self.configuration = configuration
        self.apiToken = apiToken
        self.accountName = try await JiraRESTService(configuration: configuration, apiToken: apiToken).validateCredentials()
    }

    func persist() throws {
        try JiraConfigurationStore.save(configuration)
        try JiraCredentialStore.save(apiToken, account: configuration.credentialAccount)
    }
}

#if os(macOS)
/// Drives the browser-based Jira setup flow entirely inside the feature process:
/// a loopback page where the Jira site URL, Atlassian email and API token are
/// entered, validated against the Jira REST API, and stored for the next Jira
/// tool call. No terminal (`/dev/tty`) prompt is used, which is what makes it
/// work while running as a tool subprocess.
enum JiraBrowserSetup {
    static func authenticate(
        reason: JiraAuthenticationReason,
        defaults: JiraStoredConfiguration?
    ) async throws -> JiraAuthenticatedConfiguration {
        let server = try FeatureSetupServer(form: FeatureSetupForm<JiraAuthenticatedConfiguration>(
            form: { error, submitted, formToken in
                JiraSetupPage.form(
                    reason: reason,
                    error: error,
                    site: submitted.map { $0["site"] ?? "" } ?? defaults?.siteURLString ?? "",
                    email: submitted.map { $0["email"] ?? "" } ?? defaults?.email ?? "",
                    formToken: formToken
                )
            },
            success: {
                FeatureSetupPage.success(
                    title: "Jira Connected", heading: "Jira connected", detail: "Signed in as \($0.accountName)."
                )
            },
            notFound: FeatureSetupPage.notFound(flow: "Jira setup"),
            foreignSubmissionMessage: "The submission did not come from this Jira setup page. Reload the page and try again.",
            busyMessage: "A Jira setup submission is already being validated. Please wait.",
            failure: { failure in
                failure == .timedOut
                    ? JiraToolsError.browserSetupTimedOut
                    : JiraToolsError.browserSetupFailed(failure.message(service: "Jira"))
            },
            validate: { await validate(site: $0["site"], email: $0["email"], token: $0["token"]) }
        ))
        let accepted = try await server.run(timeout: 600) { url in
            FeatureConsole.writeError("Jira setup: complete the connection in your browser.")
            FeatureConsole.writeError("If the browser does not open, visit: \(url.absoluteString)")
            FeatureBrowserLauncher.open(url)
        }
        try accepted.persist()
        return accepted
    }

    private static func validate(
        site: String?,
        email: String?,
        token: String?
    ) async -> Result<JiraAuthenticatedConfiguration, FeatureSetupValidationError> {
        guard let site = site?.nilIfBlank else {
            return .failure(FeatureSetupValidationError(message: "Enter the Jira site URL."))
        }
        guard let email = email?.nilIfBlank else {
            return .failure(FeatureSetupValidationError(message: "Enter your Atlassian email."))
        }
        guard let token = token?.nilIfBlank else {
            return .failure(FeatureSetupValidationError(message: "Enter your Atlassian API token."))
        }
        do {
            let configuration = try JiraStoredConfiguration(siteURLString: site, email: email)
            return .success(try await JiraAuthenticatedConfiguration(configuration: configuration, apiToken: token))
        } catch {
            return .failure(FeatureSetupValidationError(message: error.localizedDescription))
        }
    }
}

private enum JiraSetupPage {
    private static let apiTokenURL = "https://id.atlassian.com/manage-profile/security/api-tokens"

    static func form(reason: JiraAuthenticationReason, error: String?, site: String, email: String, formToken: String) -> String {
        let escape = FeatureSetupPage.escape
        return FeatureSetupPage.render(
            title: "Connect Jira",
            body: """
            <h1>Connect Jira</h1>
            <p class="subtitle">\(escape(reason.message))</p>
            \(FeatureSetupPage.errorBanner(error))
            <form method="POST" action="/">
              <input type="hidden" name="state" value="\(escape(formToken))">
              <label for="site">Jira site URL</label>
              <input id="site" name="site" type="url" placeholder="https://your-domain.atlassian.net" value="\(escape(site))" required autofocus>

              <label for="email">Atlassian email</label>
              <input id="email" name="email" type="email" placeholder="you@example.com" value="\(escape(email))" required>

              <label for="token">Atlassian API token</label>
              <input id="token" name="token" type="password" placeholder="Paste your API token" autocomplete="off" required>
              <p class="hint">Need a token? <a href="\(apiTokenURL)" target="_blank" rel="noopener">Create an API token</a>, then paste it here.</p>

              <button type="submit">Connect</button>
            </form>
            """
        )
    }
}
#endif
