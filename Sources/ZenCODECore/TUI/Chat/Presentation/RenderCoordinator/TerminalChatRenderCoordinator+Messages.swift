//
//  TerminalChatRenderCoordinator+Messages.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ZenCODERuntime

/// Transcript message writers (prompts, failures, summaries, operational and interleaved output) plus the external terminal-prompt suspension guard.
extension TerminalChatRenderCoordinator {
    // MARK: - Messages

    func writeStartupSummary(_ text: String) {
        writeInterleavedMessage { writeRawChatError(text) }
    }

    /// Writes `prompt`, below `heading` when it needs one.
    func writeSubmittedPrompt(_ prompt: String, heading: String? = nil) {
        // The operator has begun a new visible turn, so live progress may again
        // use the terminal. This does not replay summaries withheld below the
        // preceding assistant tail; only newly observed publications render.
        beginTranscriptTurn()
        interruptActiveToolForInterleavedOutputIfNeeded()
        // A new submitted prompt is a hard transcript boundary. Finalize any
        // preceding streams first so a coalesced assistant tail cannot be lost
        // behind the next turn's prompt or separator.
        finishThoughtOutputIfNeeded()
        finishAssistantContentFormatting()
        // The screen forwards `ESC[K` under an active rendition, which would
        // stretch the prompt band to the right edge. There the band keeps
        // covering only the text, as it always has; the erase is emitted only
        // when the bytes reach the terminal directly (no screen owning the
        // channel, or one that is append-only).
        let fillsRow = primaryScreen(for: .standardError)?.isAppendOnly ?? true
        let clearToEnd = fillsRow ? "\u{1B}[K" : ""
        let renderedLines = TerminalTranscriptRendering.promptLines(prompt)
            .map { TerminalTranscriptRendering.promptBandRow($0, fill: clearToEnd) }
            .joined(separator: "\n")
        let separator = hasWrittenSubmittedPrompt
            ? "\(thematicTurnRule())\n"
            : ""
        let headingRow = heading.map { heading in
            TerminalChatTextFormatting.systemMessageColorApplied(
                to: "\(heading)\n",
                isEnabled: standardErrorIsTerminal
            )
        } ?? ""
        writeChat("\n\(separator)\(headingRow)\(renderedLines)\n\n", to: .standardError)
        hasWrittenSubmittedPrompt = true
        renderPendingOverviewsIfIdle()
    }

    /// A visual break between submitted turns that accounts for the interactive
    /// input inset applied by `writeChat` and reserves the last physical column
    /// to avoid right-margin autowrap.
    private func thematicTurnRule() -> String {
        let contentInsetWidth = TerminalTextMetrics.displayWidth(lineInset)
        return TerminalTranscriptRendering.turnRule(
            width: columnWidthProvider() - contentInsetWidth - 1,
            isStyled: standardErrorIsTerminal
        )
    }

    func writeOutput(_ text: String) {
        writeInterleavedMessage { writeChat(
            text,
            to: .standardOutput,
            preservesSpacing: false
        ) }
    }

    func writeError(_ text: String) {
        writeInterleavedMessage { writeChat(
            text,
            to: .standardError,
            preservesSpacing: false
        ) }
    }

    func writeFailureMessage(_ text: String) {
        writeInterleavedMessage { writeChat(
            TerminalChatTextFormatting.failureMessageColorApplied(
                to: text,
                isEnabled: standardErrorIsTerminal
            ),
            to: .standardError
        ) }
    }

    func writeSystemMessage(_ text: String) {
        writeInterleavedMessage { writeChat(
            TerminalChatTextFormatting.systemMessageColorApplied(
                to: text,
                isEnabled: standardErrorIsTerminal
            ),
            to: .standardError
        ) }
    }

    func writeMarkdownMessage(
        _ markdown: String,
        to channel: OutputChannel = .standardOutput
    ) {
        interruptActiveToolForInterleavedOutputIfNeeded()
        finishThoughtOutputIfNeeded()
        finishAssistantContentFormatting()
        renderMarkdownMessage(markdown, to: channel)
        renderPendingOverviewsIfIdle()
    }

    func writeFileChangeSummaryMessage(_ text: String) {
        writeInterleavedMessage { writeFileChangeSummary(text) }
    }

    /// Writes the end-of-turn file-change section after every currently
    /// renderable overview. Unlike the interleaved variant, this deliberately
    /// does not render deferred overviews after the summary: the summary is the
    /// terminal section which closes a completed prompt.
    func writeFinalFileChangeSummaryMessage(_ text: String) {
        interruptToolCallPreviewIfNeeded()
        interruptActiveToolForInterleavedOutputIfNeeded()
        renderPendingOverviewsIfIdle()
        writeFileChangeSummary(text)
    }

    /// Writes the summary framed when the standard error is a terminal, as the
    /// text itself otherwise (a file or a pipe). The frame takes no line inset:
    /// its left border is in the first column, in line with the composer's below
    /// it. The last column stays free so a full row never wraps.
    private func writeFileChangeSummary(_ text: String) {
        guard standardErrorIsTerminal else {
            writeChat(text, to: .standardError)
            return
        }
        writeRawChatError(
            TerminalFileChangeSummaryBlock.framed(text, width: columnWidthProvider() - 1)
        )
    }

    func writeOperationalMessage(_ text: String) {
        writeInterleavedMessage { writeChat(
            TerminalChatTextFormatting.operationalMessageColorApplied(
                to: text,
                isEnabled: standardErrorIsTerminal
            ),
            to: .standardError
        ) }
    }

    private func writeInterleavedMessage(_ write: () -> Void) {
        interruptToolCallPreviewIfNeeded()
        interruptActiveToolForInterleavedOutputIfNeeded()
        write()
        renderPendingOverviewsIfIdle()
    }

    // MARK: - External terminal prompts

    /// Establishes an exclusive external-writer phase for an interactive prompt.
    /// Existing transient rows are retired before the card is drawn; subsequent
    /// coordinator output is accumulated rather than emitted into the card.
    func beginExternalTerminalPrompt(maximumInPlaceRows: Int? = nil) {
        guard externalTerminalPromptDepth == 0 else {
            externalTerminalPromptDepth += 1
            return
        }

        overviewState.isSuspended = true
        finishThoughtOutputIfNeeded()
        finishAssistantContentFormatting()
        clearActiveToolBeforeExternalTerminalPrompt(
            maximumInPlaceRows: maximumInPlaceRows
        )
        parkSubAgentOverviewForReplay(
            maximumInPlaceRows: maximumInPlaceRows
        )

        // The consent reader's card and echoed answer both terminate with a
        // newline, and the caller adds a second boundary newline before ending
        // this phase. Format deferred output against that future cursor state,
        // not against the rows just removed above.
        if primaryScreen(for: .standardError) == nil {
            var postPromptCursorState = CursorState()
            postPromptCursorState.spacing.trailingNewlineCount = 2
            restoreCursorState(postPromptCursorState, for: .standardError)
        }
        externalTerminalPromptDepth = 1
    }

    /// Releases the external writer, resolves deferred overview arbitration into
    /// the same ordered batch as any tool/stream progress, then emits that batch
    /// below the completed card.
    func endExternalTerminalPrompt() {
        guard externalTerminalPromptDepth > 0 else { return }
        guard externalTerminalPromptDepth == 1 else {
            externalTerminalPromptDepth -= 1
            return
        }

        // Keep the external phase active while pending streams and overviews are
        // resolved, so they join the tail of the same FIFO rather than overtaking
        // tool bytes that were accumulated earlier in the authorization wait.
        flushPendingStreamingWrites()
        overviewState.isSuspended = false
        // Still inside the phase, so on a channel that holds its output the
        // starts follow the held bytes; an overview waits behind them as it
        // waits behind any running tool.
        drawToolStartsDeferredByExternalTerminalPrompt()
        renderPendingOverviewsIfIdle()
        flushPendingStreamingWrites()
        externalTerminalPromptDepth = 0
        flushExternalTerminalPromptWrites()
    }
}
