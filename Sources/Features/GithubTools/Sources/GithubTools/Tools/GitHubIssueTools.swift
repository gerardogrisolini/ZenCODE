import FeatureKit
import Foundation
import ToolCore

private let issueNumber = FeatureToolParameter("number", .integer, "Issue number.")

struct GitHubIssueListTool: GitHubTool {
    static let spec = FeatureToolSpec(
        "github.issueList",
        "Lists issues of a repository (pull requests are left out), one line each.",
        params: [
            FeatureToolParameter("state", .string, "open (default), closed, or all.", allowed: ["open", "closed", "all"]),
            FeatureToolParameter("labels", .stringArray, "Only issues with all these labels."),
            FeatureToolParameter("assignee", .string, "Login, \"none\", or \"*\"."),
            FeatureToolParameter("creator", .string, "Login of the author."),
            FeatureToolParameter("since", .string, "Only issues updated after this ISO 8601 timestamp."),
            FeatureToolParameter("sort", .string, "created (default), updated, or comments.", allowed: ["created", "updated", "comments"]),
            FeatureToolParameter("direction", .string, "asc or desc (default).", allowed: ["asc", "desc"]),
            .limit, .page
        ],
        title: "GitHub issues", action: "List", kind: .search, target: ["repo"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        let repository = try runtime.repo(args)
        var query = args.pageQuery
        query.append(("state", try args.choice("state", ["open", "closed", "all"]) ?? "open"))
        if let labels = args.strings("labels"), !labels.isEmpty { query.append(("labels", labels.joined(separator: ","))) }
        for key in ["assignee", "creator", "since"] {
            if let value = args.string(key) { query.append((key, value)) }
        }
        if let sort = try args.choice("sort", ["created", "updated", "comments"]) { query.append(("sort", sort)) }
        query.append(("direction", try args.choice("direction", ["asc", "desc"]) ?? "desc"))
        let response = try await runtime.client.send(GitHubRequest("GET", "\(repository.apiPath)/issues", query: query))
        let all = response.json?.arrayValue ?? []
        let issues = all.filter { $0.at("pull_request") == nil }
        let skipped = all.count - issues.count
        let note = skipped > 0 ? "\n(\(skipped) pull requests on this page left out; use github.prList for them.)" : ""
        guard !issues.isEmpty else {
            return "Issues in \(repository.slug): none match on page \(args.page)." + note
                + GitHubRenderer.moreNote(response.hasNextPage, page: args.page)
        }
        return "Issues in \(repository.slug) (\(issues.count), page \(args.page)):\n"
            + issues.map(GitHubRenderer.issueLine).joined(separator: "\n") + note
            + GitHubRenderer.moreNote(response.hasNextPage, page: args.page)
    }
}

struct GitHubIssueGetTool: GitHubTool {
    static let spec = FeatureToolSpec(
        "github.issueGet",
        "Shows one issue (or the conversation of a pull request): state, labels, assignees, description, and its latest comments.",
        params: [
            issueNumber,
            FeatureToolParameter("comments", .integer, "How many of the latest comments to include, 0-50 (default 10)."),
            FeatureToolParameter("maxBodyBytes", .integer, "Byte limit for the description, 0-20000 (default 4000).")
        ],
        required: ["number"],
        title: "GitHub issue", action: "Read", target: ["number"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        let repository = try runtime.repo(args)
        let number = try args.requirePositiveInt("number")
        let path = "\(repository.apiPath)/issues/\(number)"
        let issue = try await runtime.client.json(GitHubRequest("GET", path))
        var sections = [GitHubRenderer.issueDetail(issue)]
        let bodyBytes = FeatureText.clamp(args.int("maxBodyBytes"), default: 4_000, in: 0...20_000)
        if bodyBytes > 0 {
            sections.append("Description:\n\(GitHubRenderer.body(issue.str("body"), maxBytes: bodyBytes))")
        }
        let wanted = FeatureText.clamp(args.int("comments"), default: 10, in: 0...50)
        let total = issue.int("comments") ?? 0
        if wanted > 0, total > 0 {
            // Comments are returned oldest first: read the last page that holds the latest ones.
            let perPage = 50
            let lastPage = max((total + perPage - 1) / perPage, 1)
            var comments: [JSONValue] = []
            for page in [lastPage - 1, lastPage] where page >= 1 {
                if page == lastPage - 1, total - (lastPage - 1) * perPage >= wanted { continue }
                let response = try await runtime.client.send(GitHubRequest(
                    "GET", "\(path)/comments", query: [("per_page", String(perPage)), ("page", String(page))]
                ))
                comments.append(contentsOf: response.json?.arrayValue ?? [])
            }
            let shown = comments.suffix(wanted)
            sections.append("Comments (latest \(shown.count) of \(total)):\n"
                + shown.map { GitHubRenderer.commentBlock($0) }.joined(separator: "\n"))
        }
        return sections.joined(separator: "\n")
    }
}

struct GitHubIssueCreateTool: GitHubTool {
    static let spec = FeatureToolSpec(
        "github.issueCreate",
        "Opens an issue.",
        params: [
            FeatureToolParameter("title", .string, "Issue title."),
            FeatureToolParameter("body", .string, "Description in Markdown."),
            FeatureToolParameter("labels", .stringArray, "Label names."),
            FeatureToolParameter("assignees", .stringArray, "Logins to assign."),
            FeatureToolParameter("milestone", .integer, "Milestone number.")
        ],
        required: ["title"],
        mutating: true,
        title: "GitHub issue", action: "Create", target: ["title"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        let repository = try runtime.repo(args)
        let issue = try await runtime.client.json(GitHubRequest(
            "POST", "\(repository.apiPath)/issues",
            body: JSONValue.compactObject([
                ("title", .string(try args.requireString("title"))), ("body", args.text("body").json),
                ("labels", args.strings("labels").json), ("assignees", args.strings("assignees").json),
                ("milestone", args.int("milestone").json)
            ])
        ))
        return "Created issue #\(issue.str("number") ?? "?") in \(repository.slug): \(issue.str("html_url") ?? "")"
    }
}

struct GitHubIssueUpdateTool: GitHubTool {
    static let spec = FeatureToolSpec(
        "github.issueUpdate",
        "Edits an issue: title, body, state (open or closed, with an optional reason), labels, assignees, or milestone. labels and assignees replace the current sets.",
        params: [
            issueNumber,
            FeatureToolParameter("title", .string, "New title."),
            FeatureToolParameter("body", .string, "New description."),
            FeatureToolParameter("state", .string, "open or closed.", allowed: ["open", "closed"]),
            FeatureToolParameter("stateReason", .string, "completed, not_planned, or reopened.", allowed: ["completed", "not_planned", "reopened"]),
            FeatureToolParameter("labels", .stringArray, "Replaces all labels; an empty array removes them."),
            FeatureToolParameter("assignees", .stringArray, "Replaces all assignees; an empty array removes them."),
            FeatureToolParameter("milestone", .integer, "Milestone number; 0 clears it.")
        ],
        required: ["number"],
        mutating: true,
        title: "GitHub issue", action: "Update", target: ["number"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        let repository = try runtime.repo(args)
        let number = try args.requirePositiveInt("number")
        let milestone: JSONValue? = args.int("milestone").map { $0 == 0 ? .null : .number(Double($0)) }
        let changes = JSONValue.compactObject([
            ("title", args.string("title").json), ("body", args.text("body").json),
            ("state", try args.choice("state", ["open", "closed"]).json),
            ("state_reason", try args.choice("stateReason", ["completed", "not_planned", "reopened"]).json),
            ("labels", args.strings("labels").json), ("assignees", args.strings("assignees").json),
            ("milestone", milestone)
        ])
        guard !(changes.objectValue ?? [:]).isEmpty else {
            throw GitHubToolsError.invalidArgument("pass at least one field to change.")
        }
        let issue = try await runtime.client.json(
            GitHubRequest("PATCH", "\(repository.apiPath)/issues/\(number)", body: changes)
        )
        return "Updated issue #\(number) in \(repository.slug).\n" + GitHubRenderer.issueLine(issue)
    }
}

struct GitHubIssueCommentTool: GitHubTool {
    static let spec = FeatureToolSpec(
        "github.issueComment",
        "Adds a comment to an issue.",
        params: [issueNumber, FeatureToolParameter("body", .string, "Comment text in Markdown.")],
        required: ["number", "body"],
        mutating: true,
        title: "GitHub issue", action: "Comment", target: ["number"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        try await postIssueComment(args, runtime, noun: "issue")
    }
}
