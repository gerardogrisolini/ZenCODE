import Foundation
import ToolCore

/// One page of a Confluence list.
struct ConfluenceListPage<Item: Sendable>: Sendable {
    var items: [Item]
    /// Opaque cursor of the next page, already validated.
    var nextCursor: String?
    /// `true` when Confluence announced a next page with a link that did not
    /// pass validation, so the continuation was dropped instead of followed.
    var continuationRejected: Bool

    init(items: [Item], nextCursor: String? = nil, continuationRejected: Bool = false) {
        self.items = items
        self.nextCursor = nextCursor
        self.continuationRejected = continuationRejected
    }
}

/// The validated `limit` and `cursor` of a list call.
struct ConfluencePageRequest: Sendable, Equatable {
    let limit: Int
    let cursor: String?

    init(limit: ConfluenceFlexibleInteger?, cursor: String?) throws {
        self.limit = try ConfluencePagination.validatedLimit(limit)
        self.cursor = try ConfluencePagination.validatedCursor(cursor)
    }

    init(limit: Int = ConfluencePagination.defaultLimit, cursor: String? = nil) throws {
        self.limit = try ConfluencePagination.validatedLimit(.value(limit))
        self.cursor = try ConfluencePagination.validatedCursor(cursor)
    }

    var queryItems: [URLQueryItem] {
        var items = [URLQueryItem(name: "limit", value: String(limit))]
        if let cursor {
            items.append(URLQueryItem(name: "cursor", value: cursor))
        }
        return items
    }
}

enum ConfluencePagination {
    static let defaultLimit = 20
    static let maximumLimit = 100
    static let maximumCursorBytes = 4_096

    /// Out-of-range and non-numeric limits are rejected rather than clamped, so
    /// a caller never believes it received more (or fewer) items than it asked.
    static func validatedLimit(_ limit: ConfluenceFlexibleInteger?) throws -> Int {
        guard let limit else { return defaultLimit }
        switch limit {
        case let .value(value):
            guard (1...maximumLimit).contains(value) else {
                throw ConfluenceToolsError.invalidArgument(
                    "limit must be between 1 and \(maximumLimit) (default \(defaultLimit)); got \(value)."
                )
            }
            return value
        case let .invalid(raw):
            throw ConfluenceToolsError.invalidArgument(
                "limit must be an integer between 1 and \(maximumLimit) (default \(defaultLimit)); got "
                    + "'\(ConfluenceDiagnostics.singleLine(raw, limit: 40))'."
            )
        }
    }

    /// A cursor is an opaque token returned by a previous call: printable
    /// ASCII without spaces, bounded in size. It is only ever sent as the
    /// percent-encoded value of the `cursor` query parameter, never as a URL.
    static func validatedCursor(_ cursor: String?) throws -> String? {
        guard let cursor = cursor?.nilIfBlank else { return nil }
        guard isValidCursor(cursor) else {
            throw ConfluenceToolsError.invalidArgument(
                "cursor is not valid. Pass the cursor exactly as returned by the previous call of the same tool "
                    + "with the same arguments; URLs are not accepted."
            )
        }
        return cursor
    }

    static func isValidCursor(_ cursor: String) -> Bool {
        guard !cursor.isEmpty, cursor.utf8.count <= maximumCursorBytes else { return false }
        guard cursor.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7F }) else { return false }
        // A cursor is a token, not a location.
        return !cursor.contains("://")
    }

    /// The cursor of the next page, taken from `_links.next` or, when the body
    /// has none, from the `Link: <…>; rel="next"` header.
    ///
    /// The link is never followed as is. It must be relative or point at the
    /// configured origin, and its path must be one of `expectedPaths`; only the
    /// value of its `cursor` parameter is kept.
    static func nextCursor(
        body: JSONValue,
        headers: ConfluenceHTTPResponse,
        siteURL: URL,
        expectedPaths: Set<String>
    ) -> (cursor: String?, rejected: Bool) {
        let candidate = body["_links"]?["next"]?.text ?? nextLinkTarget(inLinkHeader: headers.header("Link"))
        guard let candidate else { return (nil, false) }
        guard let cursor = cursor(inNextLink: candidate, siteURL: siteURL, expectedPaths: expectedPaths) else {
            return (nil, true)
        }
        return (cursor, false)
    }

    static func cursor(inNextLink link: String, siteURL: URL, expectedPaths: Set<String>) -> String? {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 4 * maximumCursorBytes,
              !trimmed.hasPrefix("//"),
              let components = URLComponents(string: trimmed) else {
            return nil
        }
        if components.scheme != nil || components.host != nil {
            guard let url = components.url, ConfluenceOriginPolicy.isSameOrigin(url, as: siteURL) else {
                return nil
            }
        } else {
            guard trimmed.hasPrefix("/") else { return nil }
        }
        guard expectedPaths.contains(components.path) else { return nil }
        // `percentEncodedQueryItems` + `removingPercentEncoding` keeps a literal
        // `+` as a plus sign: opaque cursors are base64-like, not form-encoded.
        let cursors = (components.percentEncodedQueryItems ?? []).filter { $0.name == "cursor" }
        guard cursors.count == 1,
              let value = cursors[0].value?.removingPercentEncoding,
              isValidCursor(value) else {
            return nil
        }
        return value
    }

    /// Target of the `rel="next"` entry of an RFC 8288 `Link` header.
    static func nextLinkTarget(inLinkHeader header: String?) -> String? {
        guard let header else { return nil }
        var index = header.startIndex
        while let open = header[index...].firstIndex(of: "<"),
              let close = header[open...].firstIndex(of: ">") {
            let target = String(header[header.index(after: open)..<close])
            let parametersEnd = header[close...].firstIndex(of: "<") ?? header.endIndex
            let parameters = header[header.index(after: close)..<parametersEnd].lowercased()
            let relations = parameters
                .split(separator: ";")
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t,")) }
                .filter { $0.hasPrefix("rel=") }
                .flatMap { parameter in
                    parameter.dropFirst(4)
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                        .split(separator: " ")
                        .map(String.init)
                }
            if relations.contains("next") {
                return target
            }
            index = parametersEnd
        }
        return nil
    }
}
