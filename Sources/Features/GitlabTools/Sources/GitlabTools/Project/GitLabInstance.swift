import Foundation
import ToolCore

/// A GitLab instance: gitlab.com or a self-managed installation, possibly
/// served below a sub-path (relative URL root). Always HTTPS.
struct GitLabInstance: Sendable, Equatable {
    /// Lowercased host name (or IP literal, without brackets).
    let host: String
    /// Nil for the default HTTPS port.
    let port: Int?
    /// "" or a path such as "/gitlab", without a trailing slash.
    let pathPrefix: String

    static let gitlabCom = GitLabInstance(host: "gitlab.com", port: nil, pathPrefix: "")

    var authority: String {
        let name = host.contains(":") ? "[\(host)]" : host
        return port.map { "\(name):\($0)" } ?? name
    }

    /// Normalized base URL, without a trailing slash.
    var baseURL: String { "https://\(authority)\(pathPrefix)" }

    var restRoot: String { "\(pathPrefix)/api/v4" }
    var graphQLPath: String { "\(pathPrefix)/api/graphql" }

    /// Page where the user creates a personal access token (GitLab 16+).
    var tokenCreationURL: String { "\(baseURL)/-/user_settings/personal_access_tokens?name=ZenCODE&scopes=api" }
    /// Same page on older GitLab versions.
    var legacyTokenCreationURL: String { "\(baseURL)/-/profile/personal_access_tokens?name=ZenCODE&scopes=api" }

    private static let hostCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-.")
    private static let segmentCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"
    )

    /// Validates and normalizes an instance URL: `https` only, no
    /// credentials, query, or fragment; the trailing slash (and a pasted
    /// `/api/v4` suffix) is removed; a sub-path is kept.
    static func parse(_ raw: String) throws -> GitLabInstance {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw GitLabToolsError.invalidInstanceURL("the URL is empty.") }
        guard trimmed.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value != 0x7F && $0 != "\\" }) else {
            throw GitLabToolsError.invalidInstanceURL("the URL contains spaces or control characters.")
        }
        guard let schemeEnd = trimmed.range(of: "://") else {
            throw GitLabToolsError.invalidInstanceURL("use a full URL such as https://gitlab.example.com.")
        }
        guard trimmed[..<schemeEnd.lowerBound].lowercased() == "https" else {
            throw GitLabToolsError.invalidInstanceURL("only https:// URLs are accepted.")
        }
        guard !trimmed.contains("?") else {
            throw GitLabToolsError.invalidInstanceURL("the URL must not contain a query string.")
        }
        guard !trimmed.contains("#") else {
            throw GitLabToolsError.invalidInstanceURL("the URL must not contain a fragment.")
        }
        let afterScheme = trimmed[schemeEnd.upperBound...]
        let authorityText = afterScheme.prefix { $0 != "/" }
        guard !authorityText.contains("@") else {
            throw GitLabToolsError.invalidInstanceURL("the URL must not contain credentials.")
        }
        guard let components = URLComponents(string: trimmed),
              components.user == nil, components.password == nil,
              var host = components.host?.lowercased(), !host.isEmpty else {
            throw GitLabToolsError.invalidInstanceURL("the URL has no valid host.")
        }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        let isIPv6 = host.contains(":")
        guard isIPv6 || (host.unicodeScalars.allSatisfy(hostCharacters.contains)
            && !host.hasPrefix(".") && !host.hasSuffix(".") && !host.hasPrefix("-") && !host.contains("..")) else {
            throw GitLabToolsError.invalidInstanceURL("the URL has no valid host.")
        }
        var port = components.port
        if let value = port {
            guard (1...65_535).contains(value) else {
                throw GitLabToolsError.invalidInstanceURL("the port is out of range.")
            }
            if value == 443 { port = nil }
        }
        var segments = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        // Leading "" before the first slash and trailing "" after final slashes.
        if segments.first == "" { segments.removeFirst() }
        while segments.last == "" { segments.removeLast() }
        if segments.count >= 2, segments[segments.count - 2].lowercased() == "api", segments[segments.count - 1].lowercased() == "v4" {
            segments.removeLast(2)
        }
        for segment in segments {
            guard !segment.isEmpty, segment != ".", segment != "..",
                  segment.unicodeScalars.allSatisfy(segmentCharacters.contains) else {
                throw GitLabToolsError.invalidInstanceURL("the path \"\(components.percentEncodedPath)\" is not a valid sub-path.")
            }
        }
        let prefix = segments.isEmpty ? "" : "/" + segments.joined(separator: "/")
        return GitLabInstance(host: host, port: port, pathPrefix: prefix)
    }

    /// True when `url` is an API URL of this instance: same scheme, host,
    /// port, and below `<prefix>/api/`. Only such URLs ever receive the token.
    func owns(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              var urlHost = url.host?.lowercased() else { return false }
        if urlHost.hasPrefix("["), urlHost.hasSuffix("]") { urlHost = String(urlHost.dropFirst().dropLast()) }
        guard urlHost == host, (url.port ?? 443) == (port ?? 443) else { return false }
        let path = URLComponents(url: url, resolvingAgainstBaseURL: true)?.percentEncodedPath ?? url.path
        guard !path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) else { return false }
        return path.hasPrefix("\(pathPrefix)/api/")
    }
}
