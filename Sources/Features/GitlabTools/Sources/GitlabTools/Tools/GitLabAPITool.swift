import Foundation
import ToolCore

struct GitLabAPITool: GitLabTool {
    static let methods = ["GET", "POST", "PUT", "PATCH", "DELETE"]

    static let spec = GLToolSpec(
        "gitlab.api",
        "Calls any GitLab REST endpoint of the instance in use and returns the status and the JSON response, cut to maxBytes. Use it for what the other gitlab.* tools do not cover. path is relative to /api/v4 (for example \"/projects/{project}/repository/branches\"); {project} is replaced with the URL-encoded id of project or of the origin remote. The path \"/graphql\" calls the GraphQL endpoint (/api/graphql). GET is read-only. Every other method changes state on GitLab (POST /graphql included): ask the user for explicit approval first, then pass confirm=true; without confirm=true a non-GET call refuses and sends nothing (a cooperative, feature-level gate).",
        params: [
            GLParam("method", .string, "GET (default), POST, PUT, PATCH, or DELETE.", allowed: methods),
            GLParam("path", .string, "API path relative to /api/v4, for example \"/projects/{project}/repository/branches\"."),
            GLParam("query", .object, "Query parameters as an object."),
            GLParam("body", .any, "JSON request body for POST, PUT, PATCH, DELETE."),
            GLParam("paginate", .boolean, "For GET: follow the next pages and merge the results (default false)."),
            GLParam("maxPages", .integer, "Page limit with paginate, 1-20 (default 5)."),
            GLParam("maxBytes", .integer, "Byte limit for the response body, 1000-400000 (default 20000).")
        ],
        required: ["path"],
        confirmParam: true,
        outputCeiling: 420_000,
        title: "GitLab API", action: "Call", kind: .other, target: ["method", "path"]
    )

    struct Target {
        var root: GitLabRequest.Root
        var path: String
        var query: [(name: String, value: String)]
    }

    /// Normalizes the caller's path: strips the instance origin and the
    /// `/api/v4` prefix, fills `{project}`, moves an inline query string into
    /// `query`, and percent-encodes what needs it.
    static func target(
        path raw: String,
        instance: GitLabInstance,
        project: () throws -> GitLabProjectRef
    ) throws -> Target {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.lowercased().hasPrefix(instance.baseURL.lowercased()) {
            path = String(path.dropFirst(instance.baseURL.count))
        }
        guard !path.contains("://") else {
            throw GitLabToolsError.invalidArgument(
                "path must be a path below \(instance.baseURL)/api/v4, not another URL."
            )
        }
        if !path.hasPrefix("/") { path = "/" + path }
        if !instance.pathPrefix.isEmpty, path.hasPrefix(instance.pathPrefix + "/api/") {
            path = String(path.dropFirst(instance.pathPrefix.count))
        }
        if let fragment = path.firstIndex(of: "#") { path = String(path[..<fragment]) }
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
        let trimmed = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        if trimmed == "/graphql" || trimmed == "/api/graphql" {
            return Target(root: .graphQL, path: "/graphql", query: query)
        }
        if path == "/api/v4" || path.hasPrefix("/api/v4/") {
            path = String(path.dropFirst("/api/v4".count))
            if path.isEmpty { path = "/" }
        }
        if path.contains("{project}") {
            path = path.replacingOccurrences(of: "{project}", with: try project().encoded)
        }
        var allowed = CharacterSet.urlPathAllowed
        allowed.insert("%")
        path = path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
        return Target(root: .rest, path: path, query: query)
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

    func perform(_ args: GLArgs, _ runtime: GLRuntime) async throws -> String {
        let method = try args.choice("method", Self.methods, lowercase: false) ?? "GET"
        if method != "GET" {
            try runtime.authorizeMutation(tool: "\(Self.spec.name) with method \(method)", confirm: args.bool("confirm"))
        }
        let client = try runtime.client()
        let target = try Self.target(path: try args.requireString("path"), instance: client.instance) {
            try runtime.gitlabProject(args)
        }
        guard target.root == .rest || method == "POST" else {
            throw GitLabToolsError.invalidArgument("the GraphQL endpoint accepts POST only.")
        }
        var query = target.query
        if let object = args.value("query")?.objectValue {
            for key in object.keys.sorted() {
                if let value = object[key]?.flexibleStringValue { query.append((key, value)) }
            }
        }
        let body = method == "GET" ? nil : args.value("body")
        let maxBytes = GitLabText.clamp(args.int("maxBytes"), default: 20_000, in: 1_000...400_000)

        let request = GitLabRequest(method, target.path, query: query, body: body, root: target.root)
        var response = try await client.send(request)
        let shownPath = target.root == .graphQL ? "/api/graphql" : "/api/v4\(target.path)"
        var header = "HTTP \(response.status) \(method) \(shownPath) on \(client.instance.baseURL)"
        var payload = response.json
        if method == "GET", args.bool("paginate") == true, let firstPage = payload {
            let maxPages = GitLabText.clamp(args.int("maxPages"), default: 5, in: 1...20)
            var pages = [firstPage]
            while pages.count < maxPages, let next = try await client.nextPage(after: response, of: request) {
                response = next
                pages.append(response.json ?? .null)
            }
            payload = Self.merge(pages)
            header += " — \(pages.count) pages" + (response.hasNextPage ? ", more available (raise maxPages)" : ", complete")
        } else if response.hasNextPage {
            header += " — more pages available (paginate=true or query page)"
        }
        if let total = response.headers["x-total"]?.nilIfBlank { header += " — total \(total)" }
        let bodyText: String
        if let payload {
            bodyText = payload.prettyPrinted()
        } else {
            bodyText = response.text.nilIfBlank ?? "(empty body)"
        }
        return header + "\n" + GitLabText.clip(bodyText, maxBytes: maxBytes)
    }
}
