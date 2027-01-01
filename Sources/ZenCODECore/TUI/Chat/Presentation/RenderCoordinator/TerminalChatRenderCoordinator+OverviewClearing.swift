//
//  TerminalChatRenderCoordinator+OverviewClearing.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

extension TerminalChatRenderCoordinator {
    /// Tears down the live sub-agent section when the runtime transitions to an
    /// empty snapshot. Destructive clearing is performed only while this actor
    /// still owns the exact rows and they still fit the current scrolling
    /// region; otherwise state is forgotten append-safely.
    func clearSubAgentOverview(
        revision: Int? = nil,
        maximumInPlaceRows: Int? = nil,
        origin: OverviewPublicationOrigin = .automatic
    ) {
        guard origin == .explicit
            || !overviewState.isAutomaticTerminalOverviewRenderingSuppressed else {
            return
        }
        if let revision {
            guard revision >= (overviewState.revisions[.subAgents] ?? Int.min) else {
                return
            }
            overviewState.revisions[.subAgents] = revision
        }
        overviewState.pending.removeValue(forKey: .subAgents)
        overviewState.signatures.removeValue(forKey: .subAgents)
        activeSubAgentOverviewPresentation = nil

        flushChatOutput()
        guard let block = activeSubAgentOverviewBlock else { return }
        _ = eraseSubAgentOverview(block, maximumInPlaceRows: maximumInPlaceRows)
    }

    /// Forgets the overview `block` and erases its rows while their geometry is
    /// still proven; otherwise they stay in the transcript.
    func eraseSubAgentOverview(_ block: ActiveOverviewBlock, maximumInPlaceRows: Int?) -> Bool {
        activeSubAgentOverviewBlock = nil
        let columnWidth = freshColumnWidthProvider()
        guard standardErrorIsTerminal,
              ownsScreenReceipt(block.screenAnchor),
              block.writeSequence == emittedWriteCount,
              block.columnWidth == columnWidth,
              block.rows + block.cursorGapRows
                <= min(block.maximumInPlaceRows ?? Int.max, maximumInPlaceRows ?? Int.max) else {
            return false
        }
        moveCursorAboveBottomOverlayGap(block.cursorGapRows)
        guard clearOwnedRows(
            block.rows,
            columns: block.columnWidth,
            expectedAnchor: block.screenAnchor
        ) else { return false }
        restoreCursorState(block.cursorStateBeforeRender, for: .standardError)
        return true
    }

    func resetOverview(_ kind: OverviewKind, revision: Int? = nil) {
        if let revision {
            guard revision >= (overviewState.revisions[kind] ?? Int.min) else {
                return
            }
            overviewState.revisions[kind] = revision
        }
        overviewState.signatures.removeValue(forKey: kind)
        overviewState.pending.removeValue(forKey: kind)
    }

    func clearDeferredOverview(_ kind: OverviewKind, revision: Int? = nil) {
        if let revision {
            guard revision >= (overviewState.revisions[kind] ?? Int.min) else {
                return
            }
            overviewState.revisions[kind] = revision
        }
        overviewState.pending.removeValue(forKey: kind)
    }

    func shouldPublishDeferredOverview(_ kind: OverviewKind) -> Bool {
        canRenderOverview && overviewState.pending[kind] != nil
    }
}
