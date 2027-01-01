import FeatureKit
import Foundation
import ToolCore

struct GitLabAPITool: GitLabTool {
    static let methods = ["GET", "POST", "PUT", "PATCH", "DELETE"]

    static let spec = FeatureToolSpec(
        "gitlab.api",
        "Calls any GitLab REST endpoint of the instance in use and returns the status and the JSON response, cut to maxBytes. Use it for what the other gitlab.* tools do not cover. path is relative to /api/v4 (for example \"/projects/{project}/repository/branches\"); {project} is replaced with the URL-encoded id of project or of the origin remote. The path \"/graphql\" calls the GraphQL endpoint (/api/graphql). GET is read-only. Every other method changes state on GitLab (POST /graphql included): ZenCODE asks the user for approval before it runs the call; pass confirm=true to perform the change. Without confirm=true a non-GET call refuses and sends nothing.",
        params: [
            FeatureToolParameter("method", .string, "GET (default), POST, PUT, PATCH, or DELETE.", allowed: methods),
            FeatureToolParameter("path", .string, "API path relative to /api/v4, for example \"/projects/{project}/repository/branches\"."),
            FeatureToolParameter("query", .object, "Query parameters as an object."),
            FeatureToolParameter("body", .any, "JSON request body for POST, PUT, PATCH, DELETE."),
            FeatureToolParameter("paginate", .boolean, "For GET: follow the next pages and merge the results (default false)."),
            FeatureToolParameter("maxPages", .integer, "Page limit with paginate, 1-20 (default 5)."),
            FeatureToolParameter("maxBytes", .integer, "Byte limit for the response body, 1000-400000 (default 20000).")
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
        FeatureAPIPath.dropFragment(from: &path)
        let query = FeatureAPIPath.takeQuery(from: &path)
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
        return Target(root: .rest, path: FeatureAPIPath.encode(path), query: query)
    }

    /// Only a GET changes nothing, so the spec's `mutating` does not apply.
    static var hostContract: ToolHostContract? { ToolHostContract(requiresPreflight: true) }

    func preflight(_ args: FeatureArguments, context _: FeatureContext) async throws -> FeatureToolPreflight {
        guard try Self.method(args) != "GET" else { return FeatureToolPreflight() }
        return try .approval(of: Self.spec, arguments: args)
    }

    private static func method(_ args: FeatureArguments) throws -> String {
        try args.choice("method", methods, lowercase: false) ?? "GET"
    }

    func perform(_ args: FeatureArguments, _ runtime: GLRuntime) async throws -> String {
        let method = try Self.method(args)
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
        let maxBytes = FeatureText.clamp(args.int("maxBytes"), default: 20_000, in: 1_000...400_000)

        let request = GitLabRequest(method, target.path, query: query, body: body, root: target.root)
        var response = try await client.send(request)
        let shownPath = target.root == .graphQL ? "/api/graphql" : "/api/v4\(target.path)"
        var header = "HTTP \(response.status) \(method) \(shownPath) on \(client.instance.baseURL)"
        var payload = response.json
        if method == "GET", args.bool("paginate") == true, let firstPage = payload {
            let maxPages = FeatureText.clamp(args.int("maxPages"), default: 5, in: 1...20)
            var pages = [firstPage]
            while pages.count < maxPages, let next = try await client.nextPage(after: response, of: request) {
                response = next
                pages.append(response.json ?? .null)
            }
            payload = .merging(pages: pages)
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
        return header + "\n" + FeatureText.clip(bodyText, maxBytes: maxBytes)
    }
}
