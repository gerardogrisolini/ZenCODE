import FeatureKit
import Foundation
import ToolCore

enum GitHubRenderer {
    static func timestamp(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    /// `2026-12-08T17:03:50Z` -> `2026-12-08 17:03Z`.
    static func short(_ iso: String?) -> String {
        guard let iso, iso.count >= 16, iso.dropFirst(10).first == "T" else { return iso ?? "-" }
        return "\(iso.prefix(10)) \(iso.dropFirst(11).prefix(5))Z"
    }

    static func duration(from start: String?, to end: String?) -> String? {
        let formatter = ISO8601DateFormatter()
        guard let start, let end, let from = formatter.date(from: start), let to = formatter.date(from: end) else {
            return nil
        }
        return FeatureText.duration(seconds: max(Int(to.timeIntervalSince(from)), 0))
    }

    static func names(_ values: [JSONValue], key: String = "login") -> String {
        values.compactMap { $0.str(key) }.joined(separator: ", ")
    }

    static func moreNote(_ more: Bool, page: Int) -> String {
        more ? "\nMore results available: pass page=\(page + 1)." : ""
    }

    static func body(_ text: String?, maxBytes: Int = 4_000) -> String {
        guard let text = text?.nilIfBlank else { return "(empty)" }
        return FeatureText.clip(text, maxBytes: maxBytes)
    }

    // MARK: Pull requests

    static func pullRequestState(_ pr: JSONValue) -> String {
        if pr.str("merged_at") != nil || pr.flag("merged") == true { return "merged" }
        if pr.flag("draft") == true, pr.str("state") == "open" { return "draft" }
        return pr.str("state") ?? "unknown"
    }

    static func pullRequestLine(_ pr: JSONValue) -> String {
        let number = pr.str("number") ?? "?"
        let author = pr.str("user", "login") ?? "unknown"
        let head = pr.str("head", "label") ?? pr.str("head", "ref") ?? "?"
        let base = pr.str("base", "ref") ?? "?"
        return "#\(number) [\(pullRequestState(pr))] \(FeatureText.oneLine(pr.str("title"))) — @\(author), "
            + "\(head) → \(base), updated \(short(pr.str("updated_at")))"
    }

    static func pullRequestDetail(_ pr: JSONValue) -> String {
        var lines: [String] = []
        lines.append("PR #\(pr.str("number") ?? "?"): \(FeatureText.oneLine(pr.str("title"), max: 200))")
        var state = "State: \(pullRequestState(pr))"
        if let mergedAt = pr.str("merged_at") {
            state += " at \(short(mergedAt))" + (pr.str("merged_by", "login").map { " by @\($0)" } ?? "")
        }
        lines.append(state)
        lines.append("Author: @\(pr.str("user", "login") ?? "unknown")  Branch: \(pr.str("head", "label") ?? "?") → \(pr.str("base", "ref") ?? "?")")
        lines.append("Head SHA: \(pr.str("head", "sha") ?? "?")")
        let mergeable: String
        switch pr.flag("mergeable") {
        case true?: mergeable = "yes"
        case false?: mergeable = "no"
        case nil: mergeable = pullRequestState(pr) == "merged" ? "n/a" : "unknown (GitHub is still computing; retry shortly)"
        }
        lines.append("Mergeable: \(mergeable)" + (pr.str("mergeable_state").map { "; merge state: \($0)" } ?? ""))
        if let additions = pr.int("additions"), let deletions = pr.int("deletions") {
            lines.append("Changes: +\(additions) −\(deletions) in \(pr.int("changed_files") ?? 0) files, "
                + "\(pr.int("commits") ?? 0) commits, \(pr.int("comments") ?? 0) comments, "
                + "\(pr.int("review_comments") ?? 0) review comments")
        }
        let labels = names(pr.list("labels"), key: "name")
        if !labels.isEmpty { lines.append("Labels: \(labels)") }
        let assignees = names(pr.list("assignees"))
        if !assignees.isEmpty { lines.append("Assignees: \(assignees)") }
        let reviewers = (pr.list("requested_reviewers").compactMap { $0.str("login") }
            + pr.list("requested_teams").compactMap { $0.str("slug").map { "team:\($0)" } }).joined(separator: ", ")
        if !reviewers.isEmpty { lines.append("Requested reviewers: \(reviewers)") }
        lines.append("Created: \(short(pr.str("created_at")))  Updated: \(short(pr.str("updated_at")))")
        if let url = pr.str("html_url") { lines.append("URL: \(url)") }
        return lines.joined(separator: "\n")
    }

    /// Latest decisive review per reviewer.
    static func reviewSummary(_ reviews: [JSONValue]) -> String {
        var order: [String] = []
        var latest: [String: (state: String, at: String?)] = [:]
        for review in reviews {
            guard let login = review.str("user", "login"), let state = review.str("state"), state != "PENDING" else { continue }
            if latest[login] == nil { order.append(login) }
            if state == "COMMENTED", let existing = latest[login], existing.state != "COMMENTED" { continue }
            latest[login] = (state, review.str("submitted_at"))
        }
        guard !order.isEmpty else { return "Reviews: none" }
        let parts = order.compactMap { login in
            latest[login].map { "@\(login) \($0.state) (\(short($0.at)))" }
        }
        return "Reviews: " + parts.joined(separator: "; ")
    }

    static func checkState(_ run: JSONValue) -> String {
        run.str("conclusion") ?? run.str("status") ?? "unknown"
    }

    static let failingConclusions: Set<String> = ["failure", "timed_out", "cancelled", "action_required", "startup_failure"]

    static func checksSummary(_ checkRuns: [JSONValue], sha: String?) -> String {
        let label = "Checks" + (sha.map { " (head \($0.prefix(7)))" } ?? "")
        guard !checkRuns.isEmpty else { return "\(label): none" }
        var counts: [String: Int] = [:]
        for run in checkRuns { counts[checkState(run), default: 0] += 1 }
        let summary = counts.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", ")
        var lines = ["\(label): \(checkRuns.count) total — \(summary)"]
        let notable = checkRuns.filter { run in
            failingConclusions.contains(checkState(run)) || run.str("status") != "completed"
        }
        for run in notable.prefix(25) {
            let mark = run.str("status") == "completed" ? "✗" : "…"
            lines.append("  \(mark) \(run.str("name") ?? "?") [\(checkState(run))] check/job id \(run.str("id") ?? "?")")
        }
        if notable.count > 25 { lines.append("  (+\(notable.count - 25) more)") }
        return lines.joined(separator: "\n")
    }

    static func fileLine(_ file: JSONValue) -> String {
        let status = file.str("status") ?? "modified"
        let mark: String
        switch status {
        case "added": mark = "A"
        case "removed": mark = "D"
        case "renamed": mark = "R"
        case "copied": mark = "C"
        default: mark = "M"
        }
        var line = "\(mark) \(file.str("filename") ?? "?") (+\(file.int("additions") ?? 0) −\(file.int("deletions") ?? 0))"
        if let previous = file.str("previous_filename") { line += " ← \(previous)" }
        return line
    }

    // MARK: Issues

    static func issueLine(_ issue: JSONValue) -> String {
        let labels = names(issue.list("labels"), key: "name")
        return "#\(issue.str("number") ?? "?") [\(issue.str("state") ?? "?")] \(FeatureText.oneLine(issue.str("title"))) — "
            + "@\(issue.str("user", "login") ?? "unknown"), \(issue.int("comments") ?? 0) comments, "
            + "updated \(short(issue.str("updated_at")))" + (labels.isEmpty ? "" : " {\(labels)}")
    }

    static func issueDetail(_ issue: JSONValue) -> String {
        var lines = ["Issue #\(issue.str("number") ?? "?"): \(FeatureText.oneLine(issue.str("title"), max: 200))"]
        lines.append("State: \(issue.str("state") ?? "?")" + (issue.str("state_reason").map { " (\($0))" } ?? ""))
        lines.append("Author: @\(issue.str("user", "login") ?? "unknown")  Comments: \(issue.int("comments") ?? 0)")
        let labels = names(issue.list("labels"), key: "name")
        if !labels.isEmpty { lines.append("Labels: \(labels)") }
        let assignees = names(issue.list("assignees"))
        if !assignees.isEmpty { lines.append("Assignees: \(assignees)") }
        if let milestone = issue.str("milestone", "title") { lines.append("Milestone: \(milestone)") }
        lines.append("Created: \(short(issue.str("created_at")))  Updated: \(short(issue.str("updated_at")))")
        if let url = issue.str("html_url") { lines.append("URL: \(url)") }
        return lines.joined(separator: "\n")
    }

    static func commentBlock(_ comment: JSONValue, maxBytes: Int = 1_500) -> String {
        "— @\(comment.str("user", "login") ?? "unknown") at \(short(comment.str("created_at"))) (comment id \(comment.str("id") ?? "?")):\n"
            + body(comment.str("body"), maxBytes: maxBytes)
    }

    // MARK: Actions

    static func runState(_ run: JSONValue) -> String {
        let status = run.str("status") ?? "unknown"
        return run.str("conclusion").map { "\(status)/\($0)" } ?? status
    }

    static func runLine(_ run: JSONValue) -> String {
        "run \(run.str("id") ?? "?") [\(runState(run))] \(run.str("name") ?? "?") #\(run.str("run_number") ?? "?") — "
            + "\(run.str("head_branch") ?? "?"), \(run.str("event") ?? "?"), \((run.str("head_sha") ?? "").prefix(7)), "
            + "\(short(run.str("created_at"))) — \(FeatureText.oneLine(run.str("display_title"), max: 90))"
    }

    static func runDetail(_ run: JSONValue) -> String {
        var lines = ["Run \(run.str("id") ?? "?"): \(run.str("name") ?? "?") #\(run.str("run_number") ?? "?")"
            + " (attempt \(run.str("run_attempt") ?? "1"))"]
        lines.append("State: \(runState(run))")
        lines.append("Title: \(FeatureText.oneLine(run.str("display_title"), max: 200))")
        lines.append("Branch: \(run.str("head_branch") ?? "?")  Event: \(run.str("event") ?? "?")  SHA: \(run.str("head_sha") ?? "?")")
        lines.append("Actor: @\(run.str("actor", "login") ?? "unknown")  Workflow: \(run.str("path") ?? "?")")
        var timing = "Created: \(short(run.str("created_at")))  Updated: \(short(run.str("updated_at")))"
        if run.str("status") == "completed",
           let elapsed = duration(from: run.str("run_started_at"), to: run.str("updated_at")) {
            timing += "  Duration: \(elapsed)"
        }
        lines.append(timing)
        if let url = run.str("html_url") { lines.append("URL: \(url)") }
        return lines.joined(separator: "\n")
    }

    static func jobState(_ job: JSONValue) -> String {
        let status = job.str("status") ?? "unknown"
        return job.str("conclusion").map { "\(status)/\($0)" } ?? status
    }

    /// One job with its failed steps.
    static func jobBlock(_ job: JSONValue) -> String {
        var line = "job \(job.str("id") ?? "?") [\(jobState(job))] \(job.str("name") ?? "?")"
        if let elapsed = duration(from: job.str("started_at"), to: job.str("completed_at")) { line += " (\(elapsed))" }
        var lines = [line]
        for step in job.list("steps") {
            guard let conclusion = step.str("conclusion"), failingConclusions.contains(conclusion) else { continue }
            lines.append("  ✗ step \(step.str("number") ?? "?"): \(step.str("name") ?? "?") [\(conclusion)]")
        }
        return lines.joined(separator: "\n")
    }

    static func artifactLine(_ artifact: JSONValue) -> String {
        let size = artifact.int("size_in_bytes").map { byteCount($0) } ?? "?"
        return "artifact \(artifact.str("id") ?? "?") \(artifact.str("name") ?? "?") — \(size)"
            + (artifact.flag("expired") == true ? ", expired" : "")
            + ", created \(short(artifact.str("created_at")))"
            + (artifact.str("workflow_run", "id").map { ", run \($0)" } ?? "")
    }

    static func byteCount(_ bytes: Int) -> String {
        if bytes >= 1_048_576 { return String(format: "%.1f MB", Double(bytes) / 1_048_576) }
        if bytes >= 1_024 { return String(format: "%.1f KB", Double(bytes) / 1_024) }
        return "\(bytes) B"
    }

    // MARK: Releases

    static func releaseFlags(_ release: JSONValue) -> String {
        var flags: [String] = []
        if release.flag("draft") == true { flags.append("draft") }
        if release.flag("prerelease") == true { flags.append("prerelease") }
        return flags.isEmpty ? "" : " [\(flags.joined(separator: ", "))]"
    }

    static func releaseLine(_ release: JSONValue) -> String {
        "release \(release.str("id") ?? "?") \(release.str("tag_name") ?? "?")\(releaseFlags(release)) — "
            + "\(FeatureText.oneLine(release.str("name"), max: 80)), published \(short(release.str("published_at") ?? release.str("created_at")))"
    }

    static func releaseDetail(_ release: JSONValue, bodyBytes: Int = 6_000) -> String {
        var lines = ["Release \(release.str("id") ?? "?"): \(release.str("tag_name") ?? "?")\(releaseFlags(release))"]
        lines.append("Name: \(FeatureText.oneLine(release.str("name"), max: 200))")
        lines.append("Target: \(release.str("target_commitish") ?? "?")  Author: @\(release.str("author", "login") ?? "unknown")")
        lines.append("Created: \(short(release.str("created_at")))  Published: \(short(release.str("published_at")))")
        if let url = release.str("html_url") { lines.append("URL: \(url)") }
        let assets = release.list("assets")
        if !assets.isEmpty {
            lines.append("Assets:")
            for asset in assets.prefix(40) {
                lines.append("  \(asset.str("name") ?? "?") — \(asset.int("size").map(byteCount) ?? "?"), "
                    + "\(asset.int("download_count") ?? 0) downloads (asset id \(asset.str("id") ?? "?"))")
            }
        }
        lines.append("Notes:\n\(body(release.str("body"), maxBytes: bodyBytes))")
        return lines.joined(separator: "\n")
    }
}

/// Reduces an Actions job log to its error lines, optional matches, and tail.
enum GitHubLogDigest {
    static func errorLines(_ lines: [Substring]) -> [(number: Int, text: Substring)] {
        let annotated = lines.enumerated().filter { $0.element.contains("##[error]") }
        if !annotated.isEmpty { return annotated.map { ($0.offset + 1, $0.element) } }
        return FeatureText.lines(lines, containing: ["error:", "fatal:", "failed", "exception"])
    }

    static func render(log: String, tail: Int, includeErrors: Bool, grep: String?, maxBytes: Int) -> String {
        let lines = FeatureText.logLines(log) { FeatureText.dropTimestamp($0) ?? $0 }
        return FeatureText.logExcerpt(
            lines: lines,
            byteCount: log.utf8.count,
            errors: includeErrors ? errorLines(lines) : nil,
            grep: grep,
            tail: tail,
            maxBytes: maxBytes
        )
    }
}
