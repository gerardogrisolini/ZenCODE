import Foundation
import ToolCore

/// What `GET /user` (and, when available, `GET /personal_access_tokens/self`)
/// say about a token. Never contains the token itself.
struct GitLabValidatedLogin: Sendable, Equatable {
    let username: String
    let name: String?
    /// Scopes of a personal access token; nil when the instance or the token
    /// type does not expose them.
    let scopes: [String]?
    /// Expiry date (`YYYY-MM-DD`) of a personal access token, when it has one.
    let expiresAt: String?

    var summary: String {
        var parts: [String] = []
        if let scopes { parts.append("scopes: \(scopes.isEmpty ? "none" : scopes.joined(separator: ", "))") }
        if let expiresAt { parts.append("expires \(expiresAt)") }
        return parts.isEmpty ? "" : " (\(parts.joined(separator: "; ")))"
    }
}

enum GitLabSetupRunner {
    /// `--setup` entry point for running the flow from a terminal, for the
    /// project of the current directory.
    static func run() async -> Int32 {
        do {
            let context = FeatureContextShim.current()
            writeLine(try await configure(runtime: context, url: nil), stderr: true)
            return 0
        } catch {
            writeLine("", stderr: true)
            writeLine("ZenCODE: \(error.localizedDescription)", stderr: true)
            return 1
        }
    }

    /// Validates a candidate token against `GET <base>/api/v4/user`; scopes
    /// and expiry come from `GET /personal_access_tokens/self` when possible.
    static func validate(
        instance: GitLabInstance,
        token: String,
        transport: any GitLabTransport
    ) async throws -> GitLabValidatedLogin {
        let client = GitLabClient(
            instance: instance, token: GitLabToken(value: token, source: .projectBinding), transport: transport
        )
        let user = try await client.json(GitLabRequest("GET", "/user"))
        guard let username = user.str("username")?.nilIfBlank else {
            throw GitLabToolsError.invalidConfiguration(
                "\(instance.baseURL) did not return a GitLab account for this token. Check the instance URL."
            )
        }
        let details = try? await client.json(GitLabRequest("GET", "/personal_access_tokens/self"))
        return login(username: username, name: user.str("name")?.nilIfBlank, tokenDetails: details)
    }

    static func login(username: String, name: String?, tokenDetails: JSONValue?) -> GitLabValidatedLogin {
        let hasScopes = tokenDetails?.at("scopes")?.arrayValue != nil
        return GitLabValidatedLogin(
            username: username,
            name: name,
            scopes: hasScopes ? tokenDetails?.list("scopes").compactMap(\.stringValue) : nil,
            expiresAt: tokenDetails?.str("expires_at")?.nilIfBlank
        )
    }

    /// The instance URL shown when the setup form opens: the `url` argument,
    /// otherwise the host of the `origin` remote, otherwise gitlab.com.
    static func prefilledURL(explicit: String?, originURL: String?) throws -> String {
        if let explicit = explicit?.nilIfBlank {
            return try GitLabInstance.parse(explicit).baseURL
        }
        if let origin = originURL?.nilIfBlank, let remote = GitLabRemote.parse(origin),
           let instance = try? GitLabInstance.parse(remote.suggestedInstanceURL) {
            return instance.baseURL
        }
        return GitLabInstance.gitlabCom.baseURL
    }

    /// On macOS the user enters instance URL and token in a local browser
    /// page. Elsewhere both come from the environment. Either way they are
    /// validated first and then bound to the current project only.
    static func configure(runtime: GLRuntime, url: String?) async throws -> String {
        #if os(macOS)
        let context = GitLabSetupPageContext(
            projectName: runtime.project.name,
            workingDirectory: runtime.project.workingDirectory.path,
            projectKey: runtime.project.key,
            prefilledURL: try prefilledURL(explicit: url, originURL: runtime.originURL())
        )
        let result = try await GitLabBrowserSetup.authenticate(
            context: context, project: runtime.project, store: runtime.store, transport: runtime.transport
        )
        return boundMessage(instance: result.instance, login: result.login, runtime: runtime)
        #else
        return try await configureFromEnvironment(runtime: runtime, url: url)
        #endif
    }

    /// Headless path (Linux): `ZENCODE_GITLAB_URL` (default gitlab.com) plus
    /// `ZENCODE_GITLAB_TOKEN`/`GITLAB_TOKEN`.
    static func configureFromEnvironment(runtime: GLRuntime, url: String?) async throws -> String {
        guard let token = GitLabCredentialResolver.environmentToken(runtime.environment) else {
            throw GitLabToolsError.setupUnavailable(
                "The browser setup page is available on macOS only. On this platform set ZENCODE_GITLAB_URL "
                    + "(default https://gitlab.com) and ZENCODE_GITLAB_TOKEN or GITLAB_TOKEN in the environment that "
                    + "launches ZenCODE, then call gitlab.setup again to bind them to this project."
            )
        }
        // The instance comes from the environment only. The `url` argument is
        // chosen by the model and no human reviews it on this path, so it must
        // never decide where an environment token is sent.
        let instance = try GitLabCredentialResolver.environmentInstance(runtime.environment)
        if let explicit = url?.nilIfBlank, (try? GitLabInstance.parse(explicit)) != instance {
            throw GitLabToolsError.setupUnavailable(
                "Without the browser page the instance is taken from ZENCODE_GITLAB_URL (currently \(instance.baseURL)), "
                    + "not from the url argument. Set ZENCODE_GITLAB_URL in the environment that launches ZenCODE."
            )
        }
        let login = try await validate(instance: instance, token: token.value, transport: runtime.transport)
        try runtime.store.save(instance: instance, username: login.username, token: token.value, project: runtime.project)
        return boundMessage(instance: instance, login: login, runtime: runtime)
            + " The token was read from the \(token.source.label)."
    }

    private static func boundMessage(instance: GitLabInstance, login: GitLabValidatedLogin, runtime: GLRuntime) -> String {
        "GitLab connected as @\(login.username) on \(instance.baseURL)\(login.summary). The login is bound to project "
            + "\"\(runtime.project.name)\" (key \(runtime.project.key)) only; instance URL and token are stored in "
            + ((try? runtime.store.directoryURL(projectKey: runtime.project.key).path) ?? "the project binding store") + "."
    }

    /// Local description of the binding of the current project; no network.
    static func status(runtime: GLRuntime) -> String {
        var lines = ["Project: \(runtime.project.name) (key \(runtime.project.key))",
                     "Working directory: \(runtime.project.workingDirectory.path)"]
        switch runtime.binding {
        case let .valid(binding):
            lines.append("Binding: present")
            lines.append("Instance: \(binding.instance.baseURL)")
            lines.append("User: @\(binding.configuration.username)")
            lines.append("Saved: \(GitLabRenderer.short(binding.configuration.savedAt)) from \(binding.configuration.workingDirectory)")
            if let directory = try? runtime.store.directoryURL(projectKey: runtime.project.key) {
                lines.append("Store: \(directory.path) (config.json + token, owner-only)")
            }
        case let .invalid(reason):
            lines.append("Binding: not valid — \(reason) It is not used. Run gitlab.setup to bind the project again.")
        case .none:
            lines.append("Binding: none for this project.")
            if let instance = try? GitLabCredentialResolver.environmentInstance(runtime.environment) {
                let token = GitLabCredentialResolver.environmentToken(runtime.environment)
                lines.append("Fallback: \(instance.baseURL) with "
                    + (token.map { "the token from the \($0.source.label)" } ?? "no token (public, read-only calls)") + ".")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Removes the binding of the current project only.
    static func clear(runtime: GLRuntime) throws -> String {
        let removed = try runtime.store.clear(projectKey: runtime.project.key)
        let scope = "project \"\(runtime.project.name)\" (key \(runtime.project.key))"
        return removed
            ? "The GitLab binding of \(scope) was removed. Bindings of other projects and environment variables are unaffected."
            : "There is no GitLab binding for \(scope); nothing was removed."
    }
}

/// Builds a runtime for the `--setup` command-line entry point.
enum FeatureContextShim {
    static func current() -> GLRuntime {
        let environment = ProcessInfo.processInfo.environment
        let workingDirectory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let project = GitLabProjectIdentity(workingDirectory: workingDirectory)
        let store = GitLabBindingStore()
        return GLRuntime(
            project: project,
            store: store,
            binding: store.load(projectKey: project.key),
            transport: GitLabURLSessionTransport(),
            originURL: { GitLabProjectResolver.originURL(workingDirectory: workingDirectory, environment: environment) },
            environment: environment
        )
    }
}
