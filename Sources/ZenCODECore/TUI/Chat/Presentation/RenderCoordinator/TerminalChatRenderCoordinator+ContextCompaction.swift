//
//  TerminalChatRenderCoordinator+ContextCompaction.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 18/12/26.
//

import Foundation
import ZenCODERuntime

/// The notice of an automatic compaction of the conversation.
extension TerminalChatRenderCoordinator {
    /// Writes the block of `compaction` (``TerminalContextCompactionBlock``)
    /// into the transcript, as the other notices of a turn are written: it
    /// interrupts a live tool row or preview, closes the thought and the
    /// answer being streamed so the block starts on a row of its own, and
    /// leaves a blank row on each side.
    ///
    /// The block is as wide as the terminal allows, less the line inset and
    /// the last column, which stays free so a full row never wraps. It is
    /// colored only when the channel it goes to is a terminal.
    func writeContextCompaction(_ compaction: DirectAgentContextCompaction) {
        interruptToolCallPreviewIfNeeded()
        interruptActiveToolForInterleavedOutputIfNeeded()
        finishThoughtOutputIfNeeded()
        finishAssistantContentFormatting()
        let insetWidth = TerminalTextMetrics.displayWidth(lineInset)
        let rows = TerminalContextCompactionBlock.rows(
            for: compaction,
            width: columnWidthProvider() - insetWidth - 1,
            isStyled: standardErrorIsTerminal
        )
        writeChat("\n\(rows.joined(separator: "\n"))\n\n", to: .standardError)
        renderPendingOverviewsIfIdle()
    }
}
