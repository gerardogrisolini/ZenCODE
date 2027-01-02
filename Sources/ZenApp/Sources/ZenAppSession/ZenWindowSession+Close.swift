//
//  ZenWindowSession+Close.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The end of a window: its close, the runtime's shutdown, and the
//  cancellation of its work.
//

import Foundation
import ZenCODECore

extension ZenWindowSession {
    // MARK: - Close

    /// Ends the window. It writes nothing from now on; its shared-chat
    /// observation is detached; one chat-actor step takes live voice off it and
    /// closes the slot, which fences the turn that runs, drops its reservation,
    /// and refuses the open requests before it suspends; the task-graph
    /// observer is stopped; then the window's tasks are cancelled and the
    /// runtime forgets the window, whose voice goes to another one.
    public func close() async {
        guard !isClosed else { return }
        runtime?.windowDidStartClosing()
        let detach = closeAtOnce()
        await ZenWindowSteps.close(sessionHost, slotID: slotID, voiceHost: voiceHost)
        cancelWork()
        await detach?.value
        runtime?.windowDidClose(self)
    }

    /// Marks the window closed, drops its queue, and stops its shared-chat
    /// observation at once, for the runtime's shutdown: the window writes
    /// nothing from now on. Its work is cancelled by the runtime
    /// (``cancelWork()``) only after the host shutdown fenced every
    /// controller, so a cancelled turn cannot write back first. A second call
    /// does nothing.
    func markClosed() {
        guard !isClosed else { return }
        closeAtOnce()
    }

    /// The steps ``close()`` and ``markClosed()`` take at once, in this order
    /// and before anything suspends: the window is closed, so it writes
    /// nothing from now on; no session guides it any more, nor does it guide
    /// others; its queue is dropped; the indicator of a sidebar load is
    /// cleared; and its shared-chat observation is stopped. Returns the
    /// observation's detach.
    @discardableResult
    private func closeAtOnce() -> Task<Void, Never>? {
        isClosed = true
        guidedBy?.sessionDidClose(self)
        guide.release()
        queuedLines = []
        dismissStopQuestion()
        closeQuestion = nil
        clearSavedSessionLoad()
        return sharedChatObservation.stop()
    }

    // MARK: - Exit

    /// `/exit`: the session should close (``closeRequested``). The user's own
    /// asks first about the sessions it opened that are still open or opening
    /// (``closeQuestion``). Any other, such as one that the session that guides
    /// this one sent, closes this session alone: it asks nothing, leaves the
    /// screen as it is, and those it opened stay open. While the question is on
    /// screen, no `/exit` does anything.
    func requestExit(from origin: ZenLineOrigin) {
        guard closeQuestion == nil else { return }
        guard origin == .user else {
            closeRequested = true
            return
        }
        let opened = guide.openedSessions.map {
            SessionToolNoticeText.screenName(project: $0.workspace.lastPathComponent, title: $0.sessionTitle)
        }
        // One still opening has no title yet.
        let opening = guide.pendingOpenings.map {
            SessionToolNoticeText.screenName(project: $0.workspace.lastPathComponent, title: nil)
        }
        let names = opened + opening
        guard !names.isEmpty else {
            closeRequested = true
            return
        }
        // The question shows with the session on screen: the sidebar closes
        // the other sessions too.
        runtime?.workspaceWindow?.select(self)
        closeQuestion = ZenCloseQuestion(names: names)
    }

    /// Answers ``closeQuestion``; nothing happens when `id` is not the question
    /// on screen. The answer is for the sessions still open or opening now:
    /// one still opening that is to close too does so as soon as it opens.
    public func answerClose(_ id: UUID, with choice: ZenCloseChoice) {
        guard !isClosed, closeQuestion?.id == id else { return }
        guard choice != .cancel else {
            dismissCloseQuestion()
            return
        }
        closeQuestion = nil
        // The session leaves: its queued lines do not run, and no request by
        // voice joins them.
        isLeaving = true
        queuedLines = []
        guard choice == .openedToo else {
            closeRequested = true
            return
        }
        let opened = guide.openedSessions
        // Before anything suspends: none of those still opening joins the window.
        guide.discardPendingOpenings()
        // Released first, so their closes write it no row and tell it nothing.
        guide.release()
        let window = runtime?.workspaceWindow
        Task { [weak self] in
            for session in opened {
                await window?.closeSession(session)
            }
            self?.closeRequested = true
        }
    }

    /// Drops the question of `/exit`, which closes nothing: it was cancelled,
    /// or the window shows another session.
    func dismissCloseQuestion() {
        guard closeQuestion != nil else { return }
        closeQuestion = nil
        drainQueueIfIdle()
    }

    /// Cancels the window's tasks and leaves it idle. Called once its slot
    /// ended (``close()``, the runtime's shutdown); a second call does
    /// nothing more.
    func cancelWork() {
        incarnationTask?.cancel()
        incarnationTask = nil
        snapshotTask?.cancel()
        snapshotTask = nil
        gitTask?.cancel()
        gitTask = nil
        statusTask?.cancel()
        statusTask = nil
        lineTask?.cancel()
        lineTask = nil
        lineStop = nil
        stopTask?.cancel()
        stopTask = nil
        for task in besideTasks.values {
            task.cancel()
        }
        besideTasks = [:]
        for task in mentionTasks.values {
            task.cancel()
        }
        mentionTasks = [:]
        rosterTask?.cancel()
        rosterTask = nil
        adoptedTelegramTurnTask?.cancel()
        adoptedTelegramTurnTask = nil
        adoptedTelegramPromptID = nil
        sharedChatObservation.stop()
        queuedLines = []
        isBusy = false
        clearSavedSessionLoad()
        stopFollowingPendingSubAgents()
        // The tabs stay as they are; their models stop.
        stopSubAgentTabs()
    }
}
