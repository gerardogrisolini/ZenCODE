import Foundation
import ToolCore

enum GitLabIssue {
    static let iid = GLParam("iid", .integer, "Issue IID: the number after \"#\" (number is accepted as an alias).")

    static func path(_ project: GitLabProjectRef, _ iid: Int) -> String {
        "\(project.apiPath)/issues/\(iid)"
    }
}

struct GitLabIssueListTool: GitLabTool {
    static let spec = GLToolSpec(
        "gitlab.issueList",
        "Lists the issues of a GitLab project with filters.",
        params: [
            GLParam("state", .string, "opened (default), closed, or all.", allowed: ["opened", "closed", "all"]),
            GLParam("labels", .stringArray, "Only issues with all these labels."),
            GLParam("author", .string, "Filter by author username."),
            GLParam("assignee", .string, "Filter by assignee username."),
            GLParam("milestone", .string, "Filter by milestone title."),
            GLParam("search", .string, "Search in title and description."),
            GLParam("orderBy", .string, "created_at or updated_at (default).", allowed: ["created_at", "updated_at"]),
            GLParam("sort", .string, "desc (default) or asc.", allowed: ["asc", "desc"]),
            .limit, .page
        ],
        title: "GitLab issues", action: "List", kind: .search, target: ["project"]
    )

    func perform(_ args: GLArgs, _ runtime: GLRuntime) async throws -> String {
        let project = try runtime.gitlabProject(args)
        let client = try runtime.client()
        let state = try args.choice("state", ["opened", "closed", "all"]) ?? "opened"
        var query: [(name: String, value: String)] = [
            ("state", state),
            ("order_by", try args.choice("orderBy", ["created_at", "updated_at"]) ?? "updated_at"),
            ("sort", try args.choice("sort", ["asc", "desc"]) ?? "desc")
        ]
        if let labels = args.strings("labels"), !labels.isEmpty { query.append(("labels", labels.joined(separator: ","))) }
        if let value = args.string("author") { query.append(("author_username", value)) }
        if let value = args.string("assignee") { query.append(("assignee_username", value)) }
        if let value = args.string("milestone") { query.append(("milestone", value)) }
        if let value = args.string("search") { query.append(("search", value)) }
        query += args.pageQuery
        let response = try await client.send(GitLabRequest("GET", "\(project.apiPath)/issues", query: query))
        let items = response.json?.arrayValue ?? []
        guard !items.isEmpty else { return "No \(state == "all" ? "" : state + " ")issues in \(project.display) match." }
        return "Issues in \(project.display) (\(state), page \(args.page)):\n"
            + items.map(GitLabRenderer.issueLine).joined(separator: "\n")
            + GitLabRenderer.moreNote(response.hasNextPage, page: args.page)
    }
}

struct GitLabIssueGetTool: GitLabTool {
    static let spec = GLToolSpec(
        "gitlab.issueGet",
        "Shows one issue with its description and its latest comments.",
        params: [
            GitLabIssue.iid,
            GLParam("comments", .integer, "How many of the latest comments to include, 0-50 (default 10)."),
            GLParam("maxBytes", .integer, "Byte limit for the description, 500-40000 (default 4000).")
        ],
        required: ["iid"],
        outputCeiling: 120_000,
        title: "GitLab issue", action: "Read", target: ["iid"]
    )

    func perform(_ args: GLArgs, _ runtime: GLRuntime) async throws -> String {
        let project = try runtime.gitlabProject(args)
        let client = try runtime.client()
        let iid = try args.requireIID()
        let issue = try await client.json(GitLabRequest("GET", GitLabIssue.path(project, iid)))
        let maxBytes = GitLabText.clamp(args.int("maxBytes"), default: 4_000, in: 500...40_000)
        var sections = [GitLabRenderer.issueDetail(issue),
                        "Description:\n\(GitLabRenderer.body(issue.str("description"), maxBytes: maxBytes))"]
        let count = GitLabText.clamp(args.int("comments"), default: 10, in: 0...50)
        if count > 0 {
            // Newest first from the API, shown oldest first. Some instances
            // (gitlab.com included) refuse notes to unauthenticated callers:
            // the issue itself is still returned.
            do {
                let notes = try await client.json(GitLabRequest(
                    "GET", "\(GitLabIssue.path(project, iid))/notes",
                    query: [("order_by", "created_at"), ("sort", "desc"), ("per_page", String(min(count * 2, 100)))]
                )).arrayValue ?? []
                let comments = Array(notes.filter { $0.flag("system") != true }.prefix(count).reversed())
                sections.append(comments.isEmpty
                    ? "Comments: none"
                    : "Latest \(comments.count) comments:\n" + comments.map { GitLabRenderer.noteBlock($0) }.joined(separator: "\n"))
            } catch let GitLabToolsError.api(status, message) {
                sections.append("Comments: not available (HTTP \(status) \(GitLabText.oneLine(message, max: 160)))")
            }
        }
        return sections.joined(separator: "\n")
    }
}

struct GitLabIssueCreateTool: GitLabTool {
    static let spec = GLToolSpec(
        "gitlab.issueCreate",
        "Opens an issue.",
        params: [
            GLParam("title", .string, "Title."),
            GLParam("description", .string, "Description (Markdown)."),
            GLParam("labels", .stringArray, "Labels."),
            GLParam("assignees", .stringArray, "Assignee usernames or numeric user ids."),
            GLParam("milestoneId", .integer, "Milestone id."),
            GLParam("dueDate", .string, "Due date as YYYY-MM-DD."),
            GLParam("confidential", .boolean, "Create as confidential (default false).")
        ],
        required: ["title"],
        mutating: true,
        title: "GitLab issue", action: "Create", target: ["title"]
    )

    func perform(_ args: GLArgs, _ runtime: GLRuntime) async throws -> String {
        let project = try runtime.gitlabProject(args)
        let client = try runtime.client()
        let assignees = try await args.strings("assignees").asyncMap { try await GitLabMR.userIDs($0, client: client) }
        let issue = try await client.json(GitLabRequest("POST", "\(project.apiPath)/issues", body: glObject([
            ("title", .string(try args.requireString("title"))),
            ("description", args.text("description").json),
            ("labels", GitLabMR.labelsJSON(args.strings("labels"))),
            ("assignee_ids", GitLabMR.idsJSON(assignees)),
            ("milestone_id", args.int("milestoneId").json),
            ("due_date", args.string("dueDate").json),
            ("confidential", args.bool("confidential").json)
        ])))
        return "Created in \(project.display):\n" + GitLabRenderer.issueDetail(issue)
    }
}

struct GitLabIssueUpdateTool: GitLabTool {
    static let spec = GLToolSpec(
        "gitlab.issueUpdate",
        "Edits an issue: title, description, labels, assignees, milestone, due date, confidentiality, or state (close or reopen).",
        params: [
            GitLabIssue.iid,
            GLParam("title", .string, "New title."),
            GLParam("description", .string, "New description; an empty string clears it."),
            GLParam("state", .string, "close or reopen.", allowed: ["close", "reopen"]),
            GLParam("labels", .stringArray, "Replace all labels (an empty array removes them)."),
            GLParam("addLabels", .stringArray, "Labels to add."),
            GLParam("removeLabels", .stringArray, "Labels to remove."),
            GLParam("assignees", .stringArray, "Replace assignees: usernames or user ids (an empty array unassigns)."),
            GLParam("milestoneId", .integer, "Milestone id; 0 removes the milestone."),
            GLParam("dueDate", .string, "Due date as YYYY-MM-DD; an empty string removes it."),
            GLParam("confidential", .boolean, "Confidential flag.")
        ],
        required: ["iid"],
        mutating: true,
        title: "GitLab issue", action: "Update", target: ["iid"]
    )

    func perform(_ args: GLArgs, _ runtime: GLRuntime) async throws -> String {
        let project = try runtime.gitlabProject(args)
        let client = try runtime.client()
        let iid = try args.requireIID()
        let assignees = try await args.strings("assignees").asyncMap { try await GitLabMR.userIDs($0, client: client) }
        let body = glObject([
            ("title", args.string("title").json),
            ("description", args.text("description").json),
            ("state_event", try args.choice("state", ["close", "reopen"]).json),
            ("labels", GitLabMR.labelsJSON(args.strings("labels"))),
            ("add_labels", GitLabMR.labelsJSON(args.strings("addLabels"))),
            ("remove_labels", GitLabMR.labelsJSON(args.strings("removeLabels"))),
            ("assignee_ids", GitLabMR.idsJSON(assignees)),
            ("milestone_id", args.int("milestoneId").json),
            ("due_date", args.text("dueDate").json),
            ("confidential", args.bool("confidential").json)
        ])
        guard body.objectValue?.isEmpty == false else {
            throw GitLabToolsError.invalidArgument("pass at least one field to change.")
        }
        let issue = try await client.json(GitLabRequest("PUT", GitLabIssue.path(project, iid), body: body))
        return "Updated in \(project.display):\n" + GitLabRenderer.issueDetail(issue)
    }
}

struct GitLabIssueCommentTool: GitLabTool {
    static let spec = GLToolSpec(
        "gitlab.issueComment",
        "Adds a comment to an issue.",
        params: [
            GitLabIssue.iid,
            GLParam("body", .string, "Comment text (Markdown).")
        ],
        required: ["iid", "body"],
        mutating: true,
        title: "GitLab issue", action: "Comment", target: ["iid"]
    )

    func perform(_ args: GLArgs, _ runtime: GLRuntime) async throws -> String {
        let project = try runtime.gitlabProject(args)
        let client = try runtime.client()
        let iid = try args.requireIID()
        let note = try await client.json(GitLabRequest(
            "POST", "\(GitLabIssue.path(project, iid))/notes", body: glObject([("body", .string(try args.requireString("body")))])
        ))
        return "Comment added to issue #\(iid) in \(project.display) (note id \(note.str("id") ?? "?"))."
    }
}
