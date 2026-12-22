//
//  TerminalChatRenderCoordinator+ToolBlockDetachment.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ZenCODERuntime

extension TerminalChatRenderCoordinator {
    /// Removes a pending tool before an external authorization card takes the
    /// terminal cursor. Unlike an ordinary interleaved message, the card itself
    /// replaces the pending presentation while consent is outstanding; the
    /// eventual completion will therefore be the tool's single visible block.
    func clearActiveToolBeforeExternalTerminalPrompt(
        maximumInPlaceRows: Int?
    ) {
        flushChatOutput()
        guard let block = toolState.activeBlock else {
            flushToolAdjacentSystemMessagesIfPossible()
            return
        }
        _ = detachToolBlock(block, maximumInPlaceRows: maximumInPlaceRows)
        flushToolAdjacentSystemMessagesIfPossible()
    }

    func detachActiveToolBeforeBottomOverlayTransition(
        maximumInPlaceRows: Int?
    ) {
        bottomOverlayDeferredToolRenders.removeAll(keepingCapacity: true)
        flushChatOutput()
        guard let block = toolState.activeBlock else { return }
        let isSubAgentTool = toolState.activeBlockIsSubAgentTool
        guard detachToolBlock(block, maximumInPlaceRows: maximumInPlaceRows) == .erased else { return }
        bottomOverlayDeferredToolRenders.append(
            DeferredToolRender(
                toolCall: block.toolCall,
                lifecycle: .started,
                isSubAgentTool: isSubAgentTool,
                preparesOutput: false,
                requiredRows: block.rows
            )
        )
    }

    func republishToolAfterBottomOverlayTransition(
        maximumInPlaceRows: Int?
    ) {
        let deferredRenders = bottomOverlayDeferredToolRenders
        bottomOverlayDeferredToolRenders.removeAll(keepingCapacity: true)
        let maximumReplaceableRows = replaceableToolRowCapacity(maximumInPlaceRows)
            ?? Int.max
        for deferred in deferredRenders {
            if let requiredRows = deferred.requiredRows,
               requiredRows > maximumReplaceableRows {
                guard deferred.toolCall.name == "local.multiRead",
                      !ToolCallPresentation.displayToolTargets(for: deferred.toolCall).isEmpty,
                      maximumReplaceableRows > 0 else {
                    continue
                }
                let insetWidth = TerminalTextMetrics.displayWidth(lineInset)
                let columnWidth = columnWidthProvider()
                let status = TerminalChat.compactToolStatusOnlyLine(
                    statusIcon: "⏳", contentInsetWidth: insetWidth, columnWidth: columnWidth
                )
                let summaryRows = TerminalTextMetrics.renderedTerminalRowCount(
                    for: [status], contentInsetWidth: insetWidth, columnWidth: columnWidth
                )
                guard summaryRows <= maximumReplaceableRows else {
                    // The new region cannot own this detached block, or even a
                    // multi-read status. Leave completion append-only instead.
                    continue
                }
            }
            finishThoughtOutputIfNeeded()
            finishAssistantContentFormatting()
            clearOwnedSubAgentOverviewBeforeInterleavedOutput(
                maximumInPlaceRows: maximumInPlaceRows
            )
            if deferred.preparesOutput {
                if previewAlreadyShowedHeader(for: deferred.toolCall) {
                    flushChatOutput()
                } else {
                    prepareForToolOutput()
                }
            }
            if !deferred.lifecycle.isCompletion {
                toolState.activeBlockIsSubAgentTool = deferred.isSubAgentTool
            }
            renderToolBlock(
                deferred.toolCall,
                lifecycle: deferred.lifecycle,
                maximumInPlaceRows: maximumInPlaceRows
            )
        }
        flushToolAdjacentSystemMessagesIfPossible()
    }

    /// Transfers the terminal's single live rewrite slot from a pending
    /// coordinator `agent.*` call to the Sub-Agents overview. Unlike a generic
    /// interleaved message, the overview is another transient presentation of
    /// the same delegated work, so retaining the hourglass block in transcript
    /// would make its later completion append a duplicate section.
    func replaceActiveSubAgentToolWithOverview(maximumInPlaceRows: Int?) {
        guard toolState.activeBlockIsSubAgentTool,
              let block = toolState.activeBlock else {
            return
        }
        if detachToolBlock(block, maximumInPlaceRows: maximumInPlaceRows) == .unreachable {
            // Preserve the rows append-safely.
            writeChat("\n", to: .standardError)
        }
    }

    private enum ToolBlockDetachment {
        case erased
        /// The rows are no longer cursor-reachable, and were left as they are.
        case unreachable
        /// The rows were owned, but could not be cleared.
        case notCleared
    }

    /// Forgets the pending tool `block` and erases its rows while their geometry
    /// is still proven. Otherwise the old rows stay: that is safer than erasing
    /// transcript or card content with a speculative cursor movement, and the
    /// completion degrades to an append-only presentation.
    private func detachToolBlock(_ block: ActiveToolBlock, maximumInPlaceRows: Int?) -> ToolBlockDetachment {
        toolState.activeBlock = nil
        toolState.activeBlockIsSubAgentTool = false

        let columnWidth = freshColumnWidthProvider()
        let maximumReplaceableRows = min(
            replaceableToolRowCapacity(block.maximumInPlaceRows) ?? Int.max,
            replaceableToolRowCapacity(maximumInPlaceRows) ?? Int.max
        )
        guard standardErrorIsTerminal,
              ownsScreenReceipt(block.screenAnchor),
              block.writeSequence == emittedWriteCount,
              block.columnWidth == columnWidth,
              block.rows <= maximumReplaceableRows else {
            return .unreachable
        }
        guard clearOwnedRows(block.rows, expectedAnchor: block.screenAnchor) else { return .notCleared }
        restoreCursorState(block.cursorStateBeforeRender, for: .standardError)
        return .erased
    }
}
