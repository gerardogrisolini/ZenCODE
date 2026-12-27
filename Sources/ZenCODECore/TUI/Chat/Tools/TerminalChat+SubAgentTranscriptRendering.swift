//
//  TerminalChat+SubAgentTranscriptRendering.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 06/11/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension TerminalChat {
    /// One conversation entry of a sub-agent transcript, as the detail view
    /// renders it. A tool call is a single entry for its whole lifecycle.
    private enum SubAgentTranscriptEntry: Equatable {
        case prompt(String)
        case thought(String)
        case assistantText(String)
        case toolCall(DirectAgentToolCall, result: DirectAgentToolResult?, elapsed: Duration?)
    }

    /// Renders the conversation of one sub-agent (``ChatSubAgentTranscript/kinds``,
    /// oldest first) as the physical rows of the sub-agent detail view, with
    /// the rendering of the main chat (``TerminalTranscriptRendering``) on a
    /// panel `width` columns wide (``TerminalTranscriptSurface/panel(width:)``):
    ///
    /// - a prompt as the submitted-prompt band (`> ` on its first row, two
    ///   spaces on the next ones), padded with the band background to `width`,
    ///   after the rule between two turns when an earlier prompt has rows;
    /// - a reasoning block as the thinking title followed by its Markdown in
    ///   the thinking style (``TerminalPanelTextBlock``);
    /// - an assistant block as its Markdown opened by the 💬 mark
    ///   (``TerminalPanelTextBlock``), without the line feeds around it, as
    ///   the main chat replays a restored response;
    /// - a tool call as its canonical compact rows, once: the row stays where
    ///   the call started and shows its result once it completed (as the
    ///   ZenApp sub-agent tab merges them). A completed call shows its elapsed
    ///   time from `toolDurations` (``ChatSubAgentTranscript/toolDurations``,
    ///   by call id) as the main chat does; a running call, or one without a
    ///   duration, shows none. Tools without a terminal representation
    ///   (``ToolRenderingPolicy/shouldSuppressToolRendering(for:)``) have no row.
    ///
    /// A reasoning or assistant block without visible text has no row, as in
    /// the main chat. File artifacts, notices, workflow notices, and turn
    /// phases are not part of the conversation and have no row. One blank row
    /// separates two rendered entries.
    ///
    /// No row exceeds `width` visible columns. With `standardErrorIsTerminal`
    /// every row is styled on its own: it re-opens the SGR style still active
    /// from the row before and resets a style it leaves open, so a caller can
    /// write each row independently. Without it the rows are plain text.
    ///
    /// A caller that renders the same transcript again as it grows keeps a
    /// ``SubAgentTranscriptRowCache`` instead.
    nonisolated static func renderSubAgentTranscriptRows(
        _ kinds: [ChatTurnEntry.Kind],
        toolDurations: [String: Duration] = [:],
        width: Int,
        standardErrorIsTerminal: Bool
    ) -> [String] {
        var cache = SubAgentTranscriptRowCache()
        return cache.rows(
            for: kinds,
            toolDurations: toolDurations,
            width: width,
            standardErrorIsTerminal: standardErrorIsTerminal
        )
    }

    /// The rows of a transcript kept entry by entry, so that rendering it
    /// again at the same width formats only the entries that are new or
    /// changed (a tool call that completed, a duration that arrived).
    struct SubAgentTranscriptRowCache {
        private var width = 0
        private var standardErrorIsTerminal = false
        /// The entries of the last transcript, by position, each with its own
        /// rows: without the rule and the blank row before it, which depend on
        /// the entries around it.
        private var renderedEntries: [(entry: SubAgentTranscriptEntry, rows: [String])] = []

        /// The rows of ``TerminalChat/renderSubAgentTranscriptRows(_:toolDurations:width:standardErrorIsTerminal:)``.
        mutating func rows(
            for kinds: [ChatTurnEntry.Kind],
            toolDurations: [String: Duration],
            width: Int,
            standardErrorIsTerminal: Bool
        ) -> [String] {
            let width = max(1, width)
            if width != self.width || standardErrorIsTerminal != self.standardErrorIsTerminal {
                self.width = width
                self.standardErrorIsTerminal = standardErrorIsTerminal
                renderedEntries = []
            }
            let previousEntries = renderedEntries
            renderedEntries = []

            var rows: [String] = []
            var hasRenderedPrompt = false
            for (index, entry) in subAgentTranscriptEntries(kinds, toolDurations: toolDurations).enumerated() {
                let entryRows = index < previousEntries.count && previousEntries[index].entry == entry
                    ? previousEntries[index].rows
                    : subAgentTranscriptRows(
                        for: entry,
                        width: width,
                        standardErrorIsTerminal: standardErrorIsTerminal
                    )
                renderedEntries.append((entry, entryRows))
                guard !entryRows.isEmpty else { continue }
                if !rows.isEmpty {
                    rows.append("")
                }
                if case .prompt = entry {
                    // Every prompt after the first opens a new turn, as in the
                    // main chat.
                    if hasRenderedPrompt {
                        rows.append(
                            TerminalTranscriptRendering.turnRule(
                                width: width,
                                isStyled: standardErrorIsTerminal
                            )
                        )
                    }
                    hasRenderedPrompt = true
                }
                rows += entryRows
            }
            return rows
        }
    }

    /// The rows heading the sub-agent detail view: the status header (status
    /// marker, name, and badge) and the metadata of the full overview entry
    /// (id, agent, task and attempt, model with its token counters),
    /// then the latest error. Neither the activity nor the final response is
    /// included, nor any blank row around them. No row exceeds `width` visible
    /// columns.
    nonisolated static func subAgentDetailHeaderRows(
        _ snapshot: DirectSubAgentRuntime.AgentSnapshot,
        modelTitleResolver: (String) -> String,
        width: Int
    ) -> [String] {
        subAgentRowsTruncated(
            TerminalSubAgentOverviewLayout.overviewRows(
                TerminalSubAgentOverviewLayout.entryLines(
                    snapshot,
                    modelTitleResolver: modelTitleResolver,
                    toolPresentation: nil,
                    density: .full,
                    includesActivity: false
                ),
                columns: width,
                includesTitle: false
            ),
            to: width
        )
    }

    /// The overview rows never narrow below the section's minimum content
    /// width; a narrower detail view cuts them at `width`.
    private nonisolated static func subAgentRowsTruncated(
        _ rows: [String],
        to width: Int
    ) -> [String] {
        let width = max(1, width)
        return rows.map { TerminalANSIText.truncate($0, to: width) }
    }

    /// The conversation entries of `kinds`, oldest first. A completed tool
    /// call fills the entry of its start (by ID, the latest one still open;
    /// without ID, the oldest one still open), with its duration in
    /// `toolDurations` when it has an ID; a completion without a start is an
    /// entry of its own. Calls of suppressed tools are dropped.
    private nonisolated static func subAgentTranscriptEntries(
        _ kinds: [ChatTurnEntry.Kind],
        toolDurations: [String: Duration]
    ) -> [SubAgentTranscriptEntry] {
        var entries: [SubAgentTranscriptEntry] = []
        var openCalls: [String: Int] = [:]
        var openCallsWithoutID: [Int] = []
        for kind in kinds {
            switch kind {
            case let .userPrompt(text, _, _):
                entries.append(.prompt(text))
            case let .thought(text):
                entries.append(.thought(text))
            case let .assistantText(text):
                entries.append(.assistantText(text))
            case let .toolCallStarted(call):
                guard !ToolRenderingPolicy.shouldSuppressToolRendering(for: call.name) else { continue }
                if call.id.isEmpty {
                    openCallsWithoutID.append(entries.count)
                } else {
                    openCalls[call.id] = entries.count
                }
                entries.append(.toolCall(call, result: nil, elapsed: nil))
            case let .toolCallCompleted(call, result):
                guard !ToolRenderingPolicy.shouldSuppressToolRendering(for: call.name) else { continue }
                let startIndex: Int?
                if call.id.isEmpty {
                    startIndex = openCallsWithoutID.isEmpty ? nil : openCallsWithoutID.removeFirst()
                } else {
                    startIndex = openCalls.removeValue(forKey: call.id)
                }
                let elapsed = call.id.isEmpty ? nil : toolDurations[call.id]
                if let startIndex {
                    entries[startIndex] = .toolCall(call, result: result, elapsed: elapsed)
                } else {
                    entries.append(.toolCall(call, result: result, elapsed: elapsed))
                }
            case .fileArtifacts, .notice, .workflowNotice, .contextCompaction, .turnPhase:
                continue
            }
        }
        return entries
    }

    /// The physical rows of one entry, bounded by `width`; empty when the
    /// entry renders nothing visible.
    private nonisolated static func subAgentTranscriptRows(
        for entry: SubAgentTranscriptEntry,
        width: Int,
        standardErrorIsTerminal: Bool
    ) -> [String] {
        switch entry {
        case let .prompt(text):
            // The band is padded inside its background rather than extended
            // with an erase to the end of the line, which would paint past
            // `width` over whatever the caller draws beside the rows.
            return subAgentTranscriptPromptRows(
                text,
                width: width,
                standardErrorIsTerminal: standardErrorIsTerminal
            )
        case let .thought(text):
            var block = TerminalPanelTextBlock(
                .thought,
                width: width,
                standardErrorIsTerminal: standardErrorIsTerminal
            )
            block.append(text)
            return block.finishedRows()
        case let .assistantText(text):
            // As the main chat replays a restored response: without the line
            // feeds around it.
            var block = TerminalPanelTextBlock(
                .assistant,
                width: width,
                standardErrorIsTerminal: standardErrorIsTerminal
            )
            block.append(text.trimmingCharacters(in: .newlines))
            return block.finishedRows()
        case let .toolCall(call, result, elapsed):
            var rows = TerminalPanelRowAccumulator(width: width, isStyled: standardErrorIsTerminal)
            let toolRows = subAgentTranscriptToolRows(
                call,
                result: result,
                elapsed: elapsed,
                width: width,
                standardErrorIsTerminal: standardErrorIsTerminal
            )
            for row in toolRows {
                rows.appendRow(row)
            }
            return rows.finishedRows()
        }
    }

    /// Renders `markdown` as the physical rows of a detail panel `width`
    /// columns wide: the chat's Markdown formatter at `width`, without
    /// hyperlinks, then the blank rows that open or close it dropped. The
    /// `/artifacts` panel draws the diff of a file with it.
    ///
    /// No row exceeds `width` visible columns. With `standardErrorIsTerminal`
    /// every row is styled on its own; without it the rows are plain text.
    nonisolated static func detailPanelMarkdownRows(
        _ markdown: String,
        width: Int,
        standardErrorIsTerminal: Bool
    ) -> [String] {
        let width = max(1, width)
        var formatter = TerminalMarkdownStreamFormatter(
            isEnabled: standardErrorIsTerminal,
            renderWidth: width,
            removesUnbalancedStrongMarkers: true
        )
        var rows = TerminalPanelRowAccumulator(width: width, isStyled: standardErrorIsTerminal)
        rows.append(formatter.consume(markdown) + formatter.finish())
        return rows.finishedRows()
    }

    /// The submitted-prompt band of the main chat
    /// (``TerminalTranscriptRendering/promptLines(_:)``), wrapped at `width`
    /// with continuation rows aligned after `> `. On a terminal each physical
    /// row is padded to `width` inside the band background, then reset.
    private nonisolated static func subAgentTranscriptPromptRows(
        _ text: String,
        width: Int,
        standardErrorIsTerminal: Bool
    ) -> [String] {
        let rows = TerminalTranscriptRendering.promptLines(text).flatMap { line in
            TerminalANSIText.wrapPreservingWhitespace(
                line,
                width: width,
                hangingIndent: TerminalTranscriptRendering.promptContinuationIndent
            )
        }
        guard standardErrorIsTerminal else {
            return rows
        }
        return rows.map { row in
            TerminalTranscriptRendering.promptBandRow(
                row,
                fill: String(repeating: " ", count: max(0, width - TerminalANSIText.visibleWidth(row)))
            )
        }
    }

    /// The canonical compact rows of a tool call, as the full sub-agent
    /// overview renders them (``TerminalSubAgentOverviewLayout``),
    /// with the completion detail of the result as the main chat makes it:
    /// the elapsed time the tool executor measured, as the transcript's
    /// durations keep it (`elapsed`, `nil` when it has none), then the exit
    /// code of a failed process.
    private nonisolated static func subAgentTranscriptToolRows(
        _ call: DirectAgentToolCall,
        result: DirectAgentToolResult?,
        elapsed: Duration?,
        width: Int,
        standardErrorIsTerminal: Bool
    ) -> [String] {
        let rows = toolPresentationRows(
            for: call,
            result: result,
            statusDetail: result.flatMap {
                ToolRenderingPolicy.completionDetail(for: call, result: $0, elapsed: elapsed)
            },
            contentInsetWidth: 0,
            // The canonical renderer reserves its own final safety column.
            columnWidth: width + 1
        )
        let reset = TerminalStyle.reset
        let compactRows = rows.compactRows.enumerated().map { index, row in
            standardErrorIsTerminal
                ? "\(renderCompactToolLine(row.plainText, isTitle: index == 0))\(reset)"
                : row.plainText
        }
        let codeLanguage = ToolLanguageHint.hint(for: call)
        let detailRows = rows.detailRows.map { row in
            standardErrorIsTerminal
                ? renderDetailedToolRow(
                    row,
                    codeLanguage: codeLanguage,
                    contentWidth: rows.detailContentWidth
                ) + reset
                : row.plainText
        }
        return compactRows + detailRows
    }
}
