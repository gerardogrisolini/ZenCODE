//
//  TelegramChannel+Session.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

extension TelegramChannel {
    // MARK: - Session

    /// The controller of the session the slot runs now; `nil` between
    /// sessions or once the host is gone.
    var controller: ChatSessionController? {
        host?.incarnation(in: slotID)?.controller
    }

    /// The id of the session the slot runs now, or the last one it ran.
    var sessionID: String {
        host?.incarnation(in: slotID)?.sessionID ?? lastKnownSessionID
    }

    /// Whether the slot's session generates a turn right now, as the host
    /// holds the prompt reservation; `false` for a slot without session.
    var isSessionGenerating: Bool {
        host?.incarnation(in: slotID)?.activePromptID != nil
    }

    // MARK: - Detach and shutdown

    /// What ``detach()`` tells the primary channel once the link stopped, and
    /// what a primary channel without a Telegram channel answers to
    /// `/telegram off`.
    public nonisolated static let stoppedNoticeText = "Telegram remote control stopped.\n"
}
