import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import ToolCore

/// Read-only Confluence Cloud client.
///
/// Documents come from REST API v2 (`/wiki/api/v2/…`) and CQL search from v1
/// (`/wiki/rest/api/search`). Every call is an authenticated `GET` built by
/// `ConfluenceRequestBuilder`, so the service cannot write, cannot leave the
/// configured HTTPS origin, and cannot be pointed at an arbitrary URL.
actor ConfluenceRESTService {
    /// Responses larger than this are refused instead of parsed.
    static let maximumResponseBytes = 16 * 1_024 * 1_024

    private let configuration: AtlassianSiteConfiguration
    private let apiToken: String
    private let transport: any ConfluenceHTTPTransport

    init(configuration: AtlassianSiteConfiguration, apiToken: String, transport: any ConfluenceHTTPTransport) {
        self.configuration = configuration
        self.apiToken = apiToken
        self.transport = transport
    }

    // MARK: - Resources

    func spaces(_ page: ConfluencePageRequest) async throws -> ConfluenceListPage<ConfluenceSpace> {
        let path = "/wiki/api/v2/spaces"
        let response = try await get(path, page.queryItems, resource: "the space list")
        return list(response, path: path, ConfluenceParser.space)
    }

    func search(cql: String, page: ConfluencePageRequest) async throws -> ConfluenceSearchPage {
        let path = ConfluenceRequestBuilder.searchPath
        let query = [
            URLQueryItem(name: "cql", value: cql),
            URLQueryItem(name: "expand", value: "content.space,content.version")
        ] + page.queryItems
        let response = try await get(path, query, resource: "the search")
        return ConfluenceSearchPage(
            page: list(response, path: path, ConfluenceParser.searchResult),
            totalSize: response.json["totalSize"]?.intValue,
            cql: cql
        )
    }

    /// Loads one page with its `atlas_doc_format` body, then its space. The
    /// space lookup is best-effort: a page the account can read stays readable
    /// when the space details are not.
    func page(id: String) async throws -> ConfluencePageDocument {
        let response = try await get(
            "/wiki/api/v2/pages/\(id)",
            [
                URLQueryItem(name: "body-format", value: "atlas_doc_format"),
                URLQueryItem(name: "include-version", value: "true")
            ],
            resource: "page \(id)"
        )
        guard var document = ConfluenceParser.page(response.json) else {
            throw ConfluenceToolsError.invalidResponse("Confluence returned page \(id) without an identifier.")
        }
        if let spaceId = document.spaceId, ConfluencePageReference.isValidIdentifier(spaceId) {
            document.space = try await optional {
                let space = try await self.get("/wiki/api/v2/spaces/\(spaceId)", [], resource: "space \(spaceId)")
                return ConfluenceParser.space(space.json)
            }
        }
        return document
    }

    func children(pageId: String, page: ConfluencePageRequest) async throws -> ConfluenceListPage<ConfluenceChild> {
        let path = "/wiki/api/v2/pages/\(pageId)/direct-children"
        let response = try await get(path, page.queryItems, resource: "the children of page \(pageId)")
        return list(response, path: path, ConfluenceParser.child)
    }

    /// Content types that have an `ancestors` endpoint, and its collection name.
    static let ancestorCollections = [
        "page": "pages",
        "folder": "folders",
        "whiteboard": "whiteboards",
        "database": "databases",
        "embed": "embeds"
    ]

    /// One window of ancestors of `id` (a page, or the content named by a
    /// continuation cursor). The endpoint has no cursor: it returns at most
    /// `limit` ancestors, highest first, and a full window is continued from
    /// its first ancestor, whatever its type.
    func ancestors(id: String, type: String, limit: Int) async throws -> ConfluenceAncestorPage {
        guard let collection = Self.ancestorCollections[type] else {
            throw ConfluenceToolsError.invalidArgument("Unsupported ancestor content type '\(type)'.")
        }
        let response = try await get(
            "/wiki/api/v2/\(collection)/\(id)/ancestors",
            [URLQueryItem(name: "limit", value: String(limit))],
            resource: "the ancestors of \(type) \(id)"
        )
        var ancestors = ConfluenceParser.results(in: response.json).compactMap(ConfluenceParser.ancestor)

        // The endpoint returns only id and type. Page titles come from one
        // batched, best-effort lookup; other content types keep their id.
        let pageIds = ancestors
            .filter { $0.type == "page" && $0.title == nil && ConfluencePageReference.isValidIdentifier($0.id) }
            .map(\.id)
        if !pageIds.isEmpty {
            let titles = try await optional { () -> [String: String] in
                let pages = try await self.get(
                    "/wiki/api/v2/pages",
                    [
                        URLQueryItem(name: "id", value: pageIds.joined(separator: ",")),
                        URLQueryItem(name: "limit", value: String(max(pageIds.count, 1)))
                    ],
                    resource: "the ancestor titles"
                )
                var titles: [String: String] = [:]
                for entry in ConfluenceParser.results(in: pages.json) {
                    if let id = entry["id"]?.identifierText, let title = entry["title"]?.text {
                        titles[id] = title
                    }
                }
                return titles
            } ?? [:]
            ancestors = ancestors.map { ancestor in
                var ancestor = ancestor
                ancestor.title = ancestor.title ?? titles[ancestor.id]
                return ancestor
            }
        }

        var nextCursor: String?
        if ancestors.count >= limit, let first = ancestors.first,
           Self.ancestorCollections[first.type] != nil,
           ConfluencePageReference.isValidIdentifier(first.id) {
            nextCursor = "\(first.type):\(first.id)"
        }
        return ConfluenceAncestorPage(ancestors: ancestors, nextCursor: nextCursor)
    }

    func history(pageId: String, page: ConfluencePageRequest) async throws -> ConfluenceListPage<ConfluenceVersion> {
        let path = "/wiki/api/v2/pages/\(pageId)/versions"
        let query = page.queryItems + [URLQueryItem(name: "sort", value: "-modified-date")]
        let response = try await get(path, query, resource: "the history of page \(pageId)")
        return list(response, path: path) { ConfluenceParser.version($0) }
    }

    func comments(
        pageId: String,
        kind: ConfluenceCommentKind,
        page: ConfluencePageRequest
    ) async throws -> ConfluenceListPage<ConfluenceComment> {
        let path = "/wiki/api/v2/pages/\(pageId)/\(kind.pathComponent)"
        let query = page.queryItems + [URLQueryItem(name: "body-format", value: "atlas_doc_format")]
        let response = try await get(path, query, resource: "the \(kind.rawValue) comments of page \(pageId)")
        return list(response, path: path) { ConfluenceParser.comment($0, kind: kind) }
    }

    func attachments(
        pageId: String,
        page: ConfluencePageRequest
    ) async throws -> ConfluenceListPage<ConfluenceAttachment> {
        let path = "/wiki/api/v2/pages/\(pageId)/attachments"
        let response = try await get(path, page.queryItems, resource: "the attachments of page \(pageId)")
        return list(response, path: path, ConfluenceParser.attachment)
    }

    // MARK: - Transport

    private struct JSONResponse {
        let json: JSONValue
        let http: ConfluenceHTTPResponse
    }

    private func list<Item: Sendable>(
        _ response: JSONResponse,
        path: String,
        _ parse: (JSONValue) -> Item?
    ) -> ConfluenceListPage<Item> {
        // Confluence writes next links with or without the `/wiki` context
        // path (the v1 search returns `/rest/api/search?…`).
        var expectedPaths: Set<String> = [path]
        if path.hasPrefix("/wiki/") {
            expectedPaths.insert(String(path.dropFirst("/wiki".count)))
        }
        let next = ConfluencePagination.nextCursor(
            body: response.json,
            headers: response.http,
            siteURL: configuration.siteURL,
            expectedPaths: expectedPaths
        )
        return ConfluenceListPage(
            items: ConfluenceParser.results(in: response.json).compactMap(parse),
            nextCursor: next.cursor,
            continuationRejected: next.rejected
        )
    }

    /// Runs a secondary lookup whose failure must not fail the tool. Missing
    /// permissions, absence, and server-side errors yield `nil`; cancellation
    /// and credential problems still propagate.
    private func optional<T: Sendable>(_ operation: () async throws -> T?) async throws -> T? {
        do {
            return try await operation()
        } catch let error as ConfluenceToolsError {
            switch error {
            case .accessDenied, .notFound, .badRequest, .serverError, .unexpectedStatus, .invalidResponse, .transport:
                return nil
            default:
                throw error
            }
        }
    }

    private var authorization: String {
        "Basic \(Data("\(configuration.email):\(apiToken)".utf8).base64EncodedString())"
    }

    private func get(_ path: String, _ queryItems: [URLQueryItem], resource: String) async throws -> JSONResponse {
        try Task.checkCancellation()
        let request = try ConfluenceRequestBuilder.request(
            siteURL: configuration.siteURL,
            path: path,
            queryItems: queryItems,
            authorization: authorization
        )

        let response: ConfluenceHTTPResponse
        do {
            response = try await transport.send(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as ConfluenceToolsError {
            throw error
        } catch let error as URLError {
            throw ConfluenceToolsError.transport(Self.describe(error))
        } catch {
            // The description of an unexpected failure is not under the
            // feature's control, so it is not reported.
            throw ConfluenceToolsError.transport("the request failed.")
        }
        try Task.checkCancellation()

        guard response.body.count <= Self.maximumResponseBytes else {
            throw ConfluenceToolsError.invalidResponse(
                "Confluence returned a response larger than \(Self.maximumResponseBytes / 1_048_576) MB for \(resource); "
                    + "request fewer items with limit."
            )
        }
        // The body of an error response is neither decoded nor reported.
        switch response.statusCode {
        case 200..<300:
            break
        case 300..<400:
            throw ConfluenceToolsError.redirectRefused(statusCode: response.statusCode)
        case 400:
            throw ConfluenceToolsError.badRequest(resource: resource)
        case 401:
            throw ConfluenceToolsError.authenticationFailed
        case 403:
            throw ConfluenceToolsError.accessDenied(resource: resource)
        case 404:
            throw ConfluenceToolsError.notFound(resource: resource)
        case 429:
            throw ConfluenceToolsError.rateLimited(retryAfter: Self.retryAfter(response.header("Retry-After")))
        case 500..<600:
            throw ConfluenceToolsError.serverError(statusCode: response.statusCode)
        default:
            throw ConfluenceToolsError.unexpectedStatus(statusCode: response.statusCode)
        }

        guard let json = ConfluenceJSON.decode(response.body), json.objectValue != nil else {
            throw ConfluenceToolsError.invalidResponse(
                "Confluence returned a response for \(resource) that is not a JSON object or is nested too deeply. "
                    + "Check that Confluence is enabled on the configured Atlassian site."
            )
        }
        return JSONResponse(json: json, http: response)
    }

    /// The longest delay reported; a larger value is not a plausible hint.
    static let maximumRetryAfterSeconds = 7 * 24 * 60 * 60

    /// `Retry-After` is a number of seconds or an HTTP date (RFC 9110). The
    /// header is parsed, never echoed: seconds are reported as a number and a
    /// date is formatted again from the parsed instant, so no other text —
    /// whatever a response puts in the header — can reach the output.
    static func retryAfter(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty, value.utf8.count <= 40 else {
            return nil
        }
        if value.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) {
            guard let seconds = Int(value), seconds <= maximumRetryAfterSeconds else { return nil }
            return seconds == 1 ? "1 second" : "\(seconds) seconds"
        }
        return httpDate(value)
    }

    /// Strict parser of the preferred HTTP date form (IMF-fixdate, RFC 9110),
    /// for example `Wed, 21 Oct 2026 07:28:00 GMT`. The result is rebuilt from
    /// the parsed numbers as `2026-10-21T07:28:00Z`. Parsing by hand keeps the
    /// behavior identical on every platform and accepts no trailing text.
    static func httpDate(_ value: String) -> String? {
        let weekdays = ["Mon,", "Tue,", "Wed,", "Thu,", "Fri,", "Sat,", "Sun,"]
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        func number(_ text: Substring, digits: Int, in range: ClosedRange<Int>) -> Int? {
            guard text.utf8.count == digits, text.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
                  let number = Int(text), range.contains(number) else {
                return nil
            }
            return number
        }
        let parts = value.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 6, weekdays.contains(String(parts[0])), parts[5] == "GMT",
              let day = number(parts[1], digits: 2, in: 1...31),
              let monthIndex = months.firstIndex(of: String(parts[2])),
              let year = number(parts[3], digits: 4, in: 1970...9999) else {
            return nil
        }
        let time = parts[4].split(separator: ":", omittingEmptySubsequences: false)
        guard time.count == 3,
              let hour = number(time[0], digits: 2, in: 0...23),
              let minute = number(time[1], digits: 2, in: 0...59),
              let second = number(time[2], digits: 2, in: 0...60) else {
            return nil
        }
        func padded(_ number: Int, _ width: Int = 2) -> String {
            let text = String(number)
            return String(repeating: "0", count: max(0, width - text.count)) + text
        }
        return "\(padded(year, 4))-\(padded(monthIndex + 1))-\(padded(day))T\(padded(hour)):\(padded(minute)):\(padded(second))Z"
    }

    private static func describe(_ error: URLError) -> String {
        switch error.code {
        case .timedOut:
            return "the request timed out."
        case .notConnectedToInternet, .networkConnectionLost:
            return "the network connection is unavailable."
        case .cannotFindHost, .dnsLookupFailed:
            return "the configured Atlassian site host could not be resolved."
        case .cannotConnectToHost:
            return "the configured Atlassian site could not be reached."
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
            return "the TLS connection to the configured Atlassian site could not be established."
        default:
            return "the request failed (URL error \(error.code.rawValue))."
        }
    }
}
