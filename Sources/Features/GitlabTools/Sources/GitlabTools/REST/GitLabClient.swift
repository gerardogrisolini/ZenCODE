import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import ToolCore

/// One API call, independent of transport and credentials.
struct GitLabRequest: Sendable {
    enum Root: Sendable, Equatable {
        /// `<base>/api/v4`
        case rest
        /// `<base>/api/graphql`; `path` is ignored.
        case graphQL
    }

    var method: String = "GET"
    /// Path below `<base>/api/v4`, starting with `/`, already
    /// percent-encoded where needed (project ids included).
    var path: String
    var query: [(name: String, value: String)] = []
    var body: JSONValue?
    var accept: String = "application/json"
    var root: Root = .rest

    init(
        _ method: String = "GET",
        _ path: String,
        query: [(name: String, value: String)] = [],
        body: JSONValue? = nil,
        accept: String = "application/json",
        root: Root = .rest
    ) {
        self.method = method.uppercased()
        self.path = path
        self.query = query
        self.body = body
        self.accept = accept
        self.root = root
    }
}

struct GitLabResponse: Sendable {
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
    var nextLinkURL: URL? {
        guard let link = headers["link"] else { return nil }
        return GitLabClient.nextLink(in: link)
    }

    /// Number of the next page from `X-Next-Page`, when any.
    var nextPageNumber: String? {
        guard let value = headers["x-next-page"]?.trimmingCharacters(in: .whitespaces), !value.isEmpty,
              value.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return value
    }

    var hasNextPage: Bool { nextPageNumber != nil || nextLinkURL != nil }
}

protocol GitLabTransport: Sendable {
    /// Performs exactly one HTTP exchange without following redirects.
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// URLSession transport. Redirects are never followed automatically so the
/// client decides, hop by hop, whether the token may travel. TLS validation
/// is the default one of the platform (system trust store): there is no
/// option to weaken it.
final class GitLabURLSessionTransport: NSObject, GitLabTransport, URLSessionTaskDelegate, @unchecked Sendable {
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
            throw GitLabToolsError.transport("the server returned a non-HTTP response.")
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

struct GitLabClient: Sendable {
    static let userAgent = "ZenCODE-gitlab-tools"
    static let maximumRedirects = 5

    let instance: GitLabInstance
    let token: GitLabToken?
    let transport: any GitLabTransport

    var isAuthenticated: Bool { token != nil }

    // MARK: Request construction

    /// Builds the URL for an API path of `instance`. Rejects anything that
    /// could leave `<base>/api/v4`.
    static func url(
        instance: GitLabInstance,
        root: GitLabRequest.Root = .rest,
        path: String,
        query: [(name: String, value: String)]
    ) throws -> URL {
        var fullPath: String
        switch root {
        case .graphQL:
            fullPath = instance.graphQLPath
        case .rest:
            guard path.hasPrefix("/"), !path.hasPrefix("//"), !path.contains("\\"),
                  !path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }),
                  !path.contains("?"), !path.contains("#"),
                  path.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value != 0x7F }) else {
                throw GitLabToolsError.invalidArgument("\"\(path)\" is not a valid GitLab API path.")
            }
            fullPath = instance.restRoot + path
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = instance.host
        components.port = instance.port
        components.percentEncodedPath = fullPath
        if !query.isEmpty {
            var allowed = CharacterSet.urlQueryAllowed
            allowed.remove(charactersIn: "&=+?#;")
            components.percentEncodedQuery = query.map { item in
                let name = item.name.addingPercentEncoding(withAllowedCharacters: allowed) ?? item.name
                let value = item.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? item.value
                return "\(name)=\(value)"
            }.joined(separator: "&")
        }
        guard let url = components.url, instance.owns(url) else {
            throw GitLabToolsError.invalidArgument("\"\(path)\" is not a valid GitLab API path.")
        }
        return url
    }

    func urlRequest(for request: GitLabRequest) throws -> URLRequest {
        let url = try Self.url(instance: instance, root: request.root, path: request.path, query: request.query)
        var urlRequest = try baseRequest(url: url, method: request.method, accept: request.accept)
        if let body = request.body {
            urlRequest.httpBody = try body.jsonData()
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return urlRequest
    }

    /// The token travels only to API URLs of the instance it belongs to.
    private func baseRequest(url: URL, method: String, accept: String) throws -> URLRequest {
        guard url.scheme?.lowercased() == "https" else {
            throw GitLabToolsError.transport("refusing a non-HTTPS URL.")
        }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = method
        urlRequest.setValue(accept, forHTTPHeaderField: "Accept")
        urlRequest.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        if let token, instance.owns(url) {
            urlRequest.setValue("Bearer \(token.value)", forHTTPHeaderField: "Authorization")
        }
        return urlRequest
    }

    // MARK: Sending

    /// Sends the request, following redirects manually. Throws
    /// `GitLabToolsError.api` for every status >= 400.
    func send(_ request: GitLabRequest) async throws -> GitLabResponse {
        try await send(urlRequest: try urlRequest(for: request), accept: request.accept)
    }

    /// Fetches the page after `response`: the `Link: rel="next"` URL when it
    /// belongs to this instance (keyset and offset pagination), otherwise the
    /// same request with `page` set from `X-Next-Page`. Nil on the last page.
    func nextPage(after response: GitLabResponse, of request: GitLabRequest) async throws -> GitLabResponse? {
        if let link = response.nextLinkURL, instance.owns(link) {
            return try await send(urlRequest: try baseRequest(url: link, method: "GET", accept: request.accept), accept: request.accept)
        }
        guard let page = response.nextPageNumber else { return nil }
        var next = request
        next.method = "GET"
        next.body = nil
        next.query.removeAll { $0.name == "page" }
        next.query.append(("page", page))
        return try await send(next)
    }

    private func send(urlRequest initial: URLRequest, accept: String) async throws -> GitLabResponse {
        var current = initial
        for _ in 0...Self.maximumRedirects {
            let data: Data
            let http: HTTPURLResponse
            do {
                (data, http) = try await transport.send(current)
            } catch let error as GitLabToolsError {
                throw error
            } catch {
                throw GitLabToolsError.transport(redact(Self.transportMessage(error)))
            }
            let response = GitLabResponse(status: http.statusCode, headers: Self.lowercasedHeaders(http), data: data)
            if [301, 302, 303, 307, 308].contains(response.status),
               let location = response.headers["location"],
               let target = URL(string: location, relativeTo: current.url)?.absoluteURL {
                let method = [307, 308].contains(response.status) ? (current.httpMethod ?? "GET") : "GET"
                // `baseRequest` adds the token only for API URLs of the bound
                // instance, so a redirect to a storage host never carries it.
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
                throw GitLabToolsError.api(status: response.status, message: errorMessage(for: response))
            }
            return response
        }
        throw GitLabToolsError.transport("too many redirects.")
    }

    func json(_ request: GitLabRequest) async throws -> JSONValue {
        try await send(request).json ?? .null
    }

    /// Follows the pagination headers of array endpoints until `limit` items.
    func collect(_ request: GitLabRequest, limit: Int, maxPages: Int = 10) async throws -> (items: [JSONValue], more: Bool) {
        var response = try await send(request)
        var items = response.json?.arrayValue ?? []
        var pages = 1
        while items.count < limit, pages < maxPages, let next = try await nextPage(after: response, of: request) {
            response = next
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

    static func transportMessage(_ error: Error) -> String {
        var message = error.localizedDescription
        let code = (error as NSError).code
        let tlsCodes = [
            NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot,
            NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateNotYetValid,
            NSURLErrorSecureConnectionFailed
        ]
        if (error as NSError).domain == NSURLErrorDomain, tlsCodes.contains(code) {
            message += " TLS verification is never disabled: for a corporate CA, install its root certificate in the "
                + "system trust store (macOS keychain or the Linux CA bundle)."
        }
        return message
    }

    /// GitLab reports errors as `{"message": "..."}`, `{"message": {"field": ["..."]}}`,
    /// `{"message": ["..."]}`, or `{"error": "...", "error_description": "..."}`.
    static func describe(_ value: JSONValue?) -> String? {
        guard let value else { return nil }
        if let text = value.stringValue { return text.nilIfBlank }
        if let array = value.arrayValue {
            let parts = array.compactMap { describe($0) }
            return parts.isEmpty ? nil : parts.prefix(6).joined(separator: "; ")
        }
        if let object = value.objectValue {
            let parts = object.keys.sorted().compactMap { key in describe(object[key]).map { "\(key): \($0)" } }
            return parts.isEmpty ? nil : parts.prefix(8).joined(separator: "; ")
        }
        return nil
    }

    func errorMessage(for response: GitLabResponse) -> String {
        var parts: [String] = []
        let reason = HTTPURLResponse.localizedString(forStatusCode: response.status).capitalized
        if let json = response.json, json.objectValue != nil {
            var messages: [String] = []
            if let message = Self.describe(json.at("message")) { messages.append(message) }
            if let error = Self.describe(json.at("error")) { messages.append(error) }
            if let detail = Self.describe(json.at("error_description")) { messages.append(detail) }
            parts.append(messages.isEmpty ? reason : GitLabText.oneLine(messages.joined(separator: " — "), max: 600))
        } else {
            let snippet = GitLabText.oneLine(response.text, max: 200)
            let looksLikeHTML = snippet.hasPrefix("<")
            parts.append(snippet.isEmpty || looksLikeHTML ? reason : "\(reason): \(snippet)")
        }
        if let hint = hint(for: response) { parts.append("— " + hint) }
        return redact(parts.joined(separator: " "))
    }

    private func hint(for response: GitLabResponse) -> String? {
        if response.status == 429 {
            let retry = response.headers["retry-after"].map { " Retry after \($0) seconds." } ?? ""
            return "GitLab rate limit reached on \(instance.baseURL).\(retry)"
        }
        guard let token else {
            switch response.status {
            case 401, 403:
                return "this call to \(instance.baseURL) was unauthenticated. \(GitLabSetupGuidance.instruction)"
            case 404:
                return "the resource does not exist on \(instance.baseURL), or it is private and this call was "
                    + "unauthenticated (gitlab.setup binds a login to this project)."
            default:
                return nil
            }
        }
        switch response.status {
        case 401:
            return "the token from \(token.source.label) was rejected by \(instance.baseURL) (revoked or expired?); "
                + "run gitlab.setup to bind a valid token."
        case 404:
            return "the resource does not exist on \(instance.baseURL), or the token from \(token.source.label) cannot see it."
        case 403:
            return "the token from \(token.source.label) lacks the permission or scope for this call "
                + "(write calls need the api scope and a sufficient project role)."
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
