import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import ToolCore

/// A response reduced to what the REST service needs. Header names are
/// lowercased so lookups behave the same on Darwin and swift-corelibs-foundation.
struct ConfluenceHTTPResponse: Sendable, Equatable {
    let statusCode: Int
    let headers: [String: String]
    let body: Data

    init(statusCode: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.statusCode = statusCode
        var normalized: [String: String] = [:]
        for (name, value) in headers {
            normalized[name.lowercased()] = value
        }
        self.headers = normalized
        self.body = body
    }

    func header(_ name: String) -> String? {
        headers[name.lowercased()]?.nilIfBlank
    }
}

/// The only way the feature reaches the network. Tests replace it with a
/// simulated transport, so no automated test opens a connection.
protocol ConfluenceHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> ConfluenceHTTPResponse
}

/// Decides whether a URL belongs to the configured site. Kept pure so it can be
/// tested without a network.
enum ConfluenceOriginPolicy {
    /// `true` only for an HTTPS URL without embedded credentials whose host and
    /// effective port equal those of the configured site.
    ///
    /// Hosts are compared exactly, ignoring only letter case: a subdomain, a
    /// parent domain, and the same name with a trailing dot or surrounding
    /// whitespace are all different origins.
    static func isSameOrigin(_ url: URL, as siteURL: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              siteURL.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil,
              let host = url.host?.lowercased(), !host.isEmpty,
              let siteHost = siteURL.host?.lowercased(), !siteHost.isEmpty,
              host == siteHost else {
            return false
        }
        return (url.port ?? 443) == (siteURL.port ?? 443)
    }

    /// No redirect is ever followed. `URLSession` replays the `Authorization`
    /// header on the hop it follows, and a redirect could also lead outside the
    /// allowlisted read API (to a download, for instance), so every 3xx is
    /// surfaced as an error instead.
    static func allowsRedirect(from _: URL?, to _: URL?) -> Bool {
        false
    }
}

/// Builds the only requests the feature can send: `GET` over HTTPS to an
/// allowlisted Confluence REST path of the configured site.
enum ConfluenceRequestBuilder {
    /// Confluence Cloud REST API v2 (documents) and the v1 CQL search endpoint.
    static let v2Prefix = "/wiki/api/v2/"
    static let searchPath = "/wiki/rest/api/search"

    /// RFC 3986 unreserved characters. Everything else in a query name or value
    /// is percent-encoded, including `+` (which a form decoder would read as a
    /// space and which opaque cursors contain), `&`, and `=`.
    private static let queryUnreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )
    private static let pathAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-/"
    )

    static func percentEncodedQuery(_ items: [URLQueryItem]) -> String? {
        guard !items.isEmpty else { return nil }
        func encode(_ value: String) -> String {
            value.addingPercentEncoding(withAllowedCharacters: queryUnreserved) ?? ""
        }
        return items
            .map { item in
                guard let value = item.value else { return encode(item.name) }
                return "\(encode(item.name))=\(encode(value))"
            }
            .joined(separator: "&")
    }

    static func isAllowedPath(_ path: String) -> Bool {
        guard path.unicodeScalars.allSatisfy({ pathAllowed.contains($0) }),
              !path.contains("//"),
              !path.hasSuffix("/") else {
            return false
        }
        if path == searchPath { return true }
        return path.hasPrefix(v2Prefix) && path.count > v2Prefix.count
    }

    static func request(
        siteURL: URL,
        path: String,
        queryItems: [URLQueryItem],
        authorization: String
    ) throws -> URLRequest {
        guard isAllowedPath(path) else {
            throw ConfluenceToolsError.requestRejected(
                "Refusing to call a path outside the Confluence read API."
            )
        }
        guard var components = URLComponents(url: siteURL, resolvingAgainstBaseURL: false) else {
            throw ConfluenceToolsError.requestRejected("Unable to build the Confluence request URL.")
        }
        components.path = path
        components.percentEncodedQuery = percentEncodedQuery(queryItems)
        components.fragment = nil
        guard let url = components.url, ConfluenceOriginPolicy.isSameOrigin(url, as: siteURL) else {
            throw ConfluenceToolsError.requestRejected(
                "Refusing to send Atlassian credentials to anything but the configured HTTPS site."
            )
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        return request
    }
}

/// URLSession delegate that refuses every redirect hop. Returning `nil` stops
/// the redirect, and the 3xx response is reported as `redirectRefused`.
final class ConfluenceRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let allowed = ConfluenceOriginPolicy.allowsRedirect(from: task.originalRequest?.url, to: request.url)
        completionHandler(allowed ? request : nil)
    }
}

/// The live transport: an ephemeral `URLSession` (no cookies, cache, or
/// credential storage on disk) with bounded timeouts and no redirect following.
final class ConfluenceURLSessionTransport: ConfluenceHTTPTransport {
    /// Upper bound for a single REST call; a stalled connection must not
    /// consume the feature invocation timeout.
    static let requestTimeout: TimeInterval = 30
    /// Upper bound for one resource, redirects and retransmissions included.
    static let resourceTimeout: TimeInterval = 120

    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = Self.requestTimeout
        configuration.timeoutIntervalForResource = Self.resourceTimeout
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        session = URLSession(
            configuration: configuration,
            delegate: ConfluenceRedirectDelegate(),
            delegateQueue: nil
        )
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    func send(_ request: URLRequest) async throws -> ConfluenceHTTPResponse {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ConfluenceToolsError.invalidResponse("Confluence returned a response that is not HTTP.")
        }
        var headers: [String: String] = [:]
        for (name, value) in http.allHeaderFields {
            guard let name = name as? String, let value = value as? String else { continue }
            headers[name] = value
        }
        return ConfluenceHTTPResponse(statusCode: http.statusCode, headers: headers, body: data)
    }
}
