import FeatureKit
import Foundation
import ToolCore

private let runID = FeatureToolParameter("runId", .integer, "Workflow run id (from github.runList).")
private let workflowParam = FeatureToolParameter("workflow", .string, "Workflow id or file name, for example \"ci.yml\".")

struct GitHubWorkflowListTool: GitHubTool {
    static let spec = FeatureToolSpec(
        "github.workflowList",
        "Lists the GitHub Actions workflows of a repository (id, name, file, state).",
        params: [.limit, .page],
        title: "GitHub workflows", action: "List", kind: .search, target: ["repo"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        let repository = try runtime.repo(args)
        let response = try await runtime.client.send(
            GitHubRequest("GET", "\(repository.apiPath)/actions/workflows", query: args.pageQuery)
        )
        let workflows = response.json?.list("workflows") ?? []
        guard !workflows.isEmpty else { return "Workflows in \(repository.slug): none." }
        return "Workflows in \(repository.slug) (\(workflows.count)):\n"
            + workflows.map {
                "workflow \($0.str("id") ?? "?") [\($0.str("state") ?? "?")] \($0.str("name") ?? "?") — \($0.str("path") ?? "?")"
            }.joined(separator: "\n")
            + GitHubRenderer.moreNote(response.hasNextPage, page: args.page)
    }
}

struct GitHubRunListTool: GitHubTool {
    static let spec = FeatureToolSpec(
        "github.runList",
        "Lists GitHub Actions workflow runs, newest first, one line each (run id, status/conclusion, workflow, branch, event, commit, title).",
        params: [
            FeatureToolParameter("branch", .string, "Only runs of this branch."),
            FeatureToolParameter("status", .string, "Status or conclusion: queued, in_progress, completed, success, failure, cancelled, skipped, timed_out, action_required, neutral, waiting, requested, pending."),
            FeatureToolParameter("event", .string, "Triggering event, for example push, pull_request, workflow_dispatch."),
            workflowParam,
            FeatureToolParameter("actor", .string, "Login that triggered the run."),
            FeatureToolParameter("headSha", .string, "Only runs of this commit SHA."),
            .limit, .page
        ],
        title: "GitHub workflow runs", action: "List", kind: .search, target: ["repo"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        let repository = try runtime.repo(args)
        var query = args.pageQuery
        for (key, name) in [("branch", "branch"), ("status", "status"), ("event", "event"), ("actor", "actor"), ("headSha", "head_sha")] {
            if let value = args.string(key) { query.append((name, value)) }
        }
        let path = args.string("workflow").map {
            "\(repository.apiPath)/actions/workflows/\(FeatureText.pathSegment($0))/runs"
        } ?? "\(repository.apiPath)/actions/runs"
        let response = try await runtime.client.send(GitHubRequest("GET", path, query: query))
        let runs = response.json?.list("workflow_runs") ?? []
        guard !runs.isEmpty else { return "Workflow runs in \(repository.slug): none match." }
        let total = response.json?.int("total_count").map { " of \($0)" } ?? ""
        return "Workflow runs in \(repository.slug) (\(runs.count)\(total), page \(args.page)):\n"
            + runs.map(GitHubRenderer.runLine).joined(separator: "\n")
            + GitHubRenderer.moreNote(response.hasNextPage, page: args.page)
    }
}

struct GitHubRunGetTool: GitHubTool {
    static let spec = FeatureToolSpec(
        "github.runGet",
        "Shows one workflow run with its jobs and the failed steps of each job. Use the job ids with github.jobLogs.",
        params: [runID, FeatureToolParameter("attempt", .integer, "Run attempt; defaults to the latest.")],
        required: ["runId"],
        title: "GitHub workflow run", action: "Read", target: ["runId"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        let repository = try runtime.repo(args)
        let id = try args.requirePositiveInt("runId")
        let base = "\(repository.apiPath)/actions/runs/\(id)"
        let attempt = args.int("attempt")
        let run = try await runtime.client.json(
            GitHubRequest("GET", attempt.map { "\(base)/attempts/\($0)" } ?? base)
        )
        var sections = [GitHubRenderer.runDetail(run)]
        do {
            let jobsPath = attempt.map { "\(base)/attempts/\($0)/jobs" } ?? "\(base)/jobs"
            let response = try await runtime.client.send(
                GitHubRequest("GET", jobsPath, query: [("per_page", "100"), ("filter", "latest")])
            )
            let jobs = response.json?.list("jobs") ?? []
            if jobs.isEmpty {
                sections.append("Jobs: none")
            } else {
                let failed = jobs.filter { GitHubRenderer.failingConclusions.contains($0.str("conclusion") ?? "") }.count
                sections.append("Jobs (\(jobs.count), \(failed) failed):\n" + jobs.map(GitHubRenderer.jobBlock).joined(separator: "\n"))
                if response.hasNextPage { sections.append("(more than 100 jobs; the rest is not listed)") }
            }
        } catch {
            sections.append("Jobs: unavailable (\(error.localizedDescription))")
        }
        return sections.joined(separator: "\n")
    }
}

struct GitHubJobLogsTool: GitHubTool {
    static let spec = FeatureToolSpec(
        "github.jobLogs",
        "Downloads the log of one GitHub Actions job (job id from github.runGet or github.prGet) and returns a bounded digest: the error lines, optional lines matching grep, and the last lines. Requires a token with access to the repository.",
        params: [
            FeatureToolParameter("jobId", .integer, "Job id."),
            FeatureToolParameter("tail", .integer, "How many final lines to include, 0-2000 (default 150)."),
            FeatureToolParameter("errors", .boolean, "Include the lines marked ##[error], or otherwise lines that look like errors (default true)."),
            FeatureToolParameter("grep", .string, "Also include lines containing this text (case-insensitive)."),
            FeatureToolParameter("maxBytes", .integer, "Byte limit for the digest, 1000-200000 (default 20000).")
        ],
        required: ["jobId"],
        outputCeiling: 240_000,
        title: "GitHub job log", action: "Read", target: ["jobId"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        let repository = try runtime.repo(args)
        let id = try args.requirePositiveInt("jobId")
        guard runtime.client.isAuthenticated else {
            throw GitHubToolsError.authenticationRequired(tool: Self.spec.name)
        }
        // GitHub answers with a redirect to a short-lived storage URL; the
        // client follows it without forwarding the token.
        let response = try await runtime.client.send(
            GitHubRequest("GET", "\(repository.apiPath)/actions/jobs/\(id)/logs")
        )
        let maxBytes = FeatureText.clamp(args.int("maxBytes"), default: 20_000, in: 1_000...200_000)
        return "Job \(id) in \(repository.slug). " + GitHubLogDigest.render(
            log: response.text,
            tail: FeatureText.clamp(args.int("tail"), default: 150, in: 0...2_000),
            includeErrors: args.bool("errors") ?? true,
            grep: args.string("grep"),
            maxBytes: maxBytes
        )
    }
}

struct GitHubRunRerunTool: GitHubTool {
    static let spec = FeatureToolSpec(
        "github.runRerun",
        "Re-runs a workflow run: all jobs, or only the failed ones with failedOnly=true.",
        params: [
            runID,
            FeatureToolParameter("failedOnly", .boolean, "Re-run only the failed jobs (default false)."),
            FeatureToolParameter("debug", .boolean, "Enable debug logging for the re-run.")
        ],
        required: ["runId"],
        mutating: true,
        title: "GitHub workflow run", action: "Re-run", target: ["runId"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        let repository = try runtime.repo(args)
        let id = try args.requirePositiveInt("runId")
        let failedOnly = args.bool("failedOnly") ?? false
        _ = try await runtime.client.send(GitHubRequest(
            "POST", "\(repository.apiPath)/actions/runs/\(id)/\(failedOnly ? "rerun-failed-jobs" : "rerun")",
            body: JSONValue.compactObject([("enable_debug_logging", args.bool("debug").json)])
        ))
        return "Re-run requested for run \(id) in \(repository.slug) (\(failedOnly ? "failed jobs only" : "all jobs"))."
    }
}

struct GitHubRunCancelTool: GitHubTool {
    static let spec = FeatureToolSpec(
        "github.runCancel",
        "Cancels a workflow run that is queued or in progress.",
        params: [runID],
        required: ["runId"],
        mutating: true,
        title: "GitHub workflow run", action: "Cancel", target: ["runId"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        let repository = try runtime.repo(args)
        let id = try args.requirePositiveInt("runId")
        _ = try await runtime.client.send(GitHubRequest("POST", "\(repository.apiPath)/actions/runs/\(id)/cancel"))
        return "Cancellation requested for run \(id) in \(repository.slug)."
    }
}

struct GitHubWorkflowDispatchTool: GitHubTool {
    static let spec = FeatureToolSpec(
        "github.workflowDispatch",
        "Triggers a workflow that has a workflow_dispatch trigger, on a branch or tag, with optional inputs.",
        params: [
            workflowParam,
            FeatureToolParameter("ref", .string, "Branch or tag to run on. Defaults to the repository default branch."),
            FeatureToolParameter("inputs", .object, "Workflow inputs as an object of string values.")
        ],
        required: ["workflow"],
        mutating: true,
        title: "GitHub workflow", action: "Dispatch", target: ["workflow"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        let repository = try runtime.repo(args)
        let workflow = try args.requireString("workflow")
        var ref = args.string("ref")
        if ref == nil {
            ref = try await runtime.client.json(GitHubRequest("GET", repository.apiPath)).str("default_branch")
        }
        guard let ref else { throw FeatureArgumentError.missing("ref") }
        var inputs: [String: JSONValue]?
        if let raw = args.value("inputs") {
            guard let object = raw.objectValue else {
                throw GitHubToolsError.invalidArgument("inputs must be an object.")
            }
            inputs = object.compactMapValues { $0.flexibleStringValue.map(JSONValue.string) }
        }
        _ = try await runtime.client.send(GitHubRequest(
            "POST", "\(repository.apiPath)/actions/workflows/\(FeatureText.pathSegment(workflow))/dispatches",
            body: JSONValue.compactObject([("ref", .string(ref)), ("inputs", inputs.map(JSONValue.object))])
        ))
        return "Dispatched workflow \(workflow) on \(ref) in \(repository.slug). Find the new run with github.runList event=workflow_dispatch."
    }
}

struct GitHubArtifactListTool: GitHubTool {
    static let spec = FeatureToolSpec(
        "github.artifactList",
        "Lists GitHub Actions artifacts of a workflow run, or of the whole repository when runId is omitted.",
        params: [
            FeatureToolParameter("runId", .integer, "Workflow run id; omit for all artifacts of the repository."),
            FeatureToolParameter("name", .string, "Only artifacts with exactly this name."),
            .limit, .page
        ],
        title: "GitHub artifacts", action: "List", kind: .search, target: ["runId"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        let repository = try runtime.repo(args)
        var query = args.pageQuery
        if let name = args.string("name") { query.append(("name", name)) }
        let path = args.int("runId").map { "\(repository.apiPath)/actions/runs/\($0)/artifacts" }
            ?? "\(repository.apiPath)/actions/artifacts"
        let response = try await runtime.client.send(GitHubRequest("GET", path, query: query))
        let artifacts = response.json?.list("artifacts") ?? []
        guard !artifacts.isEmpty else { return "Artifacts in \(repository.slug): none." }
        let total = response.json?.int("total_count").map { " of \($0)" } ?? ""
        return "Artifacts in \(repository.slug) (\(artifacts.count)\(total), page \(args.page)):\n"
            + artifacts.map(GitHubRenderer.artifactLine).joined(separator: "\n")
            + GitHubRenderer.moreNote(response.hasNextPage, page: args.page)
    }
}
