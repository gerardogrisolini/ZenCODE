import FeatureKit
import Foundation
import ToolCore

struct GitHubAPITool: GitHubTool {
    static let methods = ["GET", "POST", "PUT", "PATCH", "DELETE"]

    static let spec = FeatureToolSpec(
        "github.api",
        "Calls any GitHub REST endpoint below https://api.github.com and returns the status and the JSON response, cut to maxBytes. Use it for what the other github.* tools do not cover. path may contain {owner} and {repo}, filled from repo or the origin remote. GET is read-only. Every other method changes state on GitHub (POST /graphql included): ZenCODE asks the user for approval before it runs the call; pass confirm=true to perform the change. Without it the tool refuses and sends nothing.",
        params: [
            FeatureToolParameter("method", .string, "GET (default), POST, PUT, PATCH, or DELETE.", allowed: methods),
            FeatureToolParameter("path", .string, "API path, for example \"/repos/{owner}/{repo}/branches\"."),
            FeatureToolParameter("query", .object, "Query parameters as an object."),
            FeatureToolParameter("body", .any, "JSON request body for POST, PUT, PATCH, DELETE."),
            FeatureToolParameter("paginate", .boolean, "For GET: follow the next pages and merge the results (default false)."),
            FeatureToolParameter("maxPages", .integer, "Page limit with paginate, 1-20 (default 5)."),
            FeatureToolParameter("maxBytes", .integer, "Byte limit for the response body, 1000-400000 (default 20000).")
        ],
        required: ["path"],
        confirmParam: true,
        outputCeiling: 420_000,
        title: "GitHub API", action: "Call", kind: .other, target: ["method", "path"]
    )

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
            path = path.replacingOccurrences(of: "{owner}", with: FeatureText.pathSegment(repo.owner))
                .replacingOccurrences(of: "{repo}", with: FeatureText.pathSegment(repo.name))
        }
        let query = FeatureAPIPath.takeQuery(from: &path)
        FeatureAPIPath.dropFragment(from: &path)
        return (FeatureAPIPath.encode(path), query)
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

    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        let method = try Self.method(args)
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
        let maxBytes = FeatureText.clamp(args.int("maxBytes"), default: 20_000, in: 1_000...400_000)

        var response = try await runtime.client.send(GitHubRequest(method, target.path, query: query, body: body))
        var header = "HTTP \(response.status) \(method) \(target.path)"
        var payload = response.json
        if method == "GET", args.bool("paginate") == true, let firstPage = payload {
            let maxPages = FeatureText.clamp(args.int("maxPages"), default: 5, in: 1...20)
            var pages = [firstPage]
            while pages.count < maxPages, let next = response.nextLinkURL {
                response = try await runtime.client.sendPage(next)
                pages.append(response.json ?? .null)
            }
            payload = .merging(pages: pages)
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
        return header + "\n" + FeatureText.clip(bodyText, maxBytes: maxBytes)
    }
}
