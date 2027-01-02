//
//  TerminalTaskGraphLayout.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

/// Lays out the task graph as the Markdown the terminal renders and Telegram
/// and ACP reuse (they request the plain form and strip what remains), like the
/// macOS app's task card: the header with one badge for the graph's state and
/// the overall completion, the summary of the statuses, the identity of the
/// graph, and one header, closed by the badge of the task's completion, and
/// detail rows per task. A pure function of the graph and its tasks; with
/// `ansiEnabled` the section header, the summary segments, the glyphs, and the
/// badges carry the terminal's colors.
package enum TerminalTaskGraphLayout {
    package static func markdown(
        graph: TaskGraphSnapshot,
        tasks: [TaskRecordView],
        ansiEnabled: Bool = AgentOutput.standardErrorIsTerminal
    ) -> String {
        // The terminal keeps the SGR sequences of the colored form, so the text
        // of a model must not carry its own.
        let modelText: (String) -> String = { ansiEnabled ? withoutSequences($0) : $0 }
        let summary = TaskPresentation.summarySegments(tasks).map { segment in
            segment.role.map {
                summarySegment(
                    segment.text,
                    color: TerminalStyle.Status.color(for: $0),
                    ansiEnabled: ansiEnabled
                )
            } ?? segment.text
        }

        let orange = TerminalStyle.Accent.primary
        let reset = TerminalStyle.reset
        let taskHeader = ansiEnabled ? "\(orange)Tasks:\(reset)" : "Tasks:"
        let state = graph.state.rawValue.uppercased()
        let graphBadge = badge(
            TaskPresentation.overallPercent(of: tasks).map { "\(state) · \($0)%" } ?? state,
            role: TaskPresentation.role(for: graph.state),
            ansiEnabled: ansiEnabled
        )
        var lines = [
            "🫧 \(taskHeader)  \(graphBadge)",
            summary.joined(separator: " "),
            "",
            "**Graph:** `\(modelText(graph.id))` · **revision:** `\(graph.revision)`",
        ]
        if tasks.isEmpty {
            lines.append("No tasks.")
            return lines.joined(separator: "\n") + "\n"
        }

        for view in TaskPresentation.sorted(tasks) {
            let role = TaskPresentation.role(for: view.task.status)
            let marker = summarySegment(
                TaskPresentation.glyph(for: view.task.status),
                color: TerminalStyle.Status.color(for: role),
                ansiEnabled: ansiEnabled
            )
            let percentBadge = badge(
                "\(TaskPresentation.completionPercent(of: view.task))%",
                role: role,
                ansiEnabled: ansiEnabled
            )
            var suffix: [String] = []
            suffix.append("complexity: `\(view.task.complexity)/10`")
            if let agentID = view.task.assigneeAgentID {
                suffix.append(modelText(agentID))
            }
            switch TaskPresentation.blockage(of: view) {
            case let .waitsFor(taskIDs):
                suffix.append("waits: " + taskIDs.map { "`\(modelText($0))`" }.joined(separator: ", "))
            case let .reason(reason):
                suffix.append(modelText(reason))
            case nil:
                break
            }
            let metadata = suffix.joined(separator: " · ")
            let title = modelText(ChatSessionNoticeText.escapedTaskMarkdown(view.task.title))
            lines.append("\(marker) `\(modelText(view.task.id))`  \(title)  \(percentBadge)")
            lines.append(contentsOf: detailLines(metadata, ansiEnabled: ansiEnabled))
        }
        return lines.joined(separator: "\n   ") + "\n\n"
    }

    /// `text` without escape characters, also those written as a numeric entity,
    /// which Markdown would decode.
    private static func withoutSequences(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{1B}", with: " ")
            .replacingOccurrences(of: "&#", with: "&amp;#")
    }

    /// Renders task metadata as indented detail lines under the task's header
    /// line. Long descriptive content wraps to hanging-indent continuation
    /// lines, so verbose reasons stay readable inside the vertical task block.
    /// Returned rows carry only the detail-relative indent: the section join
    /// adds the shared three-space task indent on top of every row.
    private static func detailLines(
        _ metadata: String,
        ansiEnabled: Bool = AgentOutput.standardErrorIsTerminal
    ) -> [String] {
        guard !metadata.isEmpty else {
            return []
        }
        let detailPrefix = summarySegment(
            "· ",
            color: TerminalStyle.Status.inactive,
            ansiEnabled: ansiEnabled
        )
        let wrapWidth = max(40, TerminalTextMetrics.terminalColumnCount() - 20)
        // Word-wrapping (`wrap`) collapses repeated internal spaces past the
        // wrap threshold and leaves single tokens wider than `width` intact.
        // Reflow at visible cell boundaries instead: internal spacing and
        // content are preserved exactly, and over-long tokens are split at the
        // column limit so no detail row exceeds the wrap width.
        return TerminalANSIText.wrapPreservingWhitespace(
            detailPrefix + metadata,
            width: wrapWidth,
            hangingIndent: "    "
        )
            .enumerated()
            .map { index, row in index == 0 ? "  " + row : row }
    }

    /// A badge in its status color, in brackets as the status of a sub-agent.
    /// It follows the text it belongs to instead of the right edge: the
    /// scrollback is not drawn again, so padding would wrap on a resize.
    private static func badge(_ text: String, role: StatusRole, ansiEnabled: Bool) -> String {
        summarySegment(
            "[\(text)]",
            color: TerminalStyle.Status.color(for: role),
            ansiEnabled: ansiEnabled
        )
    }

    static func summarySegment(
        _ text: String,
        color: String,
        ansiEnabled: Bool
    ) -> String {
        ansiEnabled ? "\(color)\(text)\(TerminalStyle.reset)" : text
    }
}
