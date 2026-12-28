//
//  ZenAppRuntime+AccessMode.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Observation
import ZenCODECore

extension ZenAppRuntime {
    // MARK: - Access mode

    /// Switches the app's access mode to the other value, as the terminal's
    /// Ctrl+G does, for every session of the app, also while a turn runs.
    /// Returns at once; the toggles run in order, each after the one before
    /// it ended. Each one switches the host's runner, the source of the mode,
    /// then gives the new mode to the runner of every open window and of the
    /// Live session, and only then publishes it: ``localExecAccessMode``, the
    /// status bar of each of those sessions, and its message
    /// (``ChatSessionNoticeText/localExecAccessModeChangeText(_:)``) in each
    /// transcript. A window that opens meanwhile is aligned after it
    /// (``alignLocalExecAccessMode(of:)``). Does nothing after ``shutdown()``.
    public func toggleLocalExecAccessMode() {
        guard !isShutDown else { return }
        let previous = accessModeToggle
        let runner = runner
        accessModeToggle = Task { [weak self] in
            await previous?.value
            guard let self, !self.isShutDown else { return }
            let mode = await runner.toggleLocalExecAccessMode()
            let windows = self.openSessions
            for window in windows {
                await window.runner.setLocalExecAccessMode(mode)
            }
            self.publishLocalExecAccessMode(mode, to: windows)
        }
    }

    /// Shows `mode`, the new access mode the runners of `windows` already
    /// have, in each of them that is still open.
    private func publishLocalExecAccessMode(
        _ mode: AgentLocalExecAccessMode,
        to windows: [ZenWindowSession]
    ) {
        if localExecAccessMode != mode {
            localExecAccessMode = mode
        }
        for window in windows {
            window.localExecAccessModeDidChange(mode)
        }
    }

    /// Brings `window`, just registered, to the app's access mode: its runner
    /// first, then its status bar, without a message row. On the chain of the
    /// toggles, after every toggle asked before, so a toggle that ended while
    /// the window was opening, or that still runs, reaches it too, in order.
    func alignLocalExecAccessMode(of window: ZenWindowSession) {
        let previous = accessModeToggle
        accessModeToggle = Task { [weak self, weak window] in
            await previous?.value
            guard let self, let window, !self.isShutDown, !window.isClosed else { return }
            let mode = self.localExecAccessMode
            await window.runner.setLocalExecAccessMode(mode)
            window.adoptLocalExecAccessMode(mode)
        }
    }

    /// Ends every window at once, then shuts the host down with its runner
    /// and the runner of every window: each window is marked closed and its
    /// queue dropped before anything suspends, so none of them writes again;
    /// then one `sessionHost.shutdown()` ends every slot (it fences each
    /// controller, drops its reservation, and refuses its pending requests),
    /// and the task-graph observers of the sessions the slots ran are
    /// stopped; only then is each window's work cancelled, so a cancelled
    /// turn never runs unfenced. The Live session ends in the same order, on
    /// its own host, beside the windows: the quit is bounded, so they do not
    /// wait for it. A second call does nothing.
    public func shutdown() async {
        guard !isShutDown else { return }
        isShutDown = true
        let closing = windows
        windows.removeAll()
        for window in closing {
            window.markClosed()
        }
        live.session?.markClosed()
        // Voice mode stops with the app, after the voice work asked before.
        await voice.sink.perform(.shutdown)
        voiceSessionState = .off
        isVoiceSpeaking = false
        await voiceUpdateObservation?.value
        voiceUpdateObservation = nil
        // Neither needs a window to end.
        async let liveEnded: Void = live.shutdown()
        async let modelCheckEnded: Void = liveModels.shutdown()
        await ZenWindowSteps.shutdown(sessionHost, slotIDs: closing.map(\.slotID))
        for window in closing {
            window.cancelWork()
        }
        // A `/cron run` in flight ends with the app, its job terminated.
        await cronCommand.cancelActiveRun()
        // The shell stream ends with the host, after its last snapshot.
        await shellObservation?.value
        shellObservation = nil
        _ = await (liveEnded, modelCheckEnded)
        if worktreePreparations != 0 || !workspaceOpenings.isEmpty || sessionsClosing != 0 {
            await withCheckedContinuation { worktreeOperationsDidEnd.append($0) }
        }
    }
}
