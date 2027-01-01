//
//  TerminalChatRenderCoordinator+ToolBlockInterleaving.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

extension TerminalChatRenderCoordinator {
    /// Removes only the rows occupied by a block this coordinator owns before
    /// redrawing it. `CSI J` would erase from the transcript into the reserved
    /// input panel. `columns` is the width the rows were counted for.
    @discardableResult
    func clearOwnedRows(
        _ rowCount: Int,
        columns: Int,
        expectedAnchor: TerminalPrimaryScreen.Anchor? = nil
    ) -> Bool {
        let count = max(1, rowCount)
        if let screen = primaryScreen(for: .standardError) {
            flushPendingStreamingWrites()
            emittedWriteCount &+= 1
            let removed = screen.removeOwnedTail(
                rows: count + ownedTailGapRows,
                columns: columns,
                expectedAnchor: expectedAnchor
            )
            ownedTailGapRows = 0
            return removed
        }
        var sequence = "\u{1B}[\(count)A\r"

        for row in 0..<count {
            sequence += "\u{1B}[2K"
            if row < count - 1 {
                sequence += "\u{1B}[1B\r"
            }
        }
        if count > 1 {
            sequence += "\u{1B}[\(count - 1)A\r"
        }

        writeDirect(sequence, to: .standardError)
        return true
    }

    func interruptActiveToolForInterleavedOutputIfNeeded() {
        guard toolState.activeBlock != nil else {
            return
        }
        finishActiveToolOutputBeforeInterleavedMessage()
    }

    func finishActiveToolOutputBeforeInterleavedMessage() {
        if toolState.activeBlock != nil {
            toolState.activeBlock = nil
            toolState.activeBlockIsSubAgentTool = false
            writeChat("\n", to: .standardError)
        }
        flushToolAdjacentSystemMessagesIfPossible()
    }
}
