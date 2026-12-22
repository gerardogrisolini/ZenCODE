import FeatureKit
import Foundation
import ToolCore

enum GitLabMR {
    static let iid = FeatureToolParameter("iid", .integer, "Merge request IID: the number after \"!\" (number is accepted as an alias).")

    static func path(_ project: GitLabProjectRef, _ iid: Int) -> String {
        "\(project.apiPath)/merge_requests/\(iid)"
    }

    private static let draftPrefixes = ["draft:", "[draft]", "(draft)", "wip:", "[wip]"]

    /// Adds or removes the `Draft:` title prefix GitLab uses for drafts.
    static func title(_ title: String, draft: Bool) -> String {
        var stripped = title.trimmingCharacters(in: .whitespaces)
        var isDraft = false
        var changed = true
        while changed {
            changed = false
            for prefix in draftPrefixes where stripped.lowercased().hasPrefix(prefix) {
                stripped = String(stripped.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                isDraft = true
                changed = true
            }
        }
        if draft { return isDraft ? title : "Draft: \(stripped)" }
        return stripped
    }

    /// Turns usernames (with or without `@`) or numeric ids into user ids.
    static func userIDs(_ values: [String], client: GitLabClient) async throws -> [Int] {
        var ids: [Int] = []
        for value in values {
            let name = value.hasPrefix("@") ? String(value.dropFirst()) : value
            if let id = Int(name), id > 0 {
                ids.append(id)
                continue
            }
            let found = try await client.json(GitLabRequest("GET", "/users", query: [("username", name)]))
            guard let id = found.arrayValue?.first?.int("id") else {
                throw GitLabToolsError.invalidArgument("no GitLab user named \"\(name)\" on \(client.instance.baseURL).")
            }
            ids.append(id)
        }
        return ids
    }

    static func idsJSON(_ ids: [Int]?) -> JSONValue? {
        ids.map { .array($0.map { JSONValue.number(Double($0)) }) }
    }

    static func labelsJSON(_ labels: [String]?) -> JSONValue? {
        labels.map { .string($0.joined(separator: ",")) }
    }
}

struct GitLabMRListTool: GitLabTool {
    static let spec = FeatureToolSpec(
        "gitlab.mrList",
        "Lists the merge requests of a GitLab project, newest first, with filters.",
        params: [
            FeatureToolParameter("state", .string, "opened (default), closed, merged, or all.", allowed: ["opened", "closed", "merged", "all"]),
            FeatureToolParameter("sourceBranch", .string, "Filter by source branch."),
            FeatureToolParameter("targetBranch", .string, "Filter by target branch."),
            FeatureToolParameter("author", .string, "Filter by author username."),
            FeatureToolParameter("assignee", .string, "Filter by assignee username."),
            FeatureToolParameter("reviewer", .string, "Filter by reviewer username."),
            FeatureToolParameter("labels", .stringArray, "Only merge requests with all these labels."),
            FeatureToolParameter("search", .string, "Search in title and description."),
            FeatureToolParameter("draft", .boolean, "true: only drafts; false: only non-drafts."),
            FeatureToolParameter("orderBy", .string, "created_at or updated_at (default).", allowed: ["created_at", "updated_at"]),
            FeatureToolParameter("sort", .string, "desc (default) or asc.", allowed: ["asc", "desc"]),
            .limit, .page
        ],
        title: "GitLab merge requests", action: "List", kind: .search, target: ["project"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GLRuntime) async throws -> String {
        let project = try runtime.gitlabProject(args)
        let client = try runtime.client()
        let state = try args.choice("state", ["opened", "closed", "merged", "all"]) ?? "opened"
        var query: [(name: String, value: String)] = [
            ("state", state),
            ("order_by", try args.choice("orderBy", ["created_at", "updated_at"]) ?? "updated_at"),
            ("sort", try args.choice("sort", ["asc", "desc"]) ?? "desc")
        ]
        if let value = args.string("sourceBranch") { query.append(("source_branch", value)) }
        if let value = args.string("targetBranch") { query.append(("target_branch", value)) }
        if let value = args.string("author") { query.append(("author_username", value)) }
        if let value = args.string("assignee") { query.append(("assignee_username", value)) }
        if let value = args.string("reviewer") { query.append(("reviewer_username", value)) }
        if let labels = args.strings("labels"), !labels.isEmpty { query.append(("labels", labels.joined(separator: ","))) }
        if let value = args.string("search") { query.append(("search", value)) }
        if let draft = args.bool("draft") { query.append(("wip", draft ? "yes" : "no")) }
        query += args.pageQuery
        let response = try await client.send(GitLabRequest("GET", "\(project.apiPath)/merge_requests", query: query))
        let items = response.json?.arrayValue ?? []
        guard !items.isEmpty else { return "No \(state == "all" ? "" : state + " ")merge requests in \(project.display) match." }
        return "Merge requests in \(project.display) (\(state), page \(args.page)):\n"
            + items.map(GitLabRenderer.mergeRequestLine).joined(separator: "\n")
            + GitLabRenderer.moreNote(response.hasNextPage, page: args.page)
    }
}

struct GitLabMRGetTool: GitLabTool {
    static let spec = FeatureToolSpec(
        "gitlab.mrGet",
        "Shows one merge request: state, detailed merge status, conflicts, approvals, the head pipeline, reviewers, labels, and the description.",
        params: [
            GitLabMR.iid,
            FeatureToolParameter("description", .boolean, "Include the description (default true)."),
            FeatureToolParameter("maxBytes", .integer, "Byte limit for the description, 500-40000 (default 4000).")
        ],
        required: ["iid"],
        title: "GitLab merge request", action: "Read", target: ["iid"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GLRuntime) async throws -> String {
        let project = try runtime.gitlabProject(args)
        let client = try runtime.client()
        let iid = try args.requireIID()
        let mr = try await client.json(GitLabRequest("GET", GitLabMR.path(project, iid)))
        var sections = [GitLabRenderer.mergeRequestDetail(mr)]
        if let approvals = try? await client.json(GitLabRequest("GET", "\(GitLabMR.path(project, iid))/approvals")),
           approvals.objectValue != nil {
            sections.append(GitLabRenderer.approvalsSummary(approvals))
        } else {
            sections.append("Approvals: not available")
        }
        sections.append(GitLabRenderer.headPipelineSummary(mr.at("head_pipeline") ?? mr.at("pipeline")))
        if args.bool("description") ?? true {
            let maxBytes = FeatureText.clamp(args.int("maxBytes"), default: 4_000, in: 500...40_000)
            sections.append("Description:\n\(GitLabRenderer.body(mr.str("description"), maxBytes: maxBytes))")
        }
        return sections.joined(separator: "\n")
    }
}

struct GitLabMRChangesTool: GitLabTool {
    static let spec = FeatureToolSpec(
        "gitlab.mrChanges",
        "Lists the files changed by a merge request and their diffs, cut to maxBytes.",
        params: [
            GitLabMR.iid,
            FeatureToolParameter("diffs", .boolean, "Include the diff of each file (default true); false lists the files only."),
            FeatureToolParameter("maxBytes", .integer, "Byte limit for the diffs, 1000-200000 (default 20000)."),
            .limit, .page
        ],
        required: ["iid"],
        outputCeiling: 240_000,
        title: "GitLab merge request changes", action: "Read", target: ["iid"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GLRuntime) async throws -> String {
        let project = try runtime.gitlabProject(args)
        let client = try runtime.client()
        let iid = try args.requireIID()
        var files: [JSONValue]
        var more = false
        do {
            let response = try await client.send(
                GitLabRequest("GET", "\(GitLabMR.path(project, iid))/diffs", query: args.pageQuery)
            )
            files = response.json?.arrayValue ?? []
            more = response.hasNextPage
        } catch GitLabToolsError.api(status: 404, message: _) {
            // GitLab older than 15.7 has no /diffs; /changes returns everything at once.
            let changes = try await client.json(GitLabRequest("GET", "\(GitLabMR.path(project, iid))/changes"))
            files = changes.list("changes")
        }
        guard !files.isEmpty else { return "MR !\(iid) in \(project.display) has no changed files on page \(args.page)." }
        var output = "MR !\(iid) in \(project.display): \(files.count) changed files (page \(args.page)):\n"
            + files.map(GitLabRenderer.diffFileLine).joined(separator: "\n")
            + GitLabRenderer.moreNote(more, page: args.page)
        if args.bool("diffs") ?? true {
            let maxBytes = FeatureText.clamp(args.int("maxBytes"), default: 20_000, in: 1_000...200_000)
            let diffs = files.compactMap { file -> String? in
                guard let diff = file.str("diff")?.nilIfBlank else { return nil }
                return "=== \(file.str("new_path") ?? file.str("old_path") ?? "?")\n\(diff)"
            }.joined(separator: "\n")
            output += "\n\nDiffs:\n" + (diffs.isEmpty ? "(no textual diffs)" : FeatureText.clip(diffs, maxBytes: maxBytes))
        }
        return output
    }
}

struct GitLabMRCreateTool: GitLabTool {
    static let spec = FeatureToolSpec(
        "gitlab.mrCreate",
        "Opens a merge request.",
        params: [
            FeatureToolParameter("source", .string, "Source branch."),
            FeatureToolParameter("target", .string, "Target branch. Defaults to the default branch of the project."),
            FeatureToolParameter("title", .string, "Title."),
            FeatureToolParameter("description", .string, "Description (Markdown)."),
            FeatureToolParameter("draft", .boolean, "Open as a draft (default false)."),
            FeatureToolParameter("labels", .stringArray, "Labels."),
            FeatureToolParameter("assignees", .stringArray, "Assignee usernames or numeric user ids."),
            FeatureToolParameter("reviewers", .stringArray, "Reviewer usernames or numeric user ids."),
            FeatureToolParameter("removeSourceBranch", .boolean, "Delete the source branch when merged."),
            FeatureToolParameter("squash", .boolean, "Squash commits when merged.")
        ],
        required: ["source", "title"],
        mutating: true,
        title: "GitLab merge request", action: "Create", target: ["title"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GLRuntime) async throws -> String {
        let project = try runtime.gitlabProject(args)
        let client = try runtime.client()
        let source = try args.requireString("source")
        let title = GitLabMR.title(try args.requireString("title"), draft: args.bool("draft") ?? false)
        let target: String
        if let explicit = args.string("target") {
            target = explicit
        } else {
            let info = try await client.json(GitLabRequest("GET", project.apiPath))
            guard let branch = info.str("default_branch") else {
                throw GitLabToolsError.invalidArgument("the project has no default branch; pass target.")
            }
            target = branch
        }
        let assignees = try await args.strings("assignees").asyncMap { try await GitLabMR.userIDs($0, client: client) }
        let reviewers = try await args.strings("reviewers").asyncMap { try await GitLabMR.userIDs($0, client: client) }
        let mr = try await client.json(GitLabRequest("POST", "\(project.apiPath)/merge_requests", body: JSONValue.compactObject([
            ("source_branch", .string(source)),
            ("target_branch", .string(target)),
            ("title", .string(title)),
            ("description", args.text("description").json),
            ("labels", GitLabMR.labelsJSON(args.strings("labels"))),
            ("assignee_ids", GitLabMR.idsJSON(assignees)),
            ("reviewer_ids", GitLabMR.idsJSON(reviewers)),
            ("remove_source_branch", args.bool("removeSourceBranch").json),
            ("squash", args.bool("squash").json)
        ])))
        return "Created in \(project.display):\n" + GitLabRenderer.mergeRequestDetail(mr)
    }
}

struct GitLabMRUpdateTool: GitLabTool {
    static let spec = FeatureToolSpec(
        "gitlab.mrUpdate",
        "Edits a merge request: title, description, target branch, labels, assignees, reviewers, draft flag, or state (close or reopen).",
        params: [
            GitLabMR.iid,
            FeatureToolParameter("title", .string, "New title."),
            FeatureToolParameter("description", .string, "New description; an empty string clears it."),
            FeatureToolParameter("target", .string, "New target branch."),
            FeatureToolParameter("state", .string, "close or reopen.", allowed: ["close", "reopen"]),
            FeatureToolParameter("draft", .boolean, "true marks the merge request as draft, false as ready."),
            FeatureToolParameter("labels", .stringArray, "Replace all labels (an empty array removes them)."),
            FeatureToolParameter("addLabels", .stringArray, "Labels to add."),
            FeatureToolParameter("removeLabels", .stringArray, "Labels to remove."),
            FeatureToolParameter("assignees", .stringArray, "Replace assignees: usernames or user ids (an empty array unassigns)."),
            FeatureToolParameter("reviewers", .stringArray, "Replace reviewers: usernames or user ids (an empty array removes them)."),
            FeatureToolParameter("removeSourceBranch", .boolean, "Delete the source branch when merged."),
            FeatureToolParameter("squash", .boolean, "Squash commits when merged.")
        ],
        required: ["iid"],
        mutating: true,
        title: "GitLab merge request", action: "Update", target: ["iid"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GLRuntime) async throws -> String {
        let project = try runtime.gitlabProject(args)
        let client = try runtime.client()
        let iid = try args.requireIID()
        var title = args.string("title")
        if let draft = args.bool("draft") {
            let current: String
            if let title {
                current = title
            } else {
                current = try await client.json(GitLabRequest("GET", GitLabMR.path(project, iid))).str("title") ?? ""
            }
            title = GitLabMR.title(current, draft: draft)
        }
        let assignees = try await args.strings("assignees").asyncMap { try await GitLabMR.userIDs($0, client: client) }
        let reviewers = try await args.strings("reviewers").asyncMap { try await GitLabMR.userIDs($0, client: client) }
        let body = JSONValue.compactObject([
            ("title", title.json),
            ("description", args.text("description").json),
            ("target_branch", args.string("target").json),
            ("state_event", try args.choice("state", ["close", "reopen"]).json),
            ("labels", GitLabMR.labelsJSON(args.strings("labels"))),
            ("add_labels", GitLabMR.labelsJSON(args.strings("addLabels"))),
            ("remove_labels", GitLabMR.labelsJSON(args.strings("removeLabels"))),
            ("assignee_ids", GitLabMR.idsJSON(assignees)),
            ("reviewer_ids", GitLabMR.idsJSON(reviewers)),
            ("remove_source_branch", args.bool("removeSourceBranch").json),
            ("squash", args.bool("squash").json)
        ])
        guard body.objectValue?.isEmpty == false else {
            throw GitLabToolsError.invalidArgument("pass at least one field to change.")
        }
        let mr = try await client.json(GitLabRequest("PUT", GitLabMR.path(project, iid), body: body))
        return "Updated in \(project.display):\n" + GitLabRenderer.mergeRequestDetail(mr)
    }
}

struct GitLabMRMergeTool: GitLabTool {
    static let spec = FeatureToolSpec(
        "gitlab.mrMerge",
        "Merges a merge request, or sets it to merge automatically when its pipeline succeeds.",
        params: [
            GitLabMR.iid,
            FeatureToolParameter("squash", .boolean, "Squash the commits into one."),
            FeatureToolParameter("mergeCommitMessage", .string, "Custom merge commit message."),
            FeatureToolParameter("squashCommitMessage", .string, "Custom squash commit message."),
            FeatureToolParameter("sha", .string, "Expected head SHA: the merge is refused if the source branch moved."),
            FeatureToolParameter("autoMerge", .boolean, "Merge automatically when the pipeline succeeds instead of now (default false)."),
            FeatureToolParameter("removeSourceBranch", .boolean, "Delete the source branch after the merge.")
        ],
        required: ["iid"],
        mutating: true,
        title: "GitLab merge request", action: "Merge", target: ["iid"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GLRuntime) async throws -> String {
        let project = try runtime.gitlabProject(args)
        let client = try runtime.client()
        let iid = try args.requireIID()
        let autoMerge = args.bool("autoMerge") ?? false
        let mr = try await client.json(GitLabRequest("PUT", "\(GitLabMR.path(project, iid))/merge", body: JSONValue.compactObject([
            ("squash", args.bool("squash").json),
            ("merge_commit_message", args.string("mergeCommitMessage").json),
            ("squash_commit_message", args.string("squashCommitMessage").json),
            ("sha", args.string("sha").json),
            ("merge_when_pipeline_succeeds", autoMerge ? .bool(true) : nil),
            ("should_remove_source_branch", args.bool("removeSourceBranch").json)
        ])))
        let state = mr.str("state") ?? "unknown"
        let headline: String
        if state == "merged" {
            headline = "MR !\(iid) in \(project.display) was merged" + (mr.str("merge_commit_sha").map { " (merge commit \($0))" } ?? "") + "."
        } else if mr.flag("merge_when_pipeline_succeeds") == true {
            headline = "MR !\(iid) in \(project.display) is set to merge automatically when its pipeline succeeds."
        } else {
            headline = "Merge requested for MR !\(iid) in \(project.display); current state: \(state)."
        }
        return headline + "\n" + GitLabRenderer.mergeRequestDetail(mr)
    }
}

struct GitLabMRCommentTool: GitLabTool {
    static let spec = FeatureToolSpec(
        "gitlab.mrComment",
        "Comments on a merge request: a general note, a reply to an existing discussion (discussionId), or an inline discussion on a diff line (path with line and/or oldLine).",
        params: [
            GitLabMR.iid,
            FeatureToolParameter("body", .string, "Comment text (Markdown)."),
            FeatureToolParameter("discussionId", .string, "Reply to this discussion (id from gitlab.mrDiscussions)."),
            FeatureToolParameter("path", .string, "File path in the new version, for an inline discussion."),
            FeatureToolParameter("line", .integer, "Line number in the new version of the file (added or unchanged line)."),
            FeatureToolParameter("oldLine", .integer, "Line number in the old version of the file (removed or unchanged line). For an unchanged line pass both line and oldLine."),
            FeatureToolParameter("oldPath", .string, "File path in the old version when the file was renamed (defaults to path).")
        ],
        required: ["iid", "body"],
        mutating: true,
        title: "GitLab merge request", action: "Comment", target: ["iid"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GLRuntime) async throws -> String {
        let project = try runtime.gitlabProject(args)
        let client = try runtime.client()
        let iid = try args.requireIID()
        let body = try args.requireString("body")
        let base = GitLabMR.path(project, iid)
        if let discussion = args.string("discussionId") {
            guard args.string("path") == nil else {
                throw GitLabToolsError.invalidArgument("pass either discussionId or path, not both.")
            }
            let note = try await client.json(GitLabRequest(
                "POST", "\(base)/discussions/\(FeatureText.pathSegment(discussion))/notes", body: JSONValue.compactObject([("body", .string(body))])
            ))
            return "Reply added to discussion \(discussion) on MR !\(iid) in \(project.display) (note id \(note.str("id") ?? "?"))."
        }
        guard let path = args.string("path") else {
            let note = try await client.json(GitLabRequest("POST", "\(base)/notes", body: JSONValue.compactObject([("body", .string(body))])))
            return "Comment added to MR !\(iid) in \(project.display) (note id \(note.str("id") ?? "?"))."
        }
        let line = args.int("line")
        let oldLine = args.int("oldLine")
        guard line != nil || oldLine != nil else {
            throw GitLabToolsError.invalidArgument("an inline discussion needs line and/or oldLine.")
        }
        let mr = try await client.json(GitLabRequest("GET", base))
        guard let baseSHA = mr.str("diff_refs", "base_sha"), let headSHA = mr.str("diff_refs", "head_sha"),
              let startSHA = mr.str("diff_refs", "start_sha") else {
            throw GitLabToolsError.invalidArgument("the merge request has no diff yet, so an inline discussion cannot be placed.")
        }
        let position = JSONValue.compactObject([
            ("position_type", .string("text")),
            ("base_sha", .string(baseSHA)),
            ("head_sha", .string(headSHA)),
            ("start_sha", .string(startSHA)),
            ("new_path", .string(path)),
            ("old_path", .string(args.string("oldPath") ?? path)),
            ("new_line", line.json),
            ("old_line", oldLine.json)
        ])
        let discussion = try await client.json(GitLabRequest(
            "POST", "\(base)/discussions", body: JSONValue.compactObject([("body", .string(body)), ("position", position)])
        ))
        let place = [line.map { "line \($0)" }, oldLine.map { "old line \($0)" }].compactMap { $0 }.joined(separator: ", ")
        return "Inline discussion \(discussion.str("id") ?? "?") opened on \(path) (\(place)) of MR !\(iid) in \(project.display)."
    }
}

struct GitLabMRApproveTool: GitLabTool {
    static let spec = FeatureToolSpec(
        "gitlab.mrApprove",
        "Approves a merge request, or withdraws the approval of the current user with action=unapprove.",
        params: [
            GitLabMR.iid,
            FeatureToolParameter("action", .string, "approve (default) or unapprove.", allowed: ["approve", "unapprove"]),
            FeatureToolParameter("sha", .string, "For approve: expected head SHA; the approval is refused if the source branch moved.")
        ],
        required: ["iid"],
        mutating: true,
        title: "GitLab merge request", action: "Approve", target: ["iid"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GLRuntime) async throws -> String {
        let project = try runtime.gitlabProject(args)
        let client = try runtime.client()
        let iid = try args.requireIID()
        let action = try args.choice("action", ["approve", "unapprove"]) ?? "approve"
        let body = action == "approve" ? JSONValue.compactObject([("sha", args.string("sha").json)]) : nil
        _ = try await client.send(GitLabRequest("POST", "\(GitLabMR.path(project, iid))/\(action)", body: body))
        var output = action == "approve"
            ? "MR !\(iid) in \(project.display) approved."
            : "Approval withdrawn from MR !\(iid) in \(project.display)."
        if let approvals = try? await client.json(GitLabRequest("GET", "\(GitLabMR.path(project, iid))/approvals")),
           approvals.objectValue != nil {
            output += "\n" + GitLabRenderer.approvalsSummary(approvals)
        }
        return output
    }
}

struct GitLabMRDiscussionsTool: GitLabTool {
    static let spec = FeatureToolSpec(
        "gitlab.mrDiscussions",
        "Reads the discussions of a merge request: threads with their notes, inline position, and resolved state.",
        params: [
            GitLabMR.iid,
            FeatureToolParameter("unresolvedOnly", .boolean, "Only threads that still need to be resolved (default false)."),
            FeatureToolParameter("includeSystem", .boolean, "Include system notes such as \"added 2 commits\" (default false)."),
            FeatureToolParameter("maxBytes", .integer, "Byte limit for each note, 200-8000 (default 1500)."),
            .limit, .page
        ],
        required: ["iid"],
        outputCeiling: 120_000,
        title: "GitLab merge request discussions", action: "Read", target: ["iid"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GLRuntime) async throws -> String {
        let project = try runtime.gitlabProject(args)
        let client = try runtime.client()
        let iid = try args.requireIID()
        let response = try await client.send(
            GitLabRequest("GET", "\(GitLabMR.path(project, iid))/discussions", query: args.pageQuery)
        )
        let unresolvedOnly = args.bool("unresolvedOnly") ?? false
        let includeSystem = args.bool("includeSystem") ?? false
        let noteBytes = FeatureText.clamp(args.int("maxBytes"), default: 1_500, in: 200...8_000)
        var blocks: [String] = []
        for discussion in response.json?.arrayValue ?? [] {
            let notes = discussion.list("notes").filter { includeSystem || $0.flag("system") != true }
            guard !notes.isEmpty else { continue }
            let resolvable = notes.contains { $0.flag("resolvable") == true }
            let unresolved = notes.contains { $0.flag("resolvable") == true && $0.flag("resolved") != true }
            if unresolvedOnly, !unresolved { continue }
            let state = resolvable ? (unresolved ? " [unresolved]" : " [resolved]") : ""
            blocks.append("Discussion \(discussion.str("id") ?? "?")\(state):\n"
                + notes.map { GitLabRenderer.noteBlock($0, maxBytes: noteBytes) }.joined(separator: "\n"))
        }
        let header = "Discussions of MR !\(iid) in \(project.display) (page \(args.page)"
            + (unresolvedOnly ? ", unresolved only" : "") + "):"
        let more = GitLabRenderer.moreNote(response.hasNextPage, page: args.page)
        guard !blocks.isEmpty else { return header + "\n(none)" + more }
        return header + "\n" + blocks.joined(separator: "\n\n") + more
    }
}

extension Optional {
    func asyncMap<T>(_ transform: (Wrapped) async throws -> T) async rethrows -> T? {
        guard let value = self else { return nil }
        return try await transform(value)
    }
}
