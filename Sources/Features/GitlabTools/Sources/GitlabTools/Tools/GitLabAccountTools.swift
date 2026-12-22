import FeatureKit
import Foundation
import ToolCore

struct GitLabAuthStatusTool: GitLabTool {
    static let spec = FeatureToolSpec(
        "gitlab.authStatus",
        "Reports how the GitLab tools are authenticated for the project of the working directory: project name and key, the GitLab instance in use, where the credential comes from (project binding or environment), the user, token scopes and expiry when available, the instance version, and the default GitLab project. Warns when the origin remote points to another host. Never returns the token.",
        usesProject: false,
        title: "GitLab account", action: "Status", kind: .inspect
    )

    func perform(_: FeatureArguments, _ runtime: GLRuntime) async throws -> String {
        var lines = ["Project: \(runtime.project.name) (key \(runtime.project.key))",
                     "Working directory: \(runtime.project.workingDirectory.path)"]
        let credential: GitLabCredential
        do {
            credential = try runtime.credential()
        } catch {
            lines.append("GitLab auth: \(error.localizedDescription)")
            return lines.joined(separator: "\n")
        }
        let client = try runtime.client()
        lines.append("Instance: \(credential.instance.baseURL)")
        lines.append("Credential source: \(credential.source.label)")
        if case let .valid(binding) = runtime.binding {
            lines.append("Binding saved: \(GitLabRenderer.short(binding.configuration.savedAt)) for @\(binding.configuration.username)")
            if binding.configuration.workingDirectory != runtime.project.workingDirectory.path {
                lines.append("Note: this binding was saved from \(binding.configuration.workingDirectory); projects are "
                    + "identified by folder name, so folders with the same name share one binding.")
            }
        }
        if credential.token != nil {
            do {
                let user = try await client.json(GitLabRequest("GET", "/user"))
                let name = user.str("name").map { " (\($0))" } ?? ""
                lines.append("GitLab auth: authenticated as @\(user.str("username") ?? "unknown")\(name)")
                let details = try? await client.json(GitLabRequest("GET", "/personal_access_tokens/self"))
                let login = GitLabSetupRunner.login(username: user.str("username") ?? "", name: nil, tokenDetails: details)
                if let scopes = login.scopes {
                    lines.append("Scopes: \(scopes.isEmpty ? "none" : scopes.joined(separator: ", "))")
                } else {
                    lines.append("Scopes: not reported (not a personal access token, or GitLab older than 15.5)")
                }
                lines.append("Token expiry: \(login.expiresAt ?? (details == nil ? "not reported" : "none set"))")
            } catch let GitLabToolsError.api(status, message) {
                lines.append("GitLab auth: the token was rejected (HTTP \(status) \(message))")
            } catch {
                lines.append("GitLab auth: \(error.localizedDescription)")
            }
        } else {
            lines.append("GitLab auth: no token for this project; only public, read-only calls work.")
            lines.append(GitLabSetupGuidance.instruction)
        }
        if let version = try? await client.json(GitLabRequest("GET", "/version")), let number = version.str("version") {
            lines.append("Instance version: \(number)" + (version.str("revision").map { " (revision \($0))" } ?? ""))
        } else {
            lines.append("Instance version: not available" + (credential.token == nil ? " (GitLab requires a token for /version)" : ""))
        }
        let origin = runtime.originURL()?.nilIfBlank
        if let project = try? GitLabProjectResolver.resolve(explicit: nil, instance: credential.instance, originURL: { origin }) {
            lines.append("Default GitLab project: \(project.display) (origin remote of the working directory)")
        } else {
            lines.append("Default GitLab project: none detected; pass project=\"group/name\" or a numeric id.")
        }
        if let origin, let remote = GitLabRemote.parse(origin), !remote.hostMatches(credential.instance) {
            lines.append("Warning: the origin remote points to \(remote.host), not to the instance in use "
                + "(\(credential.instance.authority)). Calls go to \(credential.instance.baseURL); "
                + "run gitlab.setup to bind this project to another instance.")
        }
        return lines.joined(separator: "\n")
    }
}

struct GitLabSetupTool: GitLabTool {
    static let spec = FeatureToolSpec(
        "gitlab.setup",
        "Manages the GitLab login of the current project (the project of the working directory) without exposing the token to the model. action=configure (default) opens a local browser page on macOS where the user enters the instance URL (gitlab.com or a company instance) and pastes a personal access token; both are validated against that instance and saved for this project only; it waits up to 10 minutes for the user. On Linux it validates ZENCODE_GITLAB_URL with ZENCODE_GITLAB_TOKEN or GITLAB_TOKEN and binds them to the project. action=status shows the saved binding without network access. action=clear removes the binding of this project only. Never pass a token as an argument and never ask the user for it in chat.",
        params: [
            FeatureToolParameter("action", .string, "configure (default), status, or clear.", allowed: ["configure", "status", "clear"]),
            FeatureToolParameter("url", .string, "Optional, not secret: instance URL to pre-fill in the form, for example https://gitlab.example.com. Defaults to the host of the origin remote, otherwise https://gitlab.com.")
        ],
        usesProject: false,
        title: "GitLab account", action: "Setup", kind: .manage, target: ["action"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GLRuntime) async throws -> String {
        switch try args.choice("action", ["configure", "status", "clear"]) ?? "configure" {
        case "clear":
            return try GitLabSetupRunner.clear(runtime: runtime)
        case "status":
            return GitLabSetupRunner.status(runtime: runtime)
        default:
            return try await GitLabSetupRunner.configure(runtime: runtime, url: args.string("url"))
        }
    }
}

struct GitLabProjectGetTool: GitLabTool {
    static let spec = FeatureToolSpec(
        "gitlab.projectGet",
        "Shows a GitLab project: id, description, visibility, default branch, counters, topics, merge settings, and the access level of the current token.",
        title: "GitLab project", action: "Read", target: ["project"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GLRuntime) async throws -> String {
        let project = try runtime.gitlabProject(args)
        let client = try runtime.client()
        let json = try await client.json(GitLabRequest("GET", project.apiPath))
        return GitLabRenderer.projectDetail(json, fallback: project.display) + "\nInstance: \(client.instance.baseURL)"
    }
}
