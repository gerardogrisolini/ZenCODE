//
//  ZenWindowSession+FullAccess.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The session's access mode, as the window shows and switches it.
//

import Foundation
import ZenCODECore

extension ZenWindowSession {
    // MARK: - Full access

    /// The session runs `local.exec` and the destructive direct tools without
    /// asking for consent: its access mode is
    /// ``AgentLocalExecAccessMode/fullAccess`` (``ZenWindowStatus/localExecAccessMode``).
    public var isFullAccess: Bool {
        status.localExecAccessMode == .fullAccess
    }

    /// Switches the access mode of this session alone, on its runner
    /// (``runner``), as the terminal's Ctrl+G does; also while a turn runs,
    /// from its next gated tool call, and for its sub-agents too. The other
    /// sessions keep their own mode. Refused while Telegram drives the slot:
    /// the session the chat drives keeps its access mode. Does nothing once
    /// the window closed.
    public func toggleFullAccess() {
        guard !isClosed else { return }
        guard !refusedWhileDormant() else { return }
        let previous = accessModeToggle
        let runner = runner
        accessModeToggle = Task { [weak self] in
            await previous?.value
            guard let self, !self.isClosed else { return }
            let mode = await runner.toggleLocalExecAccessMode()
            self.localExecAccessModeDidChange(mode)
        }
    }

    /// The session's access mode became `mode`: the status bar shows it, and
    /// the transcript gets the terminal's message.
    func localExecAccessModeDidChange(_ mode: AgentLocalExecAccessMode) {
        guard !isClosed else { return }
        status.localExecAccessMode = mode
        appendLocalNow(.local(
            text: ChatSessionNoticeText.localExecAccessModeChangeText(mode),
            isFailure: false
        ))
    }
}
