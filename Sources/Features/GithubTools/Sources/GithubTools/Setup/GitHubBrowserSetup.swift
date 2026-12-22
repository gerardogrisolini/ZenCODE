import FeatureKit
import Foundation
import ToolCore

#if os(macOS)
/// Drives the browser-based GitHub setup flow entirely inside the feature
/// process: a loopback page where the token is pasted, validated against the
/// GitHub REST API, and stored for the next GitHub tool call. No terminal
/// (`/dev/tty`) prompt is used, which is what makes it work while running as a
/// tool subprocess.
enum GitHubBrowserSetup {
    struct Accepted: Sendable {
        let apiToken: String
        let accountName: String
    }

    /// Returns the connected account name.
    static func authenticate() async throws -> String {
        let server = try FeatureSetupServer(form: FeatureSetupForm<Accepted>(
            form: { error, _, formToken in GitHubSetupPage.form(error: error, formToken: formToken) },
            success: {
                FeatureSetupPage.success(
                    title: "GitHub Connected", heading: "GitHub connected", detail: "Signed in as \($0.accountName)."
                )
            },
            notFound: FeatureSetupPage.notFound(flow: "GitHub setup"),
            foreignSubmissionMessage: "The submission did not come from this GitHub setup page. Reload the page and try again.",
            busyMessage: "A GitHub setup submission is already being validated. Please wait.",
            failure: { failure in
                failure == .timedOut
                    ? GitHubToolsError.browserSetupTimedOut
                    : GitHubToolsError.browserSetupFailed(failure.message(service: "GitHub"))
            },
            validate: { await validate(token: $0["token"]) }
        ))
        let accepted = try await server.run(timeout: 600) { url in
            FeatureConsole.writeError("GitHub setup: complete the connection in your browser.")
            FeatureConsole.writeError("If the browser does not open, visit: \(url.absoluteString)")
            FeatureBrowserLauncher.open(url)
        }
        try GitHubCredentialStore.save(accepted.apiToken)
        return accepted.accountName
    }

    private static func validate(token: String?) async -> Result<Accepted, FeatureSetupValidationError> {
        guard let token = token?.nilIfBlank else {
            return .failure(FeatureSetupValidationError(message: "Paste a GitHub token."))
        }
        do {
            return .success(Accepted(apiToken: token, accountName: try await GitHubSetupRunner.validate(token: token)))
        } catch {
            // The message comes from the redacting client; replace the token defensively anyway.
            let message = error.localizedDescription.replacingOccurrences(of: token, with: "[redacted]")
            return .failure(FeatureSetupValidationError(message: message))
        }
    }
}

private enum GitHubSetupPage {
    private static let tokenURL = "https://github.com/settings/personal-access-tokens"
    private static let classicTokenURL = "https://github.com/settings/tokens"

    static func form(error: String?, formToken: String) -> String {
        FeatureSetupPage.render(
            title: "Connect GitHub",
            body: """
            <h1>Connect GitHub</h1>
            <p class="subtitle">Store a GitHub token for the ZenCODE GitHub tools.</p>
            \(FeatureSetupPage.errorBanner(error))
            <form method="POST" action="/">
              <input type="hidden" name="state" value="\(FeatureSetupPage.escape(formToken))">
              <label for="token">GitHub personal access token</label>
              <input id="token" name="token" type="password" placeholder="Paste your token" autocomplete="off" required autofocus>
              <p class="hint">Create a <a href="\(tokenURL)" target="_blank" rel="noopener">fine-grained token</a> \
              (repository permissions: Contents, Pull requests, Issues, Actions, Workflows as needed) or a \
              <a href="\(classicTokenURL)" target="_blank" rel="noopener">classic token</a> with the <code>repo</code> \
              and <code>workflow</code> scopes, then paste it here. The token is stored locally with owner-only \
              permissions and is never shown to the model.</p>

              <button type="submit">Connect</button>
            </form>
            """
        )
    }
}
#endif
