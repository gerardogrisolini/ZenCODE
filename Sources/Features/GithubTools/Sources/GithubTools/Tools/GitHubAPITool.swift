import Foundation
import ToolCore

struct GitHubAPITool: GitHubTool {
    static let methods = ["GET", "POST", "PUT", "PATCH", "DELETE"]

    static let spec = GHToolSpec(
        "github.api",
        "Calls any GitHub REST endpoint below https://api.github.com and returns the status and the JSON response, cut to maxBytes. Use it for what the other github.* tools do not cover. path may contain {owner} and {repo}, filled from repo or the origin remote. GET is read-only. Every other method changes state on GitHub (POST /graphql included): ask the user for explicit approval first, then pass confirm=true; without it the tool refuses and sends nothing.",
        params: [
            GHParam("method", .string, "GET (default), POST, PUT, PATCH, or DELETE.", allowed: methods),
            GHParam("path", .string, "API path, for example \"/repos/{owner}/{repo}/branches\"."),
            GHParam("query", .object, "Query parameters as an object."),
            GHParam("body", .any, "JSON request body for POST, PUT, PATCH, DELETE."),
            GHParam("paginate", .boolean, "For GET: follow the next pages and merge the results (default false)."),
            GHParam("maxPages", .integer, "Page limit with paginate, 1-20 (default 5)."),
            GHParam("maxBytes", .integer, "Byte limit for the response body, 1000-400000 (default 20000).")
        ],
        required: ["path"],
        confirmParam: true,
        outputCeiling: 420_000,
        title: "GitHub API", action: "Call", kind: .other, target: ["method", "path"]
    )

    struct Target: Equatable {
        var path: String
        var query: [String: String]
    }

    /// Normalizes the caller's path: strips the API origin, fills `{owner}`
    /// and `{repo}`, moves an inline query string into `query`, and
    /// percent-encodes what needs it.
    static func target(path raw: String, repository: () throws -> GitHubRepository) throws -> (path: String, query: [(name: String, value: String)]) {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://api.github.com", "http://api.github.com"] where path.lowercased().hasPrefix(prefix) {
            path = String(path.dropFirst(prefix.count))
        }
        guard !path.contains("://") else {
            throw GitHubToolsError.invalidArgument("path must be a path below https://api.github.com, not another URL.")
        }
        if !path.hasPrefix("/") { path = "/" + path }
        if path.contains("{owner}") || path.contains("{repo}") {
            let repo = try repository()
            path = path.replacingOccurrences(of: "{owner}", with: GitHubText.pathSegment(repo.owner))
                .replacingOccurrences(of: "{repo}", with: GitHubText.pathSegment(repo.name))
        }
        var query: [(name: String, value: String)] = []
        if let mark = path.firstIndex(of: "?") {
            let inline = path[path.index(after: mark)...]
            path = String(path[..<mark])
            for pair in inline.split(separator: "&") {
                let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let name = String(parts[0]).removingPercentEncoding ?? String(parts[0])
                let value = parts.count > 1 ? (String(parts[1]).removingPercentEncoding ?? String(parts[1])) : ""
                query.append((name, value))
            }
        }
        if let fragment = path.firstIndex(of: "#") { path = String(path[..<fragment]) }
        var allowed = CharacterSet.urlPathAllowed
        allowed.insert("%")
        path = path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
        return (path, query)
    }

    /// Merges paginated payloads: arrays are concatenated; for objects, the
    /// array-valued members are concatenated and the rest comes from page one.
    static func merge(_ pages: [JSONValue]) -> JSONValue {
        guard let first = pages.first, pages.count > 1 else { return pages.first ?? .null }
        if first.arrayValue != nil {
            return .array(pages.flatMap { $0.arrayValue ?? [] })
        }
        guard var merged = first.objectValue else { return .array(pages) }
        for page in pages.dropFirst() {
            for (key, value) in page.objectValue ?? [:] {
                if let more = value.arrayValue, let existing = merged[key]?.arrayValue {
                    merged[key] = .array(existing + more)
                }
            }
        }
        return .object(merged)
    }

    func perform(_ args: GHArgs, _ runtime: GHRuntime) async throws -> String {
        let method = try args.choice("method", Self.methods, lowercase: false) ?? "GET"
        if method != "GET" {
            try runtime.authorizeMutation(tool: "\(Self.spec.name) with method \(method)", confirm: args.bool("confirm"))
        }
        let target = try Self.target(path: try args.requireString("path")) { try runtime.repo(args) }
        var query = target.query
        if let object = args.value("query")?.objectValue {
            for key in object.keys.sorted() {
                if let value = object[key]?.flexibleStringValue { query.append((key, value)) }
            }
        }
        let body = method == "GET" ? nil : args.value("body")
        let maxBytes = GitHubText.clamp(args.int("maxBytes"), default: 20_000, in: 1_000...400_000)

        var response = try await runtime.client.send(GitHubRequest(method, target.path, query: query, body: body))
        var header = "HTTP \(response.status) \(method) \(target.path)"
        var payload = response.json
        if method == "GET", args.bool("paginate") == true, let firstPage = payload {
            let maxPages = GitHubText.clamp(args.int("maxPages"), default: 5, in: 1...20)
            var pages = [firstPage]
            while pages.count < maxPages, let next = response.nextPageURL {
                response = try await runtime.client.sendPage(next)
                pages.append(response.json ?? .null)
            }
            payload = Self.merge(pages)
            header += " — \(pages.count) pages" + (response.hasNextPage ? ", more available (raise maxPages)" : ", complete")
        } else if response.hasNextPage {
            header += " — more pages available (paginate=true or query page)"
        }
        if let remaining = response.headers["x-ratelimit-remaining"] { header += " — rate limit remaining \(remaining)" }
        let bodyText: String
        if let payload {
            bodyText = payload.prettyPrinted()
        } else {
            bodyText = response.text.nilIfBlank ?? "(empty body)"
        }
        return header + "\n" + GitHubText.clip(bodyText, maxBytes: maxBytes)
    }
}
