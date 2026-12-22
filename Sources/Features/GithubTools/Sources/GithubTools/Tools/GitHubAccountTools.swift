import FeatureKit
import Foundation
import ToolCore

struct GitHubAuthStatusTool: GitHubTool {
    static let spec = FeatureToolSpec(
        "github.authStatus",
        "Reports how the GitHub tools are authenticated: account login, where the token comes from, its OAuth scopes (from X-OAuth-Scopes), rate limits, and the default repository of the working directory. Never returns the token.",
        usesRepo: false,
        title: "GitHub account", action: "Status", kind: .inspect
    )

    func perform(_: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        var lines: [String] = []
        if let token = runtime.client.token {
            do {
                let response = try await runtime.client.send(GitHubRequest("GET", "/user"))
                let user = response.json ?? .null
                let name = user.str("name").map { " (\($0))" } ?? ""
                lines.append("GitHub auth: authenticated as @\(user.str("login") ?? "unknown")\(name)")
                lines.append("Token source: \(token.source.label)")
                if let scopes = response.headers["x-oauth-scopes"] {
                    lines.append("Scopes: \(scopes.nilIfBlank ?? "none granted")")
                } else {
                    lines.append("Scopes: not reported (fine-grained or app token; permissions are set per repository)")
                }
                if let expiration = response.headers["github-authentication-token-expiration"] {
                    lines.append("Token expiration: \(expiration)")
                }
            } catch let GitHubToolsError.api(status, message) {
                lines.append("GitHub auth: the token was rejected (HTTP \(status) \(message))")
                lines.append("Token source: \(token.source.label)")
            }
        } else {
            lines.append("GitHub auth: no token configured; only public, read-only calls work (60 requests per hour).")
            lines.append(GitHubSetupGuidance.instruction)
        }
        if let limits = try? await runtime.client.json(GitHubRequest("GET", "/rate_limit")) {
            let parts = ["core", "search", "graphql"].compactMap { name -> String? in
                guard let remaining = limits.int("resources", name, "remaining"),
                      let limit = limits.int("resources", name, "limit"), limit > 0 else { return nil }
                let reset = limits.int("resources", name, "reset").map {
                    ", resets \(GitHubRenderer.short(GitHubRenderer.timestamp(Date(timeIntervalSince1970: Double($0)))))"
                } ?? ""
                return "\(name) \(remaining)/\(limit)\(reset)"
            }
            if !parts.isEmpty { lines.append("Rate limit: " + parts.joined(separator: "; ")) }
        }
        if let repository = try? runtime.repo(FeatureArguments()) {
            lines.append("Default repository: \(repository.slug) (origin remote of the working directory)")
        } else {
            lines.append("Default repository: none detected; pass repo=\"owner/name\".")
        }
        return lines.joined(separator: "\n")
    }
}

struct GitHubSetupTool: GitHubTool {
    static let spec = FeatureToolSpec(
        "github.setup",
        "Configures the GitHub token without exposing it to the model. action=configure (default) opens a local browser page on macOS where the user pastes a personal access token, validates it, and stores it in the feature credential store (owner-only file); it waits up to 10 minutes for the user. On Linux it validates the token found in ZENCODE_GITHUB_TOKEN, GH_TOKEN, or GITHUB_TOKEN. action=clear removes the stored token. Never pass a token as an argument.",
        params: [FeatureToolParameter("action", .string, "configure (default) or clear.", allowed: ["configure", "clear"])],
        usesRepo: false,
        title: "GitHub account", action: "Setup", kind: .manage
    )

    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        switch try args.choice("action", ["configure", "clear"]) ?? "configure" {
        case "clear":
            return try GitHubSetupRunner.clear()
        default:
            return try await GitHubSetupRunner.configure(environment: runtime.environment)
        }
    }
}

struct GitHubRepoGetTool: GitHubTool {
    static let spec = FeatureToolSpec(
        "github.repoGet",
        "Shows a GitHub repository: description, visibility, default branch, counters, topics, license, and the permissions of the current token.",
        title: "GitHub repository", action: "Read", target: ["repo"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        let repository = try runtime.repo(args)
        let repo = try await runtime.client.json(GitHubRequest("GET", repository.apiPath))
        var lines = ["Repository: \(repo.str("full_name") ?? repository.slug)"]
        if let description = repo.str("description")?.nilIfBlank { lines.append("Description: \(FeatureText.oneLine(description, max: 300))") }
        var traits = [repo.str("visibility") ?? (repo.flag("private") == true ? "private" : "public")]
        if repo.flag("fork") == true { traits.append("fork of \(repo.str("parent", "full_name") ?? "?")") }
        if repo.flag("archived") == true { traits.append("archived") }
        lines.append("Visibility: \(traits.joined(separator: ", "))  Default branch: \(repo.str("default_branch") ?? "?")")
        lines.append("Stars: \(repo.int("stargazers_count") ?? 0)  Forks: \(repo.int("forks_count") ?? 0)  "
            + "Open issues+PRs: \(repo.int("open_issues_count") ?? 0)  Language: \(repo.str("language") ?? "-")")
        let topics = repo.list("topics").compactMap(\.stringValue).joined(separator: ", ")
        if !topics.isEmpty { lines.append("Topics: \(topics)") }
        if let license = repo.str("license", "spdx_id") { lines.append("License: \(license)") }
        lines.append("Created: \(GitHubRenderer.short(repo.str("created_at")))  Pushed: \(GitHubRenderer.short(repo.str("pushed_at")))")
        if let permissions = repo.at("permissions")?.objectValue {
            let granted = permissions.filter { $0.value.boolValue == true }.keys.sorted().joined(separator: ", ")
            lines.append("Token permissions: \(granted.isEmpty ? "none" : granted)")
        }
        if let url = repo.str("html_url") { lines.append("URL: \(url)") }
        return lines.joined(separator: "\n")
    }
}
