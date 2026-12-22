import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import ToolCore

/// One HTTP exchange of a REST feature.
public protocol FeatureHTTPTransport: Sendable {
    /// Performs exactly one HTTP exchange without following redirects.
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// URLSession transport. Redirects are never followed automatically so the
/// client decides, hop by hop, whether the credentials may travel. TLS
/// validation is the platform's (system trust store): no option weakens it.
public final class FeatureURLSessionTransport: NSObject, FeatureHTTPTransport, URLSessionTaskDelegate, @unchecked Sendable {
    private struct NonHTTPResponse: LocalizedError {
        let errorDescription: String? = "the server returned a non-HTTP response."
    }

    private var session: URLSession!

    public override init() {
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 300
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw NonHTTPResponse() }
        return (data, http)
    }

    public func urlSession(
        _: URLSession,
        task _: URLSessionTask,
        willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest _: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

public struct FeatureHTTPResponse: Sendable {
    public let status: Int
    /// Header names are lowercased.
    public let headers: [String: String]
    public let data: Data

    public init(_ response: HTTPURLResponse, data: Data) {
        self.status = response.statusCode
        self.headers = response.allHeaderFields.reduce(into: [:]) { headers, field in
            headers[String(describing: field.key).lowercased()] = String(describing: field.value)
        }
        self.data = data
    }

    public var json: JSONValue? {
        guard !data.isEmpty else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    public var text: String { String(decoding: data, as: UTF8.self) }

    /// URL of the next page from the `Link` header, when any.
    public var nextLinkURL: URL? {
        for part in headers["link"]?.split(separator: ",") ?? [] {
            let segments = part.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            guard segments.contains(where: { $0.replacingOccurrences(of: " ", with: "") == "rel=\"next\"" }),
                  let target = segments.first, target.hasPrefix("<"), target.hasSuffix(">") else { continue }
            return URL(string: String(target.dropFirst().dropLast()))
        }
        return nil
    }

    /// The request that follows this redirect, or nil when it is not one. The
    /// body travels only with the methods that keep it (307 and 308);
    /// `baseRequest` decides, for the new URL, which credentials do.
    public func redirect(
        from current: URLRequest,
        baseRequest: (_ url: URL, _ method: String) throws -> URLRequest
    ) rethrows -> URLRequest? {
        guard [301, 302, 303, 307, 308].contains(status),
              let location = headers["location"],
              let target = URL(string: location, relativeTo: current.url)?.absoluteURL else { return nil }
        let method = [307, 308].contains(status) ? (current.httpMethod ?? "GET") : "GET"
        var next = try baseRequest(target, method)
        if method != "GET", method != "HEAD" {
            next.httpBody = current.httpBody
            if let contentType = current.value(forHTTPHeaderField: "Content-Type") {
                next.setValue(contentType, forHTTPHeaderField: "Content-Type")
            }
        }
        return next
    }
}

/// Handling of a caller-supplied API path.
public enum FeatureAPIPath {
    /// Moves an inline query string out of `path`.
    public static func takeQuery(from path: inout String) -> [(name: String, value: String)] {
        guard let mark = path.firstIndex(of: "?") else { return [] }
        let inline = path[path.index(after: mark)...]
        path = String(path[..<mark])
        return inline.split(separator: "&").map { pair in
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            let value = parts.count > 1 ? parts[1] : ""
            return (parts[0].removingPercentEncoding ?? parts[0], value.removingPercentEncoding ?? value)
        }
    }

    public static func dropFragment(from path: inout String) {
        if let fragment = path.firstIndex(of: "#") { path = String(path[..<fragment]) }
    }

    /// Percent-encodes what needs it, keeping the escapes already present.
    public static func encode(_ path: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.insert("%")
        return path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
    }

    /// Whether `path` is absolute, already encoded, and cannot leave the API root.
    public static func isValid(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.hasPrefix("//") && !path.contains("\\")
            && !path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." })
            && !path.contains("?") && !path.contains("#")
            && path.unicodeScalars.allSatisfy { $0.value > 0x20 && $0.value != 0x7F }
    }

    /// The query string of `items`, with everything outside the RFC 3986
    /// unreserved characters percent-encoded: `+` included (a form decoder
    /// reads it as a space, and opaque cursors contain it), and `&` and `=`,
    /// which would split the parameter. `nil` without items.
    public static func percentEncodedQuery(_ items: [URLQueryItem]) -> String? {
        guard !items.isEmpty else { return nil }
        let unreserved = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
        )
        func encode(_ value: String) -> String {
            value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
        }
        return items
            .map { item in
                guard let value = item.value else { return encode(item.name) }
                return "\(encode(item.name))=\(encode(value))"
            }
            .joined(separator: "&")
    }
}
