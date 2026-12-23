import FeatureKit
import Foundation
import ToolCore

enum GitLabCI {
    static let pipelineID = FeatureToolParameter("pipelineId", .integer, "Pipeline id (the global id, not the per-project #iid).")
    static let jobID = FeatureToolParameter("jobId", .integer, "Job id (from gitlab.pipelineGet).")

    /// Accepts `{"KEY": "value"}` or `[{"key": "KEY", "value": "v", "variable_type": "file"}]`.
    static func variables(_ value: JSONValue?) throws -> [(key: String, value: String, type: String?)] {
        guard let value else { return [] }
        var result: [(key: String, value: String, type: String?)] = []
        if let object = value.objectValue {
            for key in object.keys.sorted() {
                guard let text = object[key]?.flexibleStringValue else {
                    throw GitLabToolsError.invalidArgument("variables.\(key) must be a string, number, or boolean.")
                }
                result.append((key, text, nil))
            }
        } else if let array = value.arrayValue {
            for item in array {
                guard let key = item.str("key")?.nilIfBlank, let text = item.at("value")?.flexibleStringValue else {
                    throw GitLabToolsError.invalidArgument("each variable needs key and value.")
                }
                result.append((key, text, item.str("variable_type") ?? item.str("variableType")))
            }
        } else {
            throw GitLabToolsError.invalidArgument("variables must be an object or an array of {key, value}.")
        }
        return result
    }

    static func variablesJSON(_ variables: [(key: String, value: String, type: String?)], withType: Bool) -> JSONValue? {
        guard !variables.isEmpty else { return nil }
        return .array(variables.map { variable in
            JSONValue.compactObject([
                ("key", .string(variable.key)),
                ("value", .string(variable.value)),
                ("variable_type", withType ? variable.type.json : nil)
            ])
        })
    }
}

struct GitLabPipelineListTool: GitLabTool {
    static let spec = FeatureToolSpec(
        "gitlab.pipelineList",
        "Lists the CI/CD pipelines of a GitLab project, newest first, with filters.",
        params: [
            FeatureToolParameter("ref", .string, "Filter by branch or tag."),
            FeatureToolParameter("status", .string, "Filter by status: created, waiting_for_resource, preparing, pending, running, success, failed, canceled, skipped, manual, scheduled."),
            FeatureToolParameter("source", .string, "Filter by source: push, web, trigger, schedule, api, external, pipeline, chat, merge_request_event, parent_pipeline, ..."),
            FeatureToolParameter("sha", .string, "Filter by commit SHA."),
            FeatureToolParameter("username", .string, "Filter by the user who triggered the pipeline."),
            .limit, .page
        ],
        title: "GitLab pipelines", action: "List", kind: .search, target: ["project"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GLRuntime) async throws -> String {
        let project = try runtime.gitlabProject(args)
        let client = try runtime.client()
        var query: [(name: String, value: String)] = []
        for (argument, name) in [("ref", "ref"), ("status", "status"), ("source", "source"), ("sha", "sha"), ("username", "username")] {
            if let value = args.string(argument) { query.append((name, value)) }
        }
        query += args.pageQuery
        let response = try await client.send(GitLabRequest("GET", "\(project.apiPath)/pipelines", query: query))
        let items = response.json?.arrayValue ?? []
        guard !items.isEmpty else { return "No pipelines in \(project.display) match." }
        return "Pipelines in \(project.display) (page \(args.page)):\n"
            + items.map(GitLabRenderer.pipelineLine).joined(separator: "\n")
            + GitLabRenderer.moreNote(response.hasNextPage, page: args.page)
    }
}

struct GitLabPipelineGetTool: GitLabTool {
    static let spec = FeatureToolSpec(
        "gitlab.pipelineGet",
        "Shows one pipeline with its jobs by stage and the list of failed jobs (read their output with gitlab.jobLogs).",
        params: [
            GitLabCI.pipelineID,
            FeatureToolParameter("includeRetried", .boolean, "Include retried (superseded) jobs (default false).")
        ],
        required: ["pipelineId"],
        outputCeiling: 60_000,
        title: "GitLab pipeline", action: "Read", target: ["pipelineId"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GLRuntime) async throws -> String {
        let project = try runtime.gitlabProject(args)
        let client = try runtime.client()
        let id = try args.requirePositiveInt("pipelineId")
        let pipeline = try await client.json(GitLabRequest("GET", "\(project.apiPath)/pipelines/\(id)"))
        let jobs = try await client.collect(
            GitLabRequest("GET", "\(project.apiPath)/pipelines/\(id)/jobs", query: [
                ("per_page", "100"), ("include_retried", (args.bool("includeRetried") ?? false) ? "true" : "false")
            ]),
            limit: 400, maxPages: 4
        )
        return GitLabRenderer.pipelineDetail(pipeline) + "\n" + GitLabRenderer.jobsSummary(jobs.items)
            + (jobs.more ? "\n(more jobs exist; only the first \(jobs.items.count) are shown)" : "")
    }
}

struct GitLabJobLogsTool: GitLabTool {
    static let spec = FeatureToolSpec(
        "gitlab.jobLogs",
        "Downloads the trace (log) of one CI job and returns a bounded digest: the lines that look like errors, optional lines matching grep, and the last lines.",
        params: [
            GitLabCI.jobID,
            FeatureToolParameter("tail", .integer, "How many final lines to include, 0-2000 (default 150)."),
            FeatureToolParameter("errors", .boolean, "Include the lines that look like errors (default true)."),
            FeatureToolParameter("grep", .string, "Also include lines containing this text (case-insensitive)."),
            FeatureToolParameter("maxBytes", .integer, "Byte limit for the digest, 1000-200000 (default 20000).")
        ],
        required: ["jobId"],
        outputCeiling: 240_000,
        title: "GitLab job log", action: "Read", target: ["jobId"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GLRuntime) async throws -> String {
        let project = try runtime.gitlabProject(args)
        let client = try runtime.client()
        let id = try args.requirePositiveInt("jobId")
        let response = try await client.send(
            GitLabRequest("GET", "\(project.apiPath)/jobs/\(id)/trace", accept: "text/plain")
        )
        let maxBytes = FeatureText.clamp(args.int("maxBytes"), default: 20_000, in: 1_000...200_000)
        return "Job \(id) in \(project.display). " + GitLabLogDigest.render(
            log: response.text,
            tail: FeatureText.clamp(args.int("tail"), default: 150, in: 0...2_000),
            includeErrors: args.bool("errors") ?? true,
            grep: args.string("grep"),
            maxBytes: maxBytes
        )
    }
}

struct GitLabPipelineCreateTool: GitLabTool {
    static let spec = FeatureToolSpec(
        "gitlab.pipelineCreate",
        "Starts a new pipeline on a branch or tag, optionally with variables.",
        params: [
            FeatureToolParameter("ref", .string, "Branch or tag to run on."),
            FeatureToolParameter("variables", .any, "Pipeline variables: an object {\"KEY\": \"value\"}, or an array of {key, value, variable_type}.")
        ],
        required: ["ref"],
        mutating: true,
        title: "GitLab pipeline", action: "Create", target: ["ref"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GLRuntime) async throws -> String {
        let project = try runtime.gitlabProject(args)
        let client = try runtime.client()
        let ref = try args.requireString("ref")
        let variables = try GitLabCI.variables(args.value("variables"))
        let pipeline = try await client.json(GitLabRequest("POST", "\(project.apiPath)/pipeline", body: JSONValue.compactObject([
            ("ref", .string(ref)),
            ("variables", GitLabCI.variablesJSON(variables, withType: true))
        ])))
        // Variable values may be sensitive: only the names are reported.
        let names = variables.isEmpty ? "" : "\nVariables set: \(variables.map(\.key).joined(separator: ", "))"
        return "Pipeline started in \(project.display):\n" + GitLabRenderer.pipelineDetail(pipeline) + names
    }
}

struct GitLabPipelineRetryTool: GitLabTool {
    static let spec = FeatureToolSpec(
        "gitlab.pipelineRetry",
        "Retries the failed and canceled jobs of a pipeline.",
        params: [GitLabCI.pipelineID],
        required: ["pipelineId"],
        mutating: true,
        title: "GitLab pipeline", action: "Retry", target: ["pipelineId"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GLRuntime) async throws -> String {
        let project = try runtime.gitlabProject(args)
        let id = try args.requirePositiveInt("pipelineId")
        let pipeline = try await runtime.client().json(GitLabRequest("POST", "\(project.apiPath)/pipelines/\(id)/retry"))
        return "Retry requested for pipeline \(id) in \(project.display); status: \(pipeline.str("status") ?? "unknown")."
    }
}

struct GitLabPipelineCancelTool: GitLabTool {
    static let spec = FeatureToolSpec(
        "gitlab.pipelineCancel",
        "Cancels the running and pending jobs of a pipeline.",
        params: [GitLabCI.pipelineID],
        required: ["pipelineId"],
        mutating: true,
        title: "GitLab pipeline", action: "Cancel", target: ["pipelineId"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GLRuntime) async throws -> String {
        let project = try runtime.gitlabProject(args)
        let id = try args.requirePositiveInt("pipelineId")
        let pipeline = try await runtime.client().json(GitLabRequest("POST", "\(project.apiPath)/pipelines/\(id)/cancel"))
        return "Cancellation requested for pipeline \(id) in \(project.display); status: \(pipeline.str("status") ?? "unknown")."
    }
}

struct GitLabJobRetryTool: GitLabTool {
    static let spec = FeatureToolSpec(
        "gitlab.jobRetry",
        "Retries one CI job; GitLab creates a new job with a new id.",
        params: [GitLabCI.jobID],
        required: ["jobId"],
        mutating: true,
        title: "GitLab job", action: "Retry", target: ["jobId"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GLRuntime) async throws -> String {
        let project = try runtime.gitlabProject(args)
        let id = try args.requirePositiveInt("jobId")
        let job = try await runtime.client().json(GitLabRequest("POST", "\(project.apiPath)/jobs/\(id)/retry"))
        return "Job \(id) in \(project.display) retried as:\n" + GitLabRenderer.jobDetail(job)
    }
}

struct GitLabJobCancelTool: GitLabTool {
    static let spec = FeatureToolSpec(
        "gitlab.jobCancel",
        "Cancels one CI job that is pending or running.",
        params: [GitLabCI.jobID],
        required: ["jobId"],
        mutating: true,
        title: "GitLab job", action: "Cancel", target: ["jobId"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GLRuntime) async throws -> String {
        let project = try runtime.gitlabProject(args)
        let id = try args.requirePositiveInt("jobId")
        let job = try await runtime.client().json(GitLabRequest("POST", "\(project.apiPath)/jobs/\(id)/cancel"))
        return "Cancellation requested in \(project.display):\n" + GitLabRenderer.jobDetail(job)
    }
}

struct GitLabJobPlayTool: GitLabTool {
    static let spec = FeatureToolSpec(
        "gitlab.jobPlay",
        "Starts a manual CI job (status manual), optionally with job variables.",
        params: [
            GitLabCI.jobID,
            FeatureToolParameter("variables", .any, "Job variables: an object {\"KEY\": \"value\"}, or an array of {key, value}.")
        ],
        required: ["jobId"],
        mutating: true,
        title: "GitLab job", action: "Play", target: ["jobId"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GLRuntime) async throws -> String {
        let project = try runtime.gitlabProject(args)
        let id = try args.requirePositiveInt("jobId")
        let variables = try GitLabCI.variables(args.value("variables"))
        let body = variables.isEmpty
            ? nil
            : JSONValue.compactObject([("job_variables_attributes", GitLabCI.variablesJSON(variables, withType: false))])
        let job = try await runtime.client().json(GitLabRequest("POST", "\(project.apiPath)/jobs/\(id)/play", body: body))
        let names = variables.isEmpty ? "" : "\nVariables set: \(variables.map(\.key).joined(separator: ", "))"
        return "Manual job started in \(project.display):\n" + GitLabRenderer.jobDetail(job) + names
    }
}

struct GitLabJobArtifactsTool: GitLabTool {
    static let spec = FeatureToolSpec(
        "gitlab.jobArtifacts",
        "Lists the artifacts of one CI job: archive, reports, and trace with type, size, and expiry. It does not download them.",
        params: [GitLabCI.jobID],
        required: ["jobId"],
        title: "GitLab job artifacts", action: "List", target: ["jobId"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GLRuntime) async throws -> String {
        let project = try runtime.gitlabProject(args)
        let id = try args.requirePositiveInt("jobId")
        let job = try await runtime.client().json(GitLabRequest("GET", "\(project.apiPath)/jobs/\(id)"))
        var lines = [GitLabRenderer.jobDetail(job)]
        let artifacts = job.list("artifacts")
        if artifacts.isEmpty {
            lines.append("Artifacts: none")
        } else {
            lines.append("Artifacts (\(artifacts.count)):")
            for artifact in artifacts.prefix(60) {
                lines.append("  \(artifact.str("file_type") ?? "?"): \(artifact.str("filename") ?? "?") — "
                    + "\(artifact.int("size").map(GitLabRenderer.byteCount) ?? "?")"
                    + (artifact.str("file_format").map { ", \($0)" } ?? ""))
            }
        }
        if let expires = job.str("artifacts_expire_at") { lines.append("Artifacts expire: \(GitLabRenderer.short(expires))") }
        if job.at("artifacts_file")?.objectValue != nil {
            lines.append("Archive download path: GET /projects/\(project.encoded)/jobs/\(id)/artifacts")
        }
        return lines.joined(separator: "\n")
    }
}
