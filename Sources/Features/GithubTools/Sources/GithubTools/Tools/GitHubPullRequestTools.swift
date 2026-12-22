import FeatureKit
import Foundation
import ToolCore

private let prNumber = FeatureToolParameter("number", .integer, "Pull request number.")

struct GitHubPRListTool: GitHubTool {
    static let spec = FeatureToolSpec(
        "github.prList",
        "Lists pull requests of a repository, one line each (number, state, title, author, branches, last update).",
        params: [
            FeatureToolParameter("state", .string, "open (default), closed, or all.", allowed: ["open", "closed", "all"]),
            FeatureToolParameter("base", .string, "Only PRs targeting this base branch."),
            FeatureToolParameter("head", .string, "Only PRs from this head, as \"owner:branch\"."),
            FeatureToolParameter("sort", .string, "created (default), updated, popularity, or long-running.", allowed: ["created", "updated", "popularity", "long-running"]),
            FeatureToolParameter("direction", .string, "asc or desc (default).", allowed: ["asc", "desc"]),
            .limit, .page
        ],
        title: "GitHub pull requests", action: "List", kind: .search, target: ["repo"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        let repository = try runtime.repo(args)
        var query = args.pageQuery
        query.append(("state", try args.choice("state", ["open", "closed", "all"]) ?? "open"))
        if let base = args.string("base") { query.append(("base", base)) }
        if let head = args.string("head") { query.append(("head", head)) }
        if let sort = try args.choice("sort", ["created", "updated", "popularity", "long-running"]) { query.append(("sort", sort)) }
        query.append(("direction", try args.choice("direction", ["asc", "desc"]) ?? "desc"))
        let response = try await runtime.client.send(GitHubRequest("GET", "\(repository.apiPath)/pulls", query: query))
        let items = response.json?.arrayValue ?? []
        guard !items.isEmpty else { return "Pull requests in \(repository.slug): none match." }
        return "Pull requests in \(repository.slug) (\(items.count), page \(args.page)):\n"
            + items.map(GitHubRenderer.pullRequestLine).joined(separator: "\n")
            + GitHubRenderer.moreNote(response.hasNextPage, page: args.page)
    }
}

struct GitHubPRGetTool: GitHubTool {
    static let spec = FeatureToolSpec(
        "github.prGet",
        "Shows one pull request: state, mergeability, size, reviewers, the latest review per reviewer, the status of its checks (failing or pending check runs with their job id for github.jobLogs), commit statuses, and the description.",
        params: [prNumber, FeatureToolParameter("maxBodyBytes", .integer, "Byte limit for the description, 0-20000 (default 4000).")],
        required: ["number"],
        title: "GitHub pull request", action: "Read", target: ["number"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        let repository = try runtime.repo(args)
        let number = try args.requirePositiveInt("number")
        let client = runtime.client
        let pr = try await client.json(GitHubRequest("GET", "\(repository.apiPath)/pulls/\(number)"))
        var sections = [GitHubRenderer.pullRequestDetail(pr)]

        do {
            let reviews = try await client.collect(
                GitHubRequest("GET", "\(repository.apiPath)/pulls/\(number)/reviews", query: [("per_page", "100")]),
                limit: 300
            )
            sections.append(GitHubRenderer.reviewSummary(reviews.items))
        } catch {
            sections.append("Reviews: unavailable (\(error.localizedDescription))")
        }

        if let sha = pr.str("head", "sha") {
            let commitPath = "\(repository.apiPath)/commits/\(FeatureText.pathSegment(sha))"
            do {
                let checks = try await client.json(
                    GitHubRequest("GET", "\(commitPath)/check-runs", query: [("per_page", "100")])
                )
                sections.append(GitHubRenderer.checksSummary(checks.list("check_runs"), sha: sha))
            } catch {
                sections.append("Checks: unavailable (\(error.localizedDescription))")
            }
            if let status = try? await client.json(GitHubRequest("GET", "\(commitPath)/status")),
               !status.list("statuses").isEmpty {
                let contexts = status.list("statuses").prefix(20).map {
                    "\($0.str("context") ?? "?")=\($0.str("state") ?? "?")"
                }.joined(separator: ", ")
                sections.append("Commit statuses: \(status.str("state") ?? "?") — \(contexts)")
            }
        }
        let bodyBytes = FeatureText.clamp(args.int("maxBodyBytes"), default: 4_000, in: 0...20_000)
        if bodyBytes > 0 {
            sections.append("Description:\n\(GitHubRenderer.body(pr.str("body"), maxBytes: bodyBytes))")
        }
        return sections.joined(separator: "\n")
    }
}

struct GitHubPRCreateTool: GitHubTool {
    static let spec = FeatureToolSpec(
        "github.prCreate",
        "Opens a pull request from head into base.",
        params: [
            FeatureToolParameter("title", .string, "Pull request title."),
            FeatureToolParameter("head", .string, "Branch with the changes; \"owner:branch\" for a fork."),
            FeatureToolParameter("base", .string, "Target branch. Defaults to the repository default branch."),
            FeatureToolParameter("body", .string, "Description in Markdown."),
            FeatureToolParameter("draft", .boolean, "Open as a draft.")
        ],
        required: ["title", "head"],
        mutating: true,
        title: "GitHub pull request", action: "Create", target: ["title"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        let repository = try runtime.repo(args)
        let title = try args.requireString("title")
        let head = try args.requireString("head")
        var base = args.string("base")
        if base == nil {
            base = try await runtime.client.json(GitHubRequest("GET", repository.apiPath)).str("default_branch")
        }
        guard let base else { throw FeatureArgumentError.missing("base") }
        let pr = try await runtime.client.json(GitHubRequest(
            "POST", "\(repository.apiPath)/pulls",
            body: JSONValue.compactObject([
                ("title", .string(title)), ("head", .string(head)), ("base", .string(base)),
                ("body", args.text("body").json), ("draft", args.bool("draft").json)
            ])
        ))
        return "Created pull request #\(pr.str("number") ?? "?") in \(repository.slug): \(pr.str("html_url") ?? "")\n"
            + GitHubRenderer.pullRequestLine(pr)
    }
}

struct GitHubPRUpdateTool: GitHubTool {
    static let spec = FeatureToolSpec(
        "github.prUpdate",
        "Edits a pull request: title, body, base branch, state (open or closed), or draft status (draft=true converts to draft, draft=false marks ready for review).",
        params: [
            prNumber,
            FeatureToolParameter("title", .string, "New title."),
            FeatureToolParameter("body", .string, "New description."),
            FeatureToolParameter("base", .string, "New base branch."),
            FeatureToolParameter("state", .string, "open or closed.", allowed: ["open", "closed"]),
            FeatureToolParameter("draft", .boolean, "true converts to draft, false marks ready for review.")
        ],
        required: ["number"],
        mutating: true,
        title: "GitHub pull request", action: "Update", target: ["number"]
    )

    static let draftMutation = "mutation($id: ID!) { convertPullRequestToDraft(input: {pullRequestId: $id}) { pullRequest { isDraft } } }"
    static let readyMutation = "mutation($id: ID!) { markPullRequestReadyForReview(input: {pullRequestId: $id}) { pullRequest { isDraft } } }"

    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        let repository = try runtime.repo(args)
        let number = try args.requirePositiveInt("number")
        let path = "\(repository.apiPath)/pulls/\(number)"
        let changes = JSONValue.compactObject([
            ("title", args.string("title").json), ("body", args.text("body").json),
            ("base", args.string("base").json), ("state", try args.choice("state", ["open", "closed"]).json)
        ])
        let draft = args.bool("draft")
        let hasFieldChanges = !(changes.objectValue ?? [:]).isEmpty
        guard hasFieldChanges || draft != nil else {
            throw GitHubToolsError.invalidArgument("pass at least one of title, body, base, state, draft.")
        }
        var pr = hasFieldChanges
            ? try await runtime.client.json(GitHubRequest("PATCH", path, body: changes))
            : try await runtime.client.json(GitHubRequest("GET", path))
        if let draft, draft != (pr.flag("draft") ?? false) {
            guard let nodeID = pr.str("node_id") else {
                throw GitHubToolsError.invalidConfiguration("GitHub did not return the pull request node id.")
            }
            let result = try await runtime.client.json(GitHubRequest(
                "POST", "/graphql",
                body: JSONValue.compactObject([
                    ("query", .string(draft ? Self.draftMutation : Self.readyMutation)),
                    ("variables", .object(["id": .string(nodeID)]))
                ])
            ))
            let errors = result.list("errors").compactMap { $0.str("message") }
            guard errors.isEmpty else {
                throw GitHubToolsError.api(status: 200, message: "GraphQL: " + errors.joined(separator: "; "))
            }
            pr = try await runtime.client.json(GitHubRequest("GET", path))
        }
        return "Updated pull request #\(number) in \(repository.slug).\n" + GitHubRenderer.pullRequestLine(pr)
    }
}

struct GitHubPRMergeTool: GitHubTool {
    static let spec = FeatureToolSpec(
        "github.prMerge",
        "Merges a pull request with the merge, squash, or rebase method.",
        params: [
            prNumber,
            FeatureToolParameter("method", .string, "merge (default), squash, or rebase.", allowed: ["merge", "squash", "rebase"]),
            FeatureToolParameter("commitTitle", .string, "Title of the merge or squash commit."),
            FeatureToolParameter("commitMessage", .string, "Message of the merge or squash commit."),
            FeatureToolParameter("sha", .string, "Expected head SHA; the merge fails when the head has moved.")
        ],
        required: ["number"],
        mutating: true,
        title: "GitHub pull request", action: "Merge", target: ["number"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        let repository = try runtime.repo(args)
        let number = try args.requirePositiveInt("number")
        let method = try args.choice("method", ["merge", "squash", "rebase"]) ?? "merge"
        let result = try await runtime.client.json(GitHubRequest(
            "PUT", "\(repository.apiPath)/pulls/\(number)/merge",
            body: JSONValue.compactObject([
                ("merge_method", .string(method)), ("commit_title", args.string("commitTitle").json),
                ("commit_message", args.text("commitMessage").json), ("sha", args.string("sha").json)
            ])
        ))
        guard result.flag("merged") == true else {
            return "Pull request #\(number) was not merged: \(result.str("message") ?? "no reason given")."
        }
        return "Merged pull request #\(number) in \(repository.slug) (\(method)): \(result.str("sha") ?? "?")"
    }
}

struct GitHubPRFilesTool: GitHubTool {
    static let spec = FeatureToolSpec(
        "github.prFiles",
        "Lists the files changed by a pull request and, within a byte limit, their diffs.",
        params: [
            prNumber,
            FeatureToolParameter("includePatch", .boolean, "Include the diff of each file (default true)."),
            FeatureToolParameter("maxBytes", .integer, "Byte limit for all diffs together, 1000-200000 (default 20000)."),
            FeatureToolParameter("limit", .integer, "Maximum files per page, 1-100 (default 100)."),
            .page
        ],
        required: ["number"],
        outputCeiling: 240_000,
        title: "GitHub pull request files", action: "Read", target: ["number"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        let repository = try runtime.repo(args)
        let number = try args.requirePositiveInt("number")
        let limit = FeatureText.clamp(args.int("limit"), default: 100, in: 1...100)
        let response = try await runtime.client.send(GitHubRequest(
            "GET", "\(repository.apiPath)/pulls/\(number)/files",
            query: [("per_page", String(limit)), ("page", String(args.page))]
        ))
        let files = response.json?.arrayValue ?? []
        guard !files.isEmpty else { return "Pull request #\(number) has no changed files on page \(args.page)." }
        var output = "Files changed by #\(number) in \(repository.slug) (\(files.count), page \(args.page)):\n"
            + files.map(GitHubRenderer.fileLine).joined(separator: "\n")
            + GitHubRenderer.moreNote(response.hasNextPage, page: args.page)
        guard args.bool("includePatch") ?? true else { return output }
        var remaining = FeatureText.clamp(args.int("maxBytes"), default: 20_000, in: 1_000...200_000)
        var omitted = 0
        for file in files {
            guard let patch = file.str("patch") else { continue }
            guard remaining > 200 else { omitted += 1; continue }
            let clipped = FeatureText.clip(patch, maxBytes: remaining)
            remaining -= min(patch.utf8.count, remaining)
            output += "\n\n--- \(file.str("filename") ?? "?")\n\(clipped)"
        }
        if omitted > 0 { output += "\n\n[\(omitted) more diffs omitted: byte limit reached; raise maxBytes or use page.]" }
        return output
    }
}

struct GitHubPRCommentTool: GitHubTool {
    static let spec = FeatureToolSpec(
        "github.prComment",
        "Adds a conversation comment to a pull request.",
        params: [prNumber, FeatureToolParameter("body", .string, "Comment text in Markdown.")],
        required: ["number", "body"],
        mutating: true,
        title: "GitHub pull request", action: "Comment", target: ["number"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        try await postIssueComment(args, runtime, noun: "pull request")
    }
}

func postIssueComment(_ args: FeatureArguments, _ runtime: GHRuntime, noun: String) async throws -> String {
    let repository = try runtime.repo(args)
    let number = try args.requirePositiveInt("number")
    let body = try args.requireString("body")
    let comment = try await runtime.client.json(GitHubRequest(
        "POST", "\(repository.apiPath)/issues/\(number)/comments", body: .object(["body": .string(body)])
    ))
    return "Commented on \(noun) #\(number) in \(repository.slug): \(comment.str("html_url") ?? "")"
}

struct GitHubPRReviewTool: GitHubTool {
    static let spec = FeatureToolSpec(
        "github.prReview",
        "Submits a pull request review: APPROVE, REQUEST_CHANGES, or COMMENT, with an optional body and inline comments.",
        params: [
            prNumber,
            FeatureToolParameter("event", .string, "APPROVE, REQUEST_CHANGES, or COMMENT.", allowed: ["APPROVE", "REQUEST_CHANGES", "COMMENT"]),
            FeatureToolParameter("body", .string, "Review summary; required for REQUEST_CHANGES and for COMMENT without inline comments."),
            FeatureToolParameter("comments", .objectArray, "Inline comments, each {path, line, body} plus optional side (LEFT or RIGHT), startLine, startSide."),
            FeatureToolParameter("commitId", .string, "SHA the review applies to. Defaults to the latest commit.")
        ],
        required: ["number", "event"],
        mutating: true,
        title: "GitHub pull request", action: "Review", target: ["number"]
    )

    static func inlineComments(_ args: FeatureArguments) throws -> [JSONValue]? {
        guard let raw = args.value("comments")?.arrayValue, !raw.isEmpty else { return nil }
        return try raw.enumerated().map { index, entry in
            guard let object = entry.objectValue else {
                throw GitHubToolsError.invalidArgument("comments[\(index)] must be an object.")
            }
            let comment = FeatureArguments(object)
            guard let path = comment.string("path"), let body = comment.string("body") else {
                throw GitHubToolsError.invalidArgument("comments[\(index)] needs path and body.")
            }
            guard let line = comment.int("line"), line > 0 else {
                throw GitHubToolsError.invalidArgument("comments[\(index)] needs a positive line.")
            }
            return JSONValue.compactObject([
                ("path", .string(path)), ("body", .string(body)), ("line", .number(Double(line))),
                ("side", .string(comment.string("side")?.uppercased() ?? "RIGHT")),
                ("start_line", comment.int("startLine").json),
                ("start_side", comment.string("startSide").map { .string($0.uppercased()) })
            ])
        }
    }

    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        let repository = try runtime.repo(args)
        let number = try args.requirePositiveInt("number")
        guard let event = try args.choice("event", ["APPROVE", "REQUEST_CHANGES", "COMMENT"], lowercase: false) else {
            throw FeatureArgumentError.missing("event")
        }
        let comments = try Self.inlineComments(args)
        let body = args.string("body")
        if body == nil, event == "REQUEST_CHANGES" || (event == "COMMENT" && comments == nil) {
            throw FeatureArgumentError.missing("body")
        }
        let review = try await runtime.client.json(GitHubRequest(
            "POST", "\(repository.apiPath)/pulls/\(number)/reviews",
            body: JSONValue.compactObject([
                ("event", .string(event)), ("body", body.json), ("commit_id", args.string("commitId").json),
                ("comments", comments.map(JSONValue.array))
            ])
        ))
        return "Submitted review \(review.str("state") ?? event) on pull request #\(number) in \(repository.slug)"
            + " with \(comments?.count ?? 0) inline comments: \(review.str("html_url") ?? "")"
    }
}

struct GitHubPRRequestReviewersTool: GitHubTool {
    static let spec = FeatureToolSpec(
        "github.prRequestReviewers",
        "Requests reviews on a pull request from users and/or teams.",
        params: [
            prNumber,
            FeatureToolParameter("reviewers", .stringArray, "User logins."),
            FeatureToolParameter("teamReviewers", .stringArray, "Team slugs of the owning organization.")
        ],
        required: ["number"],
        mutating: true,
        title: "GitHub pull request", action: "Request reviewers", target: ["number"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        let repository = try runtime.repo(args)
        let number = try args.requirePositiveInt("number")
        let reviewers = args.strings("reviewers") ?? []
        let teams = args.strings("teamReviewers") ?? []
        guard !reviewers.isEmpty || !teams.isEmpty else { throw FeatureArgumentError.missing("reviewers") }
        let pr = try await runtime.client.json(GitHubRequest(
            "POST", "\(repository.apiPath)/pulls/\(number)/requested_reviewers",
            body: JSONValue.compactObject([
                ("reviewers", reviewers.isEmpty ? nil : .array(reviewers.map(JSONValue.string))),
                ("team_reviewers", teams.isEmpty ? nil : .array(teams.map(JSONValue.string)))
            ])
        ))
        let requested = (pr.list("requested_reviewers").compactMap { $0.str("login") }
            + pr.list("requested_teams").compactMap { $0.str("slug").map { "team:\($0)" } }).joined(separator: ", ")
        return "Requested reviewers on pull request #\(number) in \(repository.slug). Now requested: \(requested.isEmpty ? "none" : requested)"
    }
}
