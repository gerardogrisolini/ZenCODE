import Foundation
import ToolCore

/// Request parsing, responses, and origin checks of the loopback setup pages
/// (platform-neutral). The transports only move bytes.
public enum FeatureSetupHTTP {
    /// Upper bound of one request (headers plus form body) read from a connection.
    public static let maximumRequestSize = 64 * 1024

    public struct Request: Sendable {
        public let method: String
        public let path: String
        /// Header names are lowercased.
        public let headers: [String: String]
        public let body: Data
        let isComplete: Bool
    }

    /// What the server writes back before closing the connection.
    public struct Response: Sendable, Equatable {
        public let statusCode: Int
        public let html: String

        public init(statusCode: Int, html: String) {
            self.statusCode = statusCode
            self.html = html
        }

        /// The complete HTTP/1.1 message: status line, headers, and body.
        public func serialized() -> Data {
            let body = Data(html.utf8)
            let header = [
                "HTTP/1.1 \(statusCode) \(Self.reasonPhrase(statusCode))",
                "Content-Type: text/html; charset=utf-8",
                "Content-Length: \(body.count)",
                // The page embeds the one-time form token: never cache it.
                // `same-origin` rather than `no-referrer`: under `no-referrer` a
                // browser sends `Origin: null` on the form POST, which
                // `isLoopbackOrigin` rejects as a cross-site submission.
                "Cache-Control: no-store",
                "Referrer-Policy: same-origin",
                "X-Content-Type-Options: nosniff",
                "X-Frame-Options: DENY",
                "Connection: close",
                "",
                ""
            ].joined(separator: "\r\n")
            return Data(header.utf8) + body
        }

        private static func reasonPhrase(_ statusCode: Int) -> String {
            switch statusCode {
            case 200: return "OK"
            case 403: return "Forbidden"
            case 404: return "Not Found"
            case 405: return "Method Not Allowed"
            case 409: return "Conflict"
            case 413: return "Content Too Large"
            default: return "Status \(statusCode)"
            }
        }
    }

    /// Accumulates the bytes of one connection until they form a complete
    /// request, enforcing the request size limit before anything is parsed.
    public struct RequestReader: Sendable {
        public enum Outcome: Sendable {
            case incomplete
            case request(Request)
            case tooLarge
        }

        private var buffer = Data()

        public init() {}

        public mutating func append(_ data: Data) -> Outcome {
            buffer.append(data)
            if buffer.count > maximumRequestSize { return .tooLarge }
            if let request = parse(buffer), request.isComplete { return .request(request) }
            return .incomplete
        }
    }

    static func parse(_ data: Data) -> Request? {
        guard let headerRange = data.range(of: Data("\r\n\r\n".utf8)),
              let headerText = String(data: data.subdata(in: data.startIndex ..< headerRange.lowerBound), encoding: .utf8) else {
            return nil
        }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0]).uppercased()
        let target = String(parts[1])
        let path = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[line.startIndex ..< colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let body = data.subdata(in: headerRange.upperBound ..< data.endIndex)
        let contentLength = headers["content-length"].flatMap { Int($0) } ?? 0
        return Request(
            method: method,
            path: path,
            headers: headers,
            body: body,
            isComplete: method == "POST" ? body.count >= contentLength : true
        )
    }

    static func parseFormURLEncoded(_ data: Data) -> [String: String] {
        guard let text = String(data: data, encoding: .utf8) else { return [:] }
        var result: [String: String] = [:]
        for pair in text.split(separator: "&") {
            let components = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let rawKey = components.first else { continue }
            result[formDecode(String(rawKey))] = components.count > 1 ? formDecode(String(components[1])) : ""
        }
        return result
    }

    private static func formDecode(_ value: String) -> String {
        let spaced = value.replacingOccurrences(of: "+", with: " ")
        return spaced.removingPercentEncoding ?? spaced
    }

    static func makeFormToken() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0 ..< 32)
            .map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }
            .joined()
    }

    /// Compares two tokens without short-circuiting on the first mismatch.
    static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        guard left.count == right.count, !left.isEmpty else { return false }
        var difference: UInt8 = 0
        for index in left.indices {
            difference |= left[index] ^ right[index]
        }
        return difference == 0
    }

    /// Accepts `127.0.0.1`, `localhost` and `[::1]` with or without a port. A
    /// missing header is tolerated (HTTP/1.0 clients); browsers always send it.
    static func isLoopbackHost(_ hostHeader: String?) -> Bool {
        guard let hostHeader = hostHeader?.trimmingCharacters(in: .whitespaces).nilIfBlank else { return true }
        return isLoopbackAuthority(hostHeader)
    }

    /// Accepts a missing `Origin` (same-origin form posts from some clients
    /// omit it) or an explicit loopback `http://` origin. A cross-site form
    /// post always carries the foreign origin and is rejected.
    static func isLoopbackOrigin(_ originHeader: String?) -> Bool {
        guard let origin = originHeader?.trimmingCharacters(in: .whitespaces).nilIfBlank else { return true }
        guard origin.lowercased() != "null",
              let components = URLComponents(string: origin),
              components.scheme?.lowercased() == "http",
              let host = components.host else {
            return false
        }
        return isLoopbackAuthority(host)
    }

    private static func isLoopbackAuthority(_ authority: String) -> Bool {
        let loopbackHosts: Set<String> = ["127.0.0.1", "localhost", "::1"]
        var value = authority.lowercased()
        if loopbackHosts.contains(value) { return true }
        if value.hasPrefix("[") {
            // Bracketed IPv6 literal, optionally followed by `:port`.
            guard let close = value.firstIndex(of: "]") else { return false }
            value = String(value[value.index(after: value.startIndex) ..< close])
        } else if let colon = value.lastIndex(of: ":"), value[colon...].dropFirst().allSatisfy(\.isNumber) {
            value = String(value[..<colon])
        }
        return loopbackHosts.contains(value)
    }
}
