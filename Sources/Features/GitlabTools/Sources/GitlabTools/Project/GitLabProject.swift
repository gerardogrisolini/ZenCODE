import Foundation
import ToolCore

/// A GitLab project addressed by numeric id or by full path
/// (`group/subgroup/name`). `encoded` is what goes into `/projects/:id`.
enum GitLabProjectRef: Sendable, Equatable {
    case id(Int)
    case path(String)

    private static let allowedCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_."
    )

    var display: String {
        switch self {
        case let .id(id): return "project id \(id)"
        case let .path(path): return path
        }
    }

    /// Numeric id, or the path with every `/` encoded as `%2F`.
    var encoded: String {
        switch self {
        case let .id(id): return String(id)
        case let .path(path):
            return path.split(separator: "/").map { GitLabText.pathSegment(String($0)) }.joined(separator: "%2F")
        }
    }

    var apiPath: String { "/projects/\(encoded)" }

    /// Parses `123` or `group/sub/name(.git)`; nil for anything else.
    static func parse(_ raw: String) -> GitLabProjectRef? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.allSatisfy({ $0.isASCII && $0.isNumber }) {
            guard let id = Int(text), id > 0 else { return nil }
            return .id(id)
        }
        // A caller may pass the id already URL-encoded.
        if text.range(of: "%2f", options: .caseInsensitive) != nil {
            text = text.replacingOccurrences(of: "%2f", with: "/", options: .caseInsensitive)
        }
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if text.hasSuffix(".git") { text = String(text.dropLast(4)) }
        let parts = text.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, parts.allSatisfy(isValidComponent) else { return nil }
        return .path(parts.joined(separator: "/"))
    }

    private static func isValidComponent(_ component: String) -> Bool {
        !component.isEmpty && component != "." && component != ".."
            && component.unicodeScalars.allSatisfy(allowedCharacters.contains)
    }
}

/// A parsed git remote URL, independent of any instance.
struct GitLabRemote: Sendable, Equatable {
    /// `https`, `http`, `ssh`, or `git`.
    let scheme: String
    let host: String
    let port: Int?
    /// Path without leading slash, query, fragment, or `.git` suffix.
    let path: String

    var isHTTP: Bool { scheme == "https" || scheme == "http" }

    /// Parses `https://host[:port]/path(.git)`, `git@host:path.git`,
    /// `ssh://git@host[:port]/path.git`, and `git://host/path`.
    static func parse(_ remoteURL: String) -> GitLabRemote? {
        let trimmed = remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
        var scheme: String
        var authority: String
        var path: String
        var port: Int?
        if let schemeRange = trimmed.range(of: "://") {
            scheme = trimmed[..<schemeRange.lowerBound].lowercased()
            guard ["https", "http", "ssh", "git", "git+ssh"].contains(scheme) else { return nil }
            if scheme == "git+ssh" { scheme = "ssh" }
            let rest = trimmed[schemeRange.upperBound...]
            guard let slash = rest.firstIndex(of: "/") else { return nil }
            authority = String(rest[..<slash])
            path = String(rest[rest.index(after: slash)...])
            if let at = authority.lastIndex(of: "@") { authority = String(authority[authority.index(after: at)...]) }
            if authority.hasPrefix("["), let close = authority.firstIndex(of: "]") {
                let after = authority[authority.index(after: close)...]
                if after.hasPrefix(":") { port = Int(after.dropFirst()) }
                authority = String(authority[authority.index(after: authority.startIndex)..<close])
            } else if let colon = authority.lastIndex(of: ":") {
                port = Int(authority[authority.index(after: colon)...])
                authority = String(authority[..<colon])
            }
        } else if let colon = trimmed.firstIndex(of: ":"), !trimmed[..<colon].contains("/") {
            // scp-like syntax: [user@]host:group/name(.git)
            scheme = "ssh"
            authority = String(trimmed[..<colon])
            if let at = authority.lastIndex(of: "@") { authority = String(authority[authority.index(after: at)...]) }
            path = String(trimmed[trimmed.index(after: colon)...])
        } else {
            return nil
        }
        let host = authority.lowercased()
        guard !host.isEmpty else { return nil }
        if let cut = path.firstIndex(where: { $0 == "?" || $0 == "#" }) { path = String(path[..<cut]) }
        path = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path.hasSuffix(".git") { path = String(path.dropLast(4)) }
        guard !path.isEmpty else { return nil }
        return GitLabRemote(scheme: scheme, host: host, port: port, path: path)
    }

    /// The instance URL to suggest in the setup form for this remote: its
    /// host over HTTPS. A sub-path cannot be inferred and is left to the user.
    var suggestedInstanceURL: String {
        let name = host.contains(":") ? "[\(host)]" : host
        if scheme == "https", let port, port != 443 { return "https://\(name):\(port)" }
        return "https://\(name)"
    }

    func hostMatches(_ instance: GitLabInstance) -> Bool {
        guard host == instance.host else { return false }
        // The SSH port is unrelated to the HTTPS port of the instance.
        if scheme == "https" { return (port ?? 443) == (instance.port ?? 443) }
        return true
    }

    /// The project path of this remote on `instance`, or nil when the remote
    /// points to another host. For HTTP(S) remotes the instance sub-path must
    /// be present and is removed; SSH paths never include it.
    func projectPath(on instance: GitLabInstance) -> String? {
        guard hostMatches(instance) else { return nil }
        var projectPath = path
        if isHTTP, !instance.pathPrefix.isEmpty {
            let prefix = String(instance.pathPrefix.dropFirst()) + "/"
            guard projectPath.hasPrefix(prefix) else { return nil }
            projectPath = String(projectPath.dropFirst(prefix.count))
        }
        guard case let .path(valid)? = GitLabProjectRef.parse(projectPath) else { return nil }
        return valid
    }
}

enum GitLabProjectResolver {
    /// Uses the explicit `project` argument when present, otherwise the
    /// `origin` remote of the working directory, but only when its host is
    /// the instance in use.
    static func resolve(
        explicit: String?,
        instance: GitLabInstance,
        originURL: () -> String?
    ) throws -> GitLabProjectRef {
        if let explicit = explicit?.nilIfBlank {
            if explicit.contains("://") || explicit.hasPrefix("git@") {
                guard let remote = GitLabRemote.parse(explicit), let path = remote.projectPath(on: instance) else {
                    throw GitLabToolsError.invalidArgument(
                        "project is a URL that does not belong to the GitLab instance in use (\(instance.baseURL))."
                    )
                }
                return .path(path)
            }
            guard let project = GitLabProjectRef.parse(explicit) else {
                throw GitLabToolsError.invalidArgument("project must be \"group/subgroup/name\" or a numeric id.")
            }
            return project
        }
        guard let origin = originURL()?.nilIfBlank else {
            throw GitLabToolsError.projectNotResolved("the working directory has no git remote named origin.")
        }
        guard let remote = GitLabRemote.parse(origin) else {
            throw GitLabToolsError.projectNotResolved("the origin remote is not a recognizable git URL.")
        }
        guard let path = remote.projectPath(on: instance) else {
            throw GitLabToolsError.projectNotResolved(
                "the origin remote (host \(remote.host)) does not point to the GitLab instance in use (\(instance.baseURL))."
            )
        }
        return .path(path)
    }

    static func originURL(workingDirectory: URL, environment: [String: String]) -> String? {
        var processEnvironment = environment
        processEnvironment["GIT_TERMINAL_PROMPT"] = "0"
        for arguments in [
            ["git", "remote", "get-url", "origin"],
            ["git", "config", "--get", "remote.origin.url"]
        ] {
            if let output = GitLabProcessCapture.run(
                arguments,
                workingDirectory: workingDirectory,
                environment: processEnvironment,
                timeout: 5
            ), output.status == 0, let url = output.stdout.nilIfBlank {
                return url
            }
        }
        return nil
    }
}
