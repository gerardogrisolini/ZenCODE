import Foundation
import ToolCore

enum GitLabRenderer {
    static func timestamp(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    /// `2026-12-08T17:03:50.123Z` -> `2026-12-08 17:03Z`; other time zones
    /// keep their offset.
    static func short(_ iso: String?) -> String {
        guard let iso, iso.count >= 16, iso.dropFirst(10).first == "T" else { return iso ?? "-" }
        let zone: String
        if iso.hasSuffix("Z") {
            zone = "Z"
        } else if let sign = iso.dropFirst(19).firstIndex(where: { $0 == "+" || $0 == "-" }) {
            zone = String(iso[sign...])
        } else {
            zone = ""
        }
        return "\(iso.prefix(10)) \(iso.dropFirst(11).prefix(5))\(zone)"
    }

    static func date(_ iso: String?) -> Date? {
        guard let iso else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: iso) ?? ISO8601DateFormatter().date(from: iso)
    }

    static func duration(seconds value: Double?) -> String? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        let seconds = Int(value)
        if seconds >= 3600 { return "\(seconds / 3600)h\(seconds % 3600 / 60)m" }
        if seconds >= 60 { return "\(seconds / 60)m\(seconds % 60)s" }
        return "\(seconds)s"
    }

    static func byteCount(_ bytes: Int) -> String {
        if bytes >= 1_048_576 { return String(format: "%.1f MB", Double(bytes) / 1_048_576) }
        if bytes >= 1_024 { return String(format: "%.1f KB", Double(bytes) / 1_024) }
        return "\(bytes) B"
    }

    static func users(_ values: [JSONValue]) -> String {
        values.compactMap { $0.str("username").map { "@\($0)" } }.joined(separator: ", ")
    }

    static func labels(_ value: JSONValue) -> String {
        value.list("labels").compactMap { $0.stringValue ?? $0.str("name") }.joined(separator: ", ")
    }

    static func moreNote(_ more: Bool, page: Int) -> String {
        more ? "\nMore results available: pass page=\(page + 1)." : ""
    }

    static func body(_ text: String?, maxBytes: Int = 4_000) -> String {
        guard let text = text?.nilIfBlank else { return "(empty)" }
        return GitLabText.clip(text, maxBytes: maxBytes)
    }

    // MARK: Projects

    static func projectDetail(_ project: JSONValue, fallback: String) -> String {
        var lines = ["Project: \(project.str("path_with_namespace") ?? fallback) (id \(project.str("id") ?? "?"))"]
        if let description = project.str("description")?.nilIfBlank {
            lines.append("Description: \(GitLabText.oneLine(description, max: 300))")
        }
        var traits = [project.str("visibility") ?? "unknown visibility"]
        if let parent = project.str("forked_from_project", "path_with_namespace") { traits.append("fork of \(parent)") }
        if project.flag("archived") == true { traits.append("archived") }
        lines.append("Visibility: \(traits.joined(separator: ", "))  Default branch: \(project.str("default_branch") ?? "?")")
        lines.append("Stars: \(project.int("star_count") ?? 0)  Forks: \(project.int("forks_count") ?? 0)"
            + (project.int("open_issues_count").map { "  Open issues: \($0)" } ?? ""))
        let topics = project.list("topics").compactMap(\.stringValue).joined(separator: ", ")
        if !topics.isEmpty { lines.append("Topics: \(topics)") }
        var features: [String] = []
        for (key, label) in [("merge_requests_enabled", "merge requests"), ("issues_enabled", "issues"), ("jobs_enabled", "CI/CD")] {
            if let enabled = project.flag(key) { features.append("\(label) \(enabled ? "on" : "off")") }
        }
        if !features.isEmpty { lines.append("Features: \(features.joined(separator: ", "))") }
        if let method = project.str("merge_method") {
            var merge = "Merge method: \(method)"
            if let squash = project.str("squash_option") { merge += "  Squash: \(squash)" }
            if project.flag("only_allow_merge_if_pipeline_succeeds") == true { merge += "  Requires green pipeline" }
            lines.append(merge)
        }
        lines.append("Created: \(short(project.str("created_at")))  Last activity: \(short(project.str("last_activity_at")))")
        let access = [project.int("permissions", "project_access", "access_level"), project.int("permissions", "group_access", "access_level")]
            .compactMap { $0 }.max()
        if let access { lines.append("Your access level: \(accessLevel(access))") }
        if let url = project.str("web_url") { lines.append("URL: \(url)") }
        return lines.joined(separator: "\n")
    }

    static func accessLevel(_ level: Int) -> String {
        switch level {
        case 50...: return "owner (\(level))"
        case 40..<50: return "maintainer (\(level))"
        case 30..<40: return "developer (\(level))"
        case 20..<30: return "reporter (\(level))"
        case 10..<20: return "guest (\(level))"
        default: return "minimal (\(level))"
        }
    }

    // MARK: Merge requests

    static func mergeRequestState(_ mr: JSONValue) -> String {
        let state = mr.str("state") ?? "unknown"
        if state == "opened", mr.flag("draft") == true || mr.flag("work_in_progress") == true { return "draft" }
        return state
    }

    static func mergeRequestLine(_ mr: JSONValue) -> String {
        let labels = labels(mr)
        return "!\(mr.str("iid") ?? "?") [\(mergeRequestState(mr))] \(GitLabText.oneLine(mr.str("title"))) — "
            + "@\(mr.str("author", "username") ?? "unknown"), \(mr.str("source_branch") ?? "?") → \(mr.str("target_branch") ?? "?"), "
            + "updated \(short(mr.str("updated_at")))" + (labels.isEmpty ? "" : " {\(labels)}")
    }

    static func mergeRequestDetail(_ mr: JSONValue) -> String {
        var lines = ["MR !\(mr.str("iid") ?? "?"): \(GitLabText.oneLine(mr.str("title"), max: 200))"]
        var state = "State: \(mergeRequestState(mr))"
        if let mergedAt = mr.str("merged_at") {
            state += " at \(short(mergedAt))" + (mr.str("merged_by", "username") ?? mr.str("merge_user", "username")).map { " by @\($0)" }.orEmpty
        } else if let closedAt = mr.str("closed_at") {
            state += " at \(short(closedAt))" + mr.str("closed_by", "username").map { " by @\($0)" }.orEmpty
        }
        lines.append(state)
        lines.append("Author: @\(mr.str("author", "username") ?? "unknown")  Branch: \(mr.str("source_branch") ?? "?") → \(mr.str("target_branch") ?? "?")"
            + (mr.int("source_project_id") != mr.int("target_project_id") ? " (from fork, project id \(mr.str("source_project_id") ?? "?"))" : ""))
        lines.append("Head SHA: \(mr.str("sha") ?? mr.str("diff_refs", "head_sha") ?? "?")")
        var merge = "Merge status: \(mr.str("detailed_merge_status") ?? mr.str("merge_status") ?? "unknown")"
        merge += "  Conflicts: \(mr.flag("has_conflicts").map { $0 ? "yes" : "no" } ?? "unknown")"
        if let resolved = mr.flag("blocking_discussions_resolved") { merge += "  Discussions resolved: \(resolved ? "yes" : "no")" }
        lines.append(merge)
        var options: [String] = []
        if mr.flag("merge_when_pipeline_succeeds") == true { options.append("auto-merge set") }
        if mr.flag("squash") == true { options.append("squash on merge") }
        if mr.flag("force_remove_source_branch") == true || mr.flag("should_remove_source_branch") == true {
            options.append("removes source branch")
        }
        if mr.flag("user", "can_merge") == true { options.append("you can merge") }
        if !options.isEmpty { lines.append("Options: \(options.joined(separator: ", "))") }
        if let changes = mr.str("changes_count") {
            lines.append("Changes: \(changes) files, \(mr.int("user_notes_count") ?? 0) comments")
        }
        let labels = labels(mr)
        if !labels.isEmpty { lines.append("Labels: \(labels)") }
        let assignees = users(mr.list("assignees"))
        if !assignees.isEmpty { lines.append("Assignees: \(assignees)") }
        let reviewers = users(mr.list("reviewers"))
        if !reviewers.isEmpty { lines.append("Reviewers: \(reviewers)") }
        if let milestone = mr.str("milestone", "title") { lines.append("Milestone: \(milestone)") }
        lines.append("Created: \(short(mr.str("created_at")))  Updated: \(short(mr.str("updated_at")))")
        if let url = mr.str("web_url") { lines.append("URL: \(url)") }
        return lines.joined(separator: "\n")
    }

    static func approvalsSummary(_ approvals: JSONValue) -> String {
        let approvers = approvals.list("approved_by").compactMap { $0.str("user", "username").map { "@\($0)" } }
        var line = "Approvals: " + (approvals.flag("approved") == true ? "approved" : "not approved")
        if let required = approvals.int("approvals_required") {
            line += ", \(approvers.count) given, \(required) required"
            if let left = approvals.int("approvals_left") { line += ", \(left) left" }
        } else {
            line += ", \(approvers.count) given"
        }
        if !approvers.isEmpty { line += " — by \(approvers.joined(separator: ", "))" }
        if approvals.flag("user_has_approved") == true { line += " (you approved)" }
        return line
    }

    static func headPipelineSummary(_ pipeline: JSONValue?) -> String {
        guard let pipeline, pipeline.objectValue != nil else { return "Head pipeline: none" }
        return "Head pipeline: \(pipelineLine(pipeline))"
    }

    static func diffFileLine(_ file: JSONValue) -> String {
        let mark: String
        if file.flag("new_file") == true {
            mark = "A"
        } else if file.flag("deleted_file") == true {
            mark = "D"
        } else if file.flag("renamed_file") == true {
            mark = "R"
        } else {
            mark = "M"
        }
        let newPath = file.str("new_path") ?? "?"
        var line = "\(mark) \(newPath)"
        if let oldPath = file.str("old_path"), oldPath != newPath { line += " ← \(oldPath)" }
        if file.flag("too_large") == true || file.flag("collapsed") == true { line += " (diff too large, omitted by GitLab)" }
        return line
    }

    // MARK: Issues

    static func issueLine(_ issue: JSONValue) -> String {
        let labels = labels(issue)
        return "#\(issue.str("iid") ?? "?") [\(issue.str("state") ?? "?")] \(GitLabText.oneLine(issue.str("title"))) — "
            + "@\(issue.str("author", "username") ?? "unknown"), \(issue.int("user_notes_count") ?? 0) comments, "
            + "updated \(short(issue.str("updated_at")))" + (labels.isEmpty ? "" : " {\(labels)}")
    }

    static func issueDetail(_ issue: JSONValue) -> String {
        var lines = ["Issue #\(issue.str("iid") ?? "?"): \(GitLabText.oneLine(issue.str("title"), max: 200))"]
        var state = "State: \(issue.str("state") ?? "?")"
        if let closedAt = issue.str("closed_at") {
            state += " at \(short(closedAt))" + issue.str("closed_by", "username").map { " by @\($0)" }.orEmpty
        }
        if issue.flag("confidential") == true { state += "  (confidential)" }
        lines.append(state)
        lines.append("Author: @\(issue.str("author", "username") ?? "unknown")  Comments: \(issue.int("user_notes_count") ?? 0)"
            + (issue.str("issue_type").map { "  Type: \($0)" } ?? ""))
        let labels = labels(issue)
        if !labels.isEmpty { lines.append("Labels: \(labels)") }
        let assignees = users(issue.list("assignees"))
        if !assignees.isEmpty { lines.append("Assignees: \(assignees)") }
        if let milestone = issue.str("milestone", "title") { lines.append("Milestone: \(milestone)") }
        if let due = issue.str("due_date") { lines.append("Due: \(due)") }
        lines.append("Created: \(short(issue.str("created_at")))  Updated: \(short(issue.str("updated_at")))")
        if let url = issue.str("web_url") { lines.append("URL: \(url)") }
        return lines.joined(separator: "\n")
    }

    static func noteBlock(_ note: JSONValue, maxBytes: Int = 1_500) -> String {
        var header = "— @\(note.str("author", "username") ?? "unknown") at \(short(note.str("created_at"))) (note id \(note.str("id") ?? "?"))"
        if let path = note.str("position", "new_path") ?? note.str("position", "old_path") {
            let line = note.str("position", "new_line") ?? note.str("position", "old_line")
            header += " on \(path)" + (line.map { ":\($0)" } ?? "")
        }
        if note.flag("resolvable") == true { header += note.flag("resolved") == true ? " [resolved]" : " [unresolved]" }
        return header + ":\n" + body(note.str("body"), maxBytes: maxBytes)
    }

    // MARK: CI/CD

    static let failingStatuses: Set<String> = ["failed", "canceled", "canceling"]

    static func pipelineLine(_ pipeline: JSONValue) -> String {
        var line = "pipeline \(pipeline.str("id") ?? "?") [\(pipeline.str("status") ?? "unknown")] "
            + "\(pipeline.str("ref") ?? "?"), \(pipeline.str("source") ?? "?"), \((pipeline.str("sha") ?? "").prefix(8))"
        if let created = pipeline.str("created_at") { line += ", \(short(created))" }
        if let name = pipeline.str("name")?.nilIfBlank { line += " — \(GitLabText.oneLine(name, max: 90))" }
        return line
    }

    static func pipelineDetail(_ pipeline: JSONValue) -> String {
        var lines = ["Pipeline \(pipeline.str("id") ?? "?")" + (pipeline.str("iid").map { " (#\($0))" } ?? "")
            + (pipeline.str("name")?.nilIfBlank.map { ": \(GitLabText.oneLine($0, max: 160))" } ?? "")]
        lines.append("Status: \(pipeline.str("status") ?? "unknown")"
            + (pipeline.str("detailed_status", "label").map { " (\($0))" } ?? ""))
        lines.append("Ref: \(pipeline.str("ref") ?? "?")\(pipeline.flag("tag") == true ? " (tag)" : "")  "
            + "Source: \(pipeline.str("source") ?? "?")  SHA: \(pipeline.str("sha") ?? "?")")
        lines.append("Triggered by: @\(pipeline.str("user", "username") ?? "unknown")")
        var timing = "Created: \(short(pipeline.str("created_at")))  Updated: \(short(pipeline.str("updated_at")))"
        if let elapsed = duration(seconds: pipeline.at("duration")?.doubleNumber) { timing += "  Duration: \(elapsed)" }
        if let coverage = pipeline.str("coverage") { timing += "  Coverage: \(coverage)%" }
        lines.append(timing)
        if let errors = pipeline.str("yaml_errors")?.nilIfBlank { lines.append("YAML errors: \(GitLabText.oneLine(errors, max: 400))") }
        if let url = pipeline.str("web_url") { lines.append("URL: \(url)") }
        return lines.joined(separator: "\n")
    }

    static func jobLine(_ job: JSONValue) -> String {
        var line = "job \(job.str("id") ?? "?") [\(job.str("status") ?? "unknown")] \(job.str("stage") ?? "?") / \(job.str("name") ?? "?")"
        if let elapsed = duration(seconds: job.at("duration")?.doubleNumber) { line += " (\(elapsed))" }
        if let reason = job.str("failure_reason")?.nilIfBlank { line += " — failure: \(reason)" }
        if job.flag("allow_failure") == true { line += " (allowed to fail)" }
        return line
    }

    /// Pipeline jobs: status counts, then every job by stage, failed ones last
    /// in a dedicated list.
    static func jobsSummary(_ jobs: [JSONValue]) -> String {
        guard !jobs.isEmpty else { return "Jobs: none" }
        var counts: [String: Int] = [:]
        for job in jobs { counts[job.str("status") ?? "unknown", default: 0] += 1 }
        let summary = counts.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", ")
        var lines = ["Jobs: \(jobs.count) total — \(summary)"]
        let ordered = jobs.sorted { ($0.int("id") ?? 0) < ($1.int("id") ?? 0) }
        for job in ordered.prefix(120) { lines.append("  " + jobLine(job)) }
        if ordered.count > 120 { lines.append("  (+\(ordered.count - 120) more)") }
        let failed = ordered.filter { $0.str("status") == "failed" }
        if failed.isEmpty {
            lines.append("Failed jobs: none")
        } else {
            lines.append("Failed jobs (read them with gitlab.jobLogs):")
            for job in failed.prefix(40) { lines.append("  ✗ " + jobLine(job)) }
        }
        return lines.joined(separator: "\n")
    }

    static func jobDetail(_ job: JSONValue) -> String {
        var lines = ["Job \(job.str("id") ?? "?"): \(job.str("stage") ?? "?") / \(job.str("name") ?? "?")"]
        lines.append("Status: \(job.str("status") ?? "unknown")"
            + (job.str("failure_reason")?.nilIfBlank.map { " (failure: \($0))" } ?? "")
            + "  Ref: \(job.str("ref") ?? "?")  Pipeline: \(job.str("pipeline", "id") ?? "?")")
        if let url = job.str("web_url") { lines.append("URL: \(url)") }
        return lines.joined(separator: "\n")
    }

    // MARK: Releases

    static func releaseLine(_ release: JSONValue) -> String {
        var line = "\(release.str("tag_name") ?? "?") — \(GitLabText.oneLine(release.str("name"), max: 100))"
        line += ", released \(short(release.str("released_at")))"
        if release.flag("upcoming_release") == true { line += " (upcoming)" }
        if let author = release.str("author", "username") { line += ", @\(author)" }
        return line
    }

    static func releaseDetail(_ release: JSONValue, bodyBytes: Int = 6_000) -> String {
        var lines = ["Release \(release.str("tag_name") ?? "?"): \(GitLabText.oneLine(release.str("name"), max: 200))"]
        lines.append("Released: \(short(release.str("released_at")))  Created: \(short(release.str("created_at")))"
            + (release.flag("upcoming_release") == true ? "  (upcoming)" : ""))
        if let author = release.str("author", "username") { lines.append("Author: @\(author)") }
        if let sha = release.str("commit", "id") { lines.append("Commit: \(sha)") }
        let milestones = release.list("milestones").compactMap { $0.str("title") }.joined(separator: ", ")
        if !milestones.isEmpty { lines.append("Milestones: \(milestones)") }
        let links = release.list("assets", "links")
        if !links.isEmpty {
            lines.append("Asset links:")
            for link in links.prefix(40) {
                lines.append("  \(link.str("name") ?? "?") [\(link.str("link_type") ?? "other")] \(link.str("url") ?? "") (link id \(link.str("id") ?? "?"))")
            }
        }
        let sources = release.list("assets", "sources").compactMap { $0.str("format") }.joined(separator: ", ")
        if !sources.isEmpty { lines.append("Source archives: \(sources)") }
        if let url = release.str("_links", "self") { lines.append("URL: \(url)") }
        lines.append("Notes:\n\(body(release.str("description"), maxBytes: bodyBytes))")
        return lines.joined(separator: "\n")
    }
}

extension Optional where Wrapped == String {
    var orEmpty: String { self ?? "" }
}

extension JSONValue {
    /// A JSON number, or a numeric string, as Double.
    var doubleNumber: Double? {
        if case let .number(value) = self { return value }
        if case let .string(value) = self { return Double(value) }
        return nil
    }
}

/// Reduces a CI job trace to its error lines, optional matches, and tail.
enum GitLabLogDigest {
    /// Removes ANSI escape sequences and GitLab section markers.
    static func clean(_ log: String) -> String {
        var output = String.UnicodeScalarView()
        var iterator = log.unicodeScalars.makeIterator()
        while let scalar = iterator.next() {
            guard scalar == "\u{1B}" else {
                output.append(scalar)
                continue
            }
            guard let next = iterator.next() else { break }
            guard next == "[" else { continue }
            // CSI: parameters end with a byte in 0x40...0x7E.
            while let parameter = iterator.next() {
                if (0x40...0x7E).contains(parameter.value) { break }
            }
        }
        return String(output)
    }

    static func stripPrefix(_ line: Substring) -> Substring {
        var line = line
        // section_start:1700000000:name / section_end:1700000000:name
        while line.hasPrefix("section_start:") || line.hasPrefix("section_end:") {
            let parts = line.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { break }
            let rest = parts[2]
            let name = rest.prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == "." || $0 == "[" || $0 == "]" || $0 == "=" || $0 == "," }
            line = rest[name.endIndex...]
        }
        // 2026-12-08T17:03:50.123456Z 00O message (timestamped traces)
        let utf8 = line.utf8
        guard utf8.count > 20 else { return line }
        let fifth = utf8[utf8.index(utf8.startIndex, offsetBy: 4)]
        let eleventh = utf8[utf8.index(utf8.startIndex, offsetBy: 10)]
        guard fifth == UInt8(ascii: "-"), eleventh == UInt8(ascii: "T"),
              let space = line.firstIndex(of: " "),
              line.distance(from: line.startIndex, to: space) <= 34,
              line[line.index(before: space)] == "Z" else {
            return line
        }
        var rest = line[line.index(after: space)...]
        // Stream marker: two hex digits, O or E, optional "+", then a space.
        let marker = rest.prefix(5)
        if marker.count >= 4, marker.prefix(2).allSatisfy(\.isHexDigit),
           let kind = marker.dropFirst(2).first, kind == "O" || kind == "E" {
            let afterKind = rest.dropFirst(3)
            if afterKind.hasPrefix("+") {
                rest = afterKind.dropFirst()
            } else if afterKind.hasPrefix(" ") {
                rest = afterKind.dropFirst()
            }
        }
        return rest
    }

    static func lines(of log: String) -> [Substring] {
        var text = Substring(clean(log))
        if text.hasPrefix("\u{FEFF}") { text = text.dropFirst() }
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(stripPrefix)
        while let last = lines.last, last.isEmpty { lines.removeLast() }
        return lines
    }

    static func errorLines(_ lines: [Substring]) -> [(number: Int, text: Substring)] {
        let markers = ["error:", "error ", "fatal:", "failed", "exception", "panic:", "traceback"]
        return lines.enumerated().filter { entry in
            let lowered = entry.element.lowercased()
            return markers.contains(where: lowered.contains)
        }.map { ($0.offset + 1, $0.element) }
    }

    static func render(
        log: String,
        tail: Int,
        includeErrors: Bool,
        grep: String?,
        maxBytes: Int
    ) -> String {
        let lines = lines(of: log)
        var sections: [String] = ["Log: \(lines.count) lines, \(log.utf8.count) bytes."]
        let budget = max(maxBytes, 1_000)
        var used = 0

        func numbered(_ entries: [(number: Int, text: Substring)], cap: Int) -> String {
            entries.suffix(cap).map { "\($0.number): \(GitLabText.oneLine(String($0.text), max: 400))" }
                .joined(separator: "\n")
        }

        if includeErrors {
            let errors = errorLines(lines)
            if errors.isEmpty {
                sections.append("Error lines: none found.")
            } else {
                let text = GitLabText.clip(numbered(errors, cap: 60), maxBytes: budget / 3, keep: .tail)
                used += text.utf8.count
                sections.append("Error lines (\(errors.count) found, last \(min(errors.count, 60)) shown):\n\(text)")
            }
        }
        if let grep = grep?.nilIfBlank {
            let needle = grep.lowercased()
            let matches = lines.enumerated().filter { $0.element.lowercased().contains(needle) }
                .map { (number: $0.offset + 1, text: $0.element) }
            if matches.isEmpty {
                sections.append("Lines matching \"\(grep)\": none.")
            } else {
                let text = GitLabText.clip(numbered(matches, cap: 80), maxBytes: budget / 3, keep: .tail)
                used += text.utf8.count
                sections.append("Lines matching \"\(grep)\" (\(matches.count) found, last \(min(matches.count, 80)) shown):\n\(text)")
            }
        }
        if tail > 0 {
            let shown = lines.suffix(tail)
            let text = GitLabText.clip(shown.joined(separator: "\n"), maxBytes: max(budget - used, 500), keep: .tail)
            sections.append("Last \(shown.count) lines:\n\(text)")
        }
        return sections.joined(separator: "\n\n")
    }
}
