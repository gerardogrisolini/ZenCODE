//
//  TerminalChatRenderCoordinator+SessionNotices.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  The rows that tell what happened in the sessions this one opened, which can
//  come at any time.
//

import ZenCODERuntime

extension TerminalChatRenderCoordinator {
    private static let maximumPendingSessionNotices = 16

    /// Writes `text` on one row, cut to the width of the terminal: at once, or
    /// as soon as what is being drawn ends. Like an overview, it never lands
    /// inside an answer that streams, nor over a menu or a panel.
    func writeSessionNotice(_ text: String) {
        pendingSessionNotices.append(text)
        if pendingSessionNotices.count > Self.maximumPendingSessionNotices {
            pendingSessionNotices.removeFirst()
        }
        writePendingSessionNotices()
    }

    func writePendingSessionNotices() {
        guard !pendingSessionNotices.isEmpty,
              !overviewState.isSuspended,
              !isBottomOverlayTransitionActive,
              !assistantStreamingState.isStreaming,
              !thoughtStreamingState.isStreaming,
              !isStreamingToolCallPreview else {
            return
        }
        let notices = pendingSessionNotices
        pendingSessionNotices = []
        // Drawn again below the notices, instead of left above them.
        parkSubAgentOverviewForReplay(maximumInPlaceRows: nil)
        // The last column stays free, so that a full row never wraps.
        let width = columnWidthProvider() - TerminalTextMetrics.displayWidth(lineInset) - 1
        let rows = notices.map { TerminalChat.fitDisplayWidth($0, width: width) + "\n" }
        // A blank row above, unless the row above is a notice too.
        let start = lastSessionNoticeWriteCount == emittedWriteCount ? "" : "\n\n"
        // Together, as the overview is drawn again after each message.
        writeSystemMessage(start + rows.joined())
        lastSessionNoticeWriteCount = emittedWriteCount
    }
}
