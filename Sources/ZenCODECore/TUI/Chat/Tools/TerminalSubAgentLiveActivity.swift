//
//  TerminalSubAgentLiveActivity.swift
//  ZenCODE
//
//  What the `/subagent` detail draws after the transcript of an agent in
//  progress: the reasoning and the message it is writing.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// The rows of one text of the agent that grows between two frames. Only the
/// text added since the last frame is formatted; a text that does not continue
/// the last one starts a new block.
struct TerminalSubAgentLiveText {
    private let kind: TerminalTranscriptTextBlock.Kind
    private let width: Int
    private let standardErrorIsTerminal: Bool
    private var block: TerminalPanelTextBlock
    /// The text ``block`` was fed so far.
    private var consumed = ""
    /// The rows of ``consumed``.
    private var rows: [String] = []

    init(_ kind: TerminalTranscriptTextBlock.Kind, width: Int, standardErrorIsTerminal: Bool) {
        self.kind = kind
        self.width = width
        self.standardErrorIsTerminal = standardErrorIsTerminal
        block = TerminalPanelTextBlock(kind, width: width, standardErrorIsTerminal: standardErrorIsTerminal)
    }

    /// The rows of `text`, the whole text as it arrived so far; none without
    /// visible text. A trailing CR waits for the character after it, which can
    /// be the LF of a CRLF.
    mutating func rows(for text: String) -> [String] {
        if !continuesConsumed(text) {
            self = Self(kind, width: width, standardErrorIsTerminal: standardErrorIsTerminal)
        }
        var delta = Substring(text.utf8.dropFirst(consumed.utf8.count))
        if delta.last == "\r" {
            delta.removeLast()
        }
        guard !delta.isEmpty else { return rows }
        consumed = String(text[..<delta.endIndex])
        block.append(String(delta))
        rows = block.finishedRows()
        return rows
    }

    /// Whether `text` is ``consumed`` followed by more text, or by nothing.
    /// It is not when the new text completes the last character consumed (a
    /// combining mark, a joiner): that character was already laid out alone.
    private func continuesConsumed(_ text: String) -> Bool {
        guard text.utf8.starts(with: consumed.utf8) else { return false }
        let end = text.utf8.index(text.startIndex, offsetBy: consumed.utf8.count)
        return String.Index(end, within: text) != nil
    }
}

/// The live activity shown after the transcript of a sub-agent in progress.
/// The controller of the detail keeps it from one frame to the next, so the
/// text that grows is formatted once (``TerminalSubAgentLiveText``).
struct TerminalSubAgentLiveActivity {
    private var width: Int
    private var standardErrorIsTerminal: Bool
    private var thought: TerminalSubAgentLiveText
    private var message: TerminalSubAgentLiveText

    init(width: Int = 1, standardErrorIsTerminal: Bool = false) {
        self.width = width
        self.standardErrorIsTerminal = standardErrorIsTerminal
        thought = TerminalSubAgentLiveText(
            .thought,
            width: width,
            standardErrorIsTerminal: standardErrorIsTerminal
        )
        message = TerminalSubAgentLiveText(
            .assistant,
            width: width,
            standardErrorIsTerminal: standardErrorIsTerminal
        )
    }

    /// The rows of `snapshot`, drawn after the transcript `kinds`:
    ///
    /// - no row when the agent is not pending, or while it runs a tool
    ///   (``DirectSubAgentRuntime/AgentSnapshot/currentToolIsRunning``): the
    ///   transcript already has the row of that call. The runtime keeps the
    ///   name of a completed call until the next model state, so the name
    ///   alone does not mean a running tool. A tool without a terminal
    ///   representation (``ToolRenderingPolicy/shouldSuppressToolRendering(for:)``, as
    ///   `agent.message`) does not count as a running tool either;
    /// - no row when the transcript already has the message in progress: the
    ///   backend records it before the snapshot drops it
    ///   (``recordedTexts(in:thought:message:)``);
    /// - otherwise the rows the transcript draws for a reasoning block, with
    ///   the whole reasoning of the phase while the agent reasons
    ///   (``DirectSubAgentRuntime/AgentSnapshot/currentThought``), unless the
    ///   transcript has it, then those of a response with the message as it
    ///   arrived so far (``DirectSubAgentRuntime/AgentSnapshot/currentMessage``).
    ///   Each has rows only with visible text, and one blank row separates
    ///   them;
    /// - with neither, a single row with the thinking title alone
    ///   (``TerminalTranscriptRendering/thinkingTitle``).
    ///
    /// No row exceeds `width` visible columns. With `standardErrorIsTerminal`
    /// every row is styled on its own, as in
    /// ``TerminalChat/renderSubAgentTranscriptRows(_:toolDurations:width:standardErrorIsTerminal:)``;
    /// without it the rows are plain text.
    mutating func rows(
        for snapshot: DirectSubAgentRuntime.AgentSnapshot,
        after kinds: [ChatTurnEntry.Kind],
        width: Int,
        standardErrorIsTerminal: Bool
    ) -> [String] {
        guard snapshot.pending else { return [] }
        if snapshot.currentToolIsRunning,
           let toolName = snapshot.currentToolName?.nilIfBlank,
           !ToolRenderingPolicy.shouldSuppressToolRendering(for: toolName) {
            return []
        }
        let width = max(1, width)
        if width != self.width || standardErrorIsTerminal != self.standardErrorIsTerminal {
            self = Self(width: width, standardErrorIsTerminal: standardErrorIsTerminal)
        }
        let currentThought = snapshot.currentActivityKind == .thinking ? snapshot.currentThought : nil
        let recorded = Self.recordedTexts(
            in: kinds,
            thought: currentThought,
            message: snapshot.currentMessage
        )
        guard !recorded.message else { return [] }

        var rows = recorded.thought ? [] : thought.rows(for: currentThought ?? "")
        let messageRows = message.rows(for: snapshot.currentMessage ?? "")
        if !rows.isEmpty, !messageRows.isEmpty {
            rows.append("")
        }
        rows += messageRows
        guard !rows.isEmpty else {
            return [
                TerminalANSIText.truncate(
                    TerminalTranscriptRendering.thinkingTitle(isStyled: standardErrorIsTerminal),
                    to: width
                )
            ]
        }
        // The rows fit `width` unless one glyph is wider than the view itself
        // (a view of one column); only such a row is cut.
        guard width == 1 else { return rows }
        return rows.map { row in
            TerminalANSIText.visibleWidth(row) > width
                ? TerminalANSIText.truncate(row, to: width)
                : row
        }
    }

    /// Whether the only news of `new` is that a live text, the reasoning or the
    /// message, grew: the transcript has no more than it had with `old`. A text
    /// that appears, ends, or starts again did not grow.
    static func isOnlyGrowth(
        from old: DirectSubAgentRuntime.AgentSnapshot,
        to new: DirectSubAgentRuntime.AgentSnapshot
    ) -> Bool {
        guard TerminalSubAgentLifecycle(old) == TerminalSubAgentLifecycle(new),
              old.completedExecutionRevision == new.completedExecutionRevision,
              old.currentToolName == new.currentToolName,
              old.currentToolTarget == new.currentToolTarget,
              old.currentToolIsRunning == new.currentToolIsRunning else {
            return false
        }
        let texts = [
            (old: old.currentThought, new: new.currentThought),
            (old: old.currentMessage, new: new.currentMessage)
        ]
        return texts.contains { $0.old != $0.new } && texts.allSatisfy { text in
            guard text.old != text.new else { return true }
            guard let old = text.old, let new = text.new else { return false }
            return new.utf8.starts(with: old.utf8)
        }
    }

    /// Which of the live texts the transcript already has, the spaces around
    /// them aside. Only what the agent wrote since the last prompt or completed
    /// call can be the message in progress. A recorded message counts for its
    /// reasoning too, which the backend records with it.
    private static func recordedTexts(
        in kinds: [ChatTurnEntry.Kind],
        thought: String?,
        message: String?
    ) -> (thought: Bool, message: Bool) {
        func isRecorded(_ liveText: String?, as text: String) -> Bool {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return !text.isEmpty && text == liveText?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var hasThought = false
        for kind in kinds.reversed() {
            switch kind {
            case .userPrompt, .toolCallCompleted:
                return (hasThought, false)
            case let .assistantText(text):
                if isRecorded(message, as: text) {
                    return (true, true)
                }
            case let .thought(text):
                if isRecorded(thought, as: text) {
                    hasThought = true
                }
            case .toolCallStarted, .fileArtifacts, .notice, .workflowNotice, .contextCompaction, .turnPhase:
                continue
            }
        }
        return (hasThought, false)
    }
}
