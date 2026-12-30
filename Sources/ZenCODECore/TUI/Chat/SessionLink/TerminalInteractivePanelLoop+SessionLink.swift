//
//  TerminalInteractivePanelLoop+SessionLink.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  What a linked session (``TerminalSessionLink``) does in the panel loop: its
//  prompts wait in the queue of the user's, and its stop and exit do not.
//  Neither waits in the FIFO, which may be waiting for the user.
//

import Foundation
import ZenCODERuntime

extension TerminalInteractivePanelLoop {
    /// Queues `line`, which starts by itself once the loop is free. The draft and
    /// the staged attachments stay as they are.
    func enqueueFromLink(_ line: String) async -> SessionToolSubmission {
        let startsNow = !isGenerating && lineInProgress == nil && queuedPrompts.isEmpty
        guard queuedPrompts.enqueue(ChatQueuedPrompt(text: line, origin: .link)) else {
            return .refused(ChatSessionNoticeText.promptQueueFullText(isPromptRunning: isGenerating))
        }
        let position = queuedPrompts.count
        scheduleQueuedPromptIfNeeded()
        await refreshQueuedPromptCount()
        return startsNow ? .started : .queued(position: position)
    }

    /// Whether the loop is in a turn or about to start one, not in a command that
    /// may wait for the user.
    var isLineOfWork: Bool {
        guard !isGenerating else { return true }
        guard let line = lineInProgress?.text else { return false }
        guard let command = TerminalChat.commandToken(from: line) else { return true }
        return SessionToolPrompt.workCommands.contains(command)
    }

    /// Stops the turn with its sub-agents, without asking, and closes the card of
    /// `Esc` if it is open. Without a turn it cancels only what waits for an
    /// answer that the other session could give.
    func stopFromLink() async -> SessionToolStop {
        guard isGenerating else {
            let line = lineInProgress?.text
            let requests = chat.currentIncarnation.pendingRequestHost
            let cancelled = requests?.reducer.snapshot.pendingRequests.filter {
                requests?.resolve($0.id, forSessionTool: nil) == true
            } ?? []
            guard !cancelled.isEmpty else { return .nothing }
            await writeStoppedFromLink()
            return .line(line, wasWaiting: true)
        }
        await stop(currentTurn, as: .includingSubAgents)
        stopQuestion?.cancel()
        await writeStoppedFromLink()
        return .turn
    }

    private func writeStoppedFromLink() async {
        // Below what the turn was writing.
        await chat.writeSystemMessage("\nZenCODE: stopped by the other session.\n")
    }

    /// Ends the chat as `/exit` does, for the session that guides this one, at
    /// its `exit` message or once its `/exit` ran: the queued prompts are
    /// dropped, the turn stops with its sub-agents, and what waits for an
    /// answer is refused, also what only the user could give, as they decided
    /// in the other session.
    func exitFromLink() async {
        guard !isExitRequested else { return }
        isExitRequested = true
        queuedPrompts = ChatPromptQueue<TerminalPromptOrigin>()
        // A menu of a command, and the card of `Esc`, hold the loop.
        runningCommand?.cancel()
        stopQuestion?.cancel()
        await stop(currentTurn, as: .includingSubAgents)
        chat.currentIncarnation.pendingRequestHost?.cancelPendingRequests()
        // Wakes the loop, which ends. Not waited for, as this may run before the
        // loop consumes its events.
        Task(name: "ZenCODE.TUI.session-link-exit-wake") { [eventQueue] in
            _ = await eventQueue.sendWithBackpressure(.input(.endOfInput))
        }
    }
}
