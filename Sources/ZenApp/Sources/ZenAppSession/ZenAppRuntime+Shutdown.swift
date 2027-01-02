//
//  ZenAppRuntime+Shutdown.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import ZenCODECore

extension ZenAppRuntime {
    // MARK: - Shutdown

    /// Ends every window at once, then shuts the host down with its runner
    /// and the runner of every window: each window is marked closed and its
    /// queue dropped before anything suspends, so none of them writes again;
    /// then one `sessionHost.shutdown()` ends every slot (it fences each
    /// controller, drops its reservation, and refuses its pending requests),
    /// and the task-graph observers of the sessions the slots ran are
    /// stopped; only then is each window's work cancelled, so a cancelled
    /// turn never runs unfenced. A second call does nothing.
    public func shutdown() async {
        guard !isShutDown else { return }
        isShutDown = true
        let closing = windows
        windows.removeAll()
        for window in closing {
            window.markClosed()
        }
        // Voice mode stops with the app, after the voice work asked before.
        await voice.sink.perform(.shutdown)
        voiceSessionState = .off
        isVoiceSpeaking = false
        await voiceUpdateObservation?.value
        voiceUpdateObservation = nil
        await ZenWindowSteps.shutdown(sessionHost, slotIDs: closing.map(\.slotID))
        for window in closing {
            window.cancelWork()
        }
        // A `/cron run` in flight ends with the app, its job terminated.
        await cronCommand.cancelActiveRun()
        // The shell stream ends with the host, after its last snapshot.
        await shellObservation?.value
        shellObservation = nil
        if worktreePreparations != 0 || !workspaceOpenings.isEmpty || sessionsClosing != 0 {
            await withCheckedContinuation { worktreeOperationsDidEnd.append($0) }
        }
    }
}
