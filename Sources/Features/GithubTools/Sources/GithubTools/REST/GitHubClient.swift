import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import ToolCore

/// One REST call, independent of transport and credentials.
struct GitHubRequest: Sendable {
    var method: String = "GET"
    /// Path below `https://api.github.com`, starting with `/`, already
    /// percent-encoded where needed.
    var path: String
    var query: [(name: String, value: String)] = []
    var body: JSONValue?
    var accept: String = "application/vnd.github+json"

    init(
        _ method: String = "GET",
        _ path: String,
        query: [(name: String, value: String)] = [],
        body: JSONValue? = nil,
        accept: String = "application/vnd.github+json"
    ) {
        self.method = method.uppercased()
        self.path = path
        self.query = query
        self.body = body
        self.accept = accept
    }
}

struct GitHubResponse: Sendable {
    let status: Int
    /// Header names are lowercased.
    let headers: [String: String]
    let data: Data

    var json: JSONValue? {
        guard !data.isEmpty else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    var text: String { String(decoding: data, as: UTF8.self) }

    /// URL of the next page from the `Link` header, when any.
    var nextPageURL: URL? {
        guard let link = headers["link"] else { return nil }
        return GitHubClient.nextLink(in: link)
    }

    var hasNextPage: Bool { nextPageURL != nil }
}

protocol GitHubTransport: Sendable {
    /// Performs exactly one HTTP exchange without following redirects.
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// URLSession transport. Redirects are never followed automatically so the
/// client decides, hop by hop, whether the Authorization header may travel.
final class GitHubURLSessionTransport: NSObject, GitHubTransport, URLSessionTaskDelegate, @unchecked Sendable {
    private var session: URLSession!

    override init() {
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 300
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw GitHubToolsError.transport("the server returned a non-HTTP response.")
        }
        return (data, http)
    }

    func urlSession(
        _: URLSession,
        task _: URLSessionTask,
        willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest _: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

struct GitHubClient: Sendable {
    static let apiHost = "api.github.com"
    static let apiVersion = "2022-11-28"
    static let userAgent = "ZenCODE-github-tools"
    static let maximumRedirects = 5

    let token: GitHubToken?
    let transport: any GitHubTransport

    var isAuthenticated: Bool { token != nil }

    // MARK: Request construction

    /// Builds the URL for an API path. Rejects anything that could leave
    /// `https://api.github.com`.
    static func url(path: String, query: [(name: String, value: String)]) throws -> URL {
        guard path.hasPrefix("/"), !path.hasPrefix("//"), !path.contains("\\"),
              !path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }),
              !path.contains("?"), !path.contains("#"),
              path.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value != 0x7F }) else {
            throw GitHubToolsError.invalidArgument("\"\(path)\" is not a valid GitHub API path.")
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = apiHost
        components.percentEncodedPath = path
        if !query.isEmpty {
            var allowed = CharacterSet.urlQueryAllowed
            allowed.remove(charactersIn: "&=+?#;")
            components.percentEncodedQuery = query.map { item in
                let name = item.name.addingPercentEncoding(withAllowedCharacters: allowed) ?? item.name
                let value = item.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? item.value
                return "\(name)=\(value)"
            }.joined(separator: "&")
        }
        guard let url = components.url, url.host == apiHost else {
            throw GitHubToolsError.invalidArgument("\"\(path)\" is not a valid GitHub API path.")
        }
        return url
    }

    func urlRequest(for request: GitHubRequest) throws -> URLRequest {
        let url = try Self.url(path: request.path, query: request.query)
        var urlRequest = try baseRequest(url: url, method: request.method, accept: request.accept)
        if let body = request.body {
            urlRequest.httpBody = try body.jsonData()
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return urlRequest
    }

    private func baseRequest(url: URL, method: String, accept: String) throws -> URLRequest {
        guard url.scheme?.lowercased() == "https" else {
            throw GitHubToolsError.transport("refusing a non-HTTPS URL.")
        }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = method
        urlRequest.setValue(accept, forHTTPHeaderField: "Accept")
        urlRequest.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        if url.host?.lowercased() == Self.apiHost {
            urlRequest.setValue(Self.apiVersion, forHTTPHeaderField: "X-GitHub-Api-Version")
            if let token {
                urlRequest.setValue("Bearer \(token.value)", forHTTPHeaderField: "Authorization")
            }
        }
        return urlRequest
    }

    // MARK: Sending

    /// Sends the request, following redirects manually. Throws
    /// `GitHubToolsError.api` for every status >= 400.
    func send(_ request: GitHubRequest) async throws -> GitHubResponse {
        try await send(urlRequest: try urlRequest(for: request), accept: request.accept)
    }

    /// Fetches an absolute URL taken from a `Link` header.
    func sendPage(_ url: URL, accept: String = "application/vnd.github+json") async throws -> GitHubResponse {
        guard url.host?.lowercased() == Self.apiHost else {
            throw GitHubToolsError.transport("refusing a pagination link outside api.github.com.")
        }
        return try await send(urlRequest: try baseRequest(url: url, method: "GET", accept: accept), accept: accept)
    }

    private func send(urlRequest initial: URLRequest, accept: String) async throws -> GitHubResponse {
        var current = initial
        for _ in 0...Self.maximumRedirects {
            let data: Data
            let http: HTTPURLResponse
            do {
                (data, http) = try await transport.send(current)
            } catch let error as GitHubToolsError {
                throw error
            } catch {
                throw GitHubToolsError.transport(redact(error.localizedDescription))
            }
            let response = GitHubResponse(status: http.statusCode, headers: Self.lowercasedHeaders(http), data: data)
            if [301, 302, 303, 307, 308].contains(response.status),
               let location = response.headers["location"],
               let target = URL(string: location, relativeTo: current.url)?.absoluteURL {
                let method = [307, 308].contains(response.status) ? (current.httpMethod ?? "GET") : "GET"
                // `baseRequest` adds the token only for api.github.com, so a
                // redirect to a storage host never carries it.
                var next = try baseRequest(url: target, method: method, accept: accept)
                if method != "GET", method != "HEAD" {
                    next.httpBody = current.httpBody
                    if let contentType = current.value(forHTTPHeaderField: "Content-Type") {
                        next.setValue(contentType, forHTTPHeaderField: "Content-Type")
                    }
                }
                current = next
                continue
            }
            guard response.status < 400 else {
                throw GitHubToolsError.api(status: response.status, message: errorMessage(for: response))
            }
            return response
        }
        throw GitHubToolsError.transport("too many redirects.")
    }

    func json(_ request: GitHubRequest) async throws -> JSONValue {
        try await send(request).json ?? .null
    }

    /// Follows `Link: rel="next"` for array endpoints until `limit` items.
    func collect(_ request: GitHubRequest, limit: Int, maxPages: Int = 10) async throws -> (items: [JSONValue], more: Bool) {
        var response = try await send(request)
        var items = response.json?.arrayValue ?? []
        var pages = 1
        while items.count < limit, pages < maxPages, let next = response.nextPageURL {
            response = try await sendPage(next, accept: request.accept)
            items.append(contentsOf: response.json?.arrayValue ?? [])
            pages += 1
        }
        let more = items.count > limit || response.hasNextPage
        return (Array(items.prefix(limit)), more)
    }

    // MARK: Errors and redaction

    /// Replaces any occurrence of the token with a placeholder.
    func redact(_ text: String) -> String {
        guard let value = token?.value, !value.isEmpty else { return text }
        return text.replacingOccurrences(of: value, with: "[redacted]")
    }

    func errorMessage(for response: GitHubResponse) -> String {
        var parts: [String] = []
        let reason = HTTPURLResponse.localizedString(forStatusCode: response.status).capitalized
        if let json = response.json, json.objectValue != nil {
            parts.append(json.str("message") ?? reason)
            let details = json.list("errors").compactMap { error -> String? in
                if let text = error.stringValue { return text }
                let fields = [error.str("resource"), error.str("field"), error.str("code"), error.str("message")]
                    .compactMap { $0 }
                return fields.isEmpty ? nil : fields.joined(separator: " ")
            }
            if !details.isEmpty { parts.append("(" + details.prefix(5).joined(separator: "; ") + ")") }
        } else {
            let snippet = GitHubText.oneLine(response.text, max: 200)
            parts.append(snippet.isEmpty ? reason : "\(reason): \(snippet)")
        }
        if let hint = hint(for: response) { parts.append("— " + hint) }
        return redact(parts.joined(separator: " "))
    }

    private func hint(for response: GitHubResponse) -> String? {
        let rateLimited = response.headers["x-ratelimit-remaining"] == "0" && [403, 429].contains(response.status)
        if rateLimited {
            let reset = response.headers["x-ratelimit-reset"].flatMap(Double.init).map {
                " Resets at \(GitHubRenderer.timestamp(Date(timeIntervalSince1970: $0)))."
            } ?? ""
            return "GitHub rate limit exhausted.\(reset)"
                + (token == nil ? " Unauthenticated calls are limited to 60 per hour. \(GitHubSetupGuidance.instruction)" : "")
        }
        guard let token else {
            switch response.status {
            case 401, 403:
                return "this call was unauthenticated. \(GitHubSetupGuidance.instruction)"
            case 404:
                return "the resource does not exist, or it is private and this call was unauthenticated (github.setup configures a token)."
            default:
                return nil
            }
        }
        switch response.status {
        case 401:
            return "the token from \(token.source.label) was rejected; run github.setup to store a valid token."
        case 404:
            return "the resource does not exist, or the token from \(token.source.label) cannot see it."
        case 403:
            var hint = "the token from \(token.source.label) may lack access to this resource"
            if let accepted = response.headers["x-accepted-oauth-scopes"]?.nilIfBlank {
                hint += " (accepted scopes: \(accepted)"
                if let granted = response.headers["x-oauth-scopes"]?.nilIfBlank { hint += "; granted: \(granted)" }
                hint += ")"
            }
            return hint + "."
        default:
            return nil
        }
    }

    static func lowercasedHeaders(_ response: HTTPURLResponse) -> [String: String] {
        var headers: [String: String] = [:]
        for (name, value) in response.allHeaderFields {
            headers[String(describing: name).lowercased()] = String(describing: value)
        }
        return headers
    }

    static func nextLink(in header: String) -> URL? {
        for part in header.split(separator: ",") {
            let segments = part.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            guard segments.contains(where: { $0.replacingOccurrences(of: " ", with: "") == "rel=\"next\"" }),
                  let target = segments.first, target.hasPrefix("<"), target.hasSuffix(">") else { continue }
            return URL(string: String(target.dropFirst().dropLast()))
        }
        return nil
    }
}
