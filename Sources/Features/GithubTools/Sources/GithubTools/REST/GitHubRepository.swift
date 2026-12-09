import Foundation
import ToolCore

struct GitHubRepository: Sendable, Equatable {
    let owner: String
    let name: String

    var slug: String { "\(owner)/\(name)" }
    var apiPath: String { "/repos/\(GitHubText.pathSegment(owner))/\(GitHubText.pathSegment(name))" }

    private static let allowedCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_."
    )

    init?(owner: String, name: String) {
        guard Self.isValid(owner), Self.isValid(name) else { return nil }
        self.owner = owner
        self.name = name
    }

    private static func isValid(_ component: String) -> Bool {
        !component.isEmpty && component != "." && component != ".."
            && component.unicodeScalars.allSatisfy(allowedCharacters.contains)
    }

    /// Parses `owner/name`.
    static func parse(slug: String) -> GitHubRepository? {
        let parts = slug.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        return GitHubRepository(owner: String(parts[0]), name: stripGitSuffix(String(parts[1])))
    }

    /// Parses a github.com remote URL: `https://github.com/o/r(.git)`,
    /// `git@github.com:o/r.git`, `ssh://git@github.com(:port)/o/r.git`,
    /// `git://github.com/o/r`. Returns nil for other hosts.
    static func parse(remoteURL: String) -> GitHubRepository? {
        let trimmed = remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var host: String
        var path: String
        if let schemeRange = trimmed.range(of: "://") {
            var rest = String(trimmed[schemeRange.upperBound...])
            let scheme = trimmed[..<schemeRange.lowerBound].lowercased()
            guard ["https", "http", "ssh", "git", "git+ssh"].contains(scheme) else { return nil }
            guard let slash = rest.firstIndex(of: "/") else { return nil }
            var authority = String(rest[..<slash])
            rest = String(rest[rest.index(after: slash)...])
            if let at = authority.lastIndex(of: "@") { authority = String(authority[authority.index(after: at)...]) }
            if let colon = authority.firstIndex(of: ":") { authority = String(authority[..<colon]) }
            host = authority
            path = rest
        } else if let colon = trimmed.firstIndex(of: ":"), !trimmed[..<colon].contains("/") {
            // scp-like syntax: [user@]host:owner/name(.git)
            var authority = String(trimmed[..<colon])
            if let at = authority.lastIndex(of: "@") { authority = String(authority[authority.index(after: at)...]) }
            host = authority
            path = String(trimmed[trimmed.index(after: colon)...])
        } else {
            return nil
        }
        host = host.lowercased()
        guard ["github.com", "www.github.com", "ssh.github.com"].contains(host) else { return nil }
        if let cut = path.firstIndex(where: { $0 == "?" || $0 == "#" }) { path = String(path[..<cut]) }
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count == 2 else { return nil }
        return GitHubRepository(owner: parts[0], name: stripGitSuffix(parts[1]))
    }

    private static func stripGitSuffix(_ name: String) -> String {
        name.hasSuffix(".git") ? String(name.dropLast(4)) : name
    }
}

enum GitHubRepositoryResolver {
    /// Uses the explicit `repo` argument when present, otherwise the `origin`
    /// remote of the working directory.
    static func resolve(explicit: String?, originURL: () -> String?) throws -> GitHubRepository {
        if let explicit = explicit?.nilIfBlank {
            if let repository = GitHubRepository.parse(slug: explicit) ?? GitHubRepository.parse(remoteURL: explicit) {
                return repository
            }
            throw GitHubToolsError.invalidArgument("repo must be \"owner/name\" or a github.com URL.")
        }
        guard let origin = originURL()?.nilIfBlank else {
            throw GitHubToolsError.repositoryNotResolved("the working directory has no git remote named origin.")
        }
        guard let repository = GitHubRepository.parse(remoteURL: origin) else {
            throw GitHubToolsError.repositoryNotResolved("the origin remote is not a github.com repository.")
        }
        return repository
    }

    static func originURL(workingDirectory: URL, environment: [String: String]) -> String? {
        var processEnvironment = environment
        processEnvironment["GIT_TERMINAL_PROMPT"] = "0"
        for arguments in [
            ["git", "remote", "get-url", "origin"],
            ["git", "config", "--get", "remote.origin.url"]
        ] {
            if let output = GitHubProcessCapture.run(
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
