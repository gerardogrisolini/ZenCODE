import FeatureKit
import Foundation
import ToolCore

#if os(macOS)
/// Drives the browser-based GitLab setup flow entirely inside the feature
/// process: a loopback page where the instance URL and the personal access token
/// are entered, validated against that instance, and saved as the binding of the
/// current project. No terminal (`/dev/tty`) prompt is used, which is what makes
/// it work while running as a tool subprocess.
enum GitLabBrowserSetup {
    struct Accepted: Sendable {
        let instance: GitLabInstance
        let apiToken: String
        let login: GitLabValidatedLogin
    }

    /// `prefilledURL` is the non-secret instance URL shown when the form opens.
    static func authenticate(runtime: GLRuntime, prefilledURL: String) async throws -> Accepted {
        let page = GitLabSetupPage(project: runtime.project)
        let server = try FeatureSetupServer(form: FeatureSetupForm<Accepted>(
            // The submitted URL (not secret) is shown again; the token never is.
            form: { error, submitted, formToken in
                page.form(url: submitted?["url"]?.nilIfBlank ?? prefilledURL, error: error, formToken: formToken)
            },
            success: { page.success(accountName: $0.login.username, instanceURL: $0.instance.baseURL) },
            notFound: FeatureSetupPage.notFound(flow: "GitLab setup"),
            foreignSubmissionMessage: "The submission did not come from this GitLab setup page. Reload the page and try again.",
            busyMessage: "A GitLab setup submission is already being validated. Please wait.",
            failure: { failure in
                failure == .timedOut
                    ? GitLabToolsError.browserSetupTimedOut
                    : GitLabToolsError.browserSetupFailed(failure.message(service: "GitLab"))
            },
            validate: { await validate(url: $0["url"] ?? "", token: $0["token"], transport: runtime.transport) }
        ))
        let accepted = try await server.run(timeout: 600) { url in
            FeatureConsole.writeError("GitLab setup: complete the connection in your browser.")
            FeatureConsole.writeError("If the browser does not open, visit: \(url.absoluteString)")
            FeatureBrowserLauncher.open(url)
        }
        try runtime.store.save(
            instance: accepted.instance,
            username: accepted.login.username,
            token: accepted.apiToken,
            project: runtime.project
        )
        return accepted
    }

    private static func validate(
        url: String,
        token: String?,
        transport: any FeatureHTTPTransport
    ) async -> Result<Accepted, FeatureSetupValidationError> {
        let instance: GitLabInstance
        do {
            instance = try GitLabInstance.parse(url)
        } catch {
            return .failure(FeatureSetupValidationError(message: error.localizedDescription))
        }
        guard let token = token?.nilIfBlank else {
            return .failure(FeatureSetupValidationError(message: "Paste a GitLab personal access token."))
        }
        do {
            let login = try await GitLabSetupRunner.validate(instance: instance, token: token, transport: transport)
            return .success(Accepted(instance: instance, apiToken: token, login: login))
        } catch {
            // The message comes from the redacting client; replace the token defensively anyway.
            let message = error.localizedDescription.replacingOccurrences(of: token, with: "[redacted]")
            return .failure(FeatureSetupValidationError(message: message))
        }
    }
}
#endif
