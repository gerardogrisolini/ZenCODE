//
//  ZenCODEACPBridge+SessionClosingV2.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  The end of an ACP v2 session: session/close and session/delete.
//
//  The session cancels its work as `session/cancel` does and stays live until
//  that work has ended: the turn writes its last updates, is saved, and reports
//  the idle state by itself, as any other turn. Only then the session goes. The
//  id is not free before that, so nothing of the old incarnation can reach the
//  next one.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// The end of a session in progress. From its first synchronous step until the
/// answer is written, no request finds the session active.
struct ACPSessionClosing: Sendable {
    let id: UUID
    let task: Task<Void, Never>
    /// The lifecycle operation of a `session/resume` that arrived meanwhile: it
    /// opens the session again once this ended.
    var waitingResume: UInt64?
}

extension ZenCODEACPBridge {
    /// `session/close`. A session that is not active has nothing to close.
    func closeV2(id: JSONValue?, params: [String: Any]) async throws {
        try await endSessionV2(id: id, params: params, method: "session/close") { _ in }
    }

    /// `session/delete`: closes the session, then deletes its saved files. The
    /// turn the close cancels is saved before, so no file comes back.
    func deleteSessionV2(id: JSONValue?, params: [String: Any]) async throws {
        try await endSessionV2(id: id, params: params, method: "session/delete") { [self] sessionID in
            try await deleteAutosavedSessions(sessionID: sessionID)
        }
    }

    /// Whether a `session/close` or a `session/delete` of `sessionID` has begun
    /// and was not answered yet: nothing more starts in the session.
    func isClosing(_ sessionID: String) -> Bool {
        sessionClosings[sessionID] != nil
    }

    /// Ends the session of the request `id`, runs `finally`, and answers.
    ///
    /// The requests that end one session run one after the other. The answer is
    /// written here, before the id is free: what a waiting resume writes comes
    /// after it.
    private func endSessionV2(
        id: JSONValue?,
        params: [String: Any],
        method: String,
        finally: @escaping @Sendable (_ sessionID: String) async throws -> Void
    ) async throws {
        try ensureNotShutDown()
        guard let sessionID = Self.sessionIDV2(from: params) else {
            throw ACPError.invalidParams("\(method) requires params.sessionId.")
        }
        let previous = sessionClosings[sessionID]
        // A resume that arrived before this request ends with an error, whether
        // it waits for an earlier close or is opening the session right now.
        if let waitingResume = previous?.waitingResume {
            invalidateLifecycleOperation(waitingResume)
        }
        let interruptedRestore = sessionRestores[sessionID]
        invalidateSessionRestore(sessionID)
        // An earlier close already took the work of the session.
        let work = previous == nil ? sessions[sessionID].map(takeClosingWork) : nil
        let closingID = UUID()
        let task = Task(name: "ZenCODE.ACP.session-closing") {
            if let previous {
                await previous.task.value
            } else {
                await end(sessionID, work)
            }
            do {
                try ensureNotShutDown()
                try await finally(sessionID)
                try ensureNotShutDown()
                await writer.sendResultIfRequest(id: id, result: .object([:]))
            } catch {
                await answerFailure(error, id: id)
            }
            // The interrupted restore still cleans its own incarnation up.
            if let interruptedRestore {
                await waitForForeground { sessionRestores[sessionID] != interruptedRestore }
            }
            endClosing(closingID, of: sessionID)
        }
        sessionClosings[sessionID] = ACPSessionClosing(id: closingID, task: task)
        // A turn from Telegram that waits for its place gives up.
        foregroundDidChange()
        await task.value
    }

    /// Frees the id, unless a later request took it over, and hands it to the
    /// resume that waits, in one step.
    private func endClosing(_ closingID: UUID, of sessionID: String) {
        guard let closing = sessionClosings[sessionID], closing.id == closingID else { return }
        sessionClosings[sessionID] = nil
        if let resume = closing.waitingResume, !isShutDown {
            sessionRestores[sessionID] = resume
        }
    }

    // MARK: - Work

    /// Ends what runs for `sessionID`, in this order: its `work`, the
    /// incarnation, and whatever is still on its way to the client. Without
    /// `work` the session is not active, and only what the runner may hold of
    /// the id goes.
    private func end(_ sessionID: String, _ work: ClosingWork?) async {
        if let work {
            await endWork(work)
        }
        guard !isShutDown else { return }
        await tearDownSession(sessionID)
        if work != nil {
            await writer.endSession(sessionID)
        }
    }

    /// What the end of a session has to stop, taken in its first step.
    private struct ClosingWork {
        let cancelled: ACPCancelledWork
        let taskGraphOffer: Task<Void, Never>?
        /// The requests of the session that can still write.
        let handlers: Set<UUID>

        var sessionID: String { cancelled.session.id }
        var epoch: UInt64 { cancelled.session.epoch }
    }

    /// Decides what the close of `session` covers, without suspending: from
    /// here on the host reserves nothing more on its slot, no prompt is
    /// inserted, and the requests that change the session are fenced.
    private func takeClosingWork(of session: SessionState) -> ClosingWork {
        host.retireIncarnation(in: session.slotID, controller: session.controller)
        invalidateLifecycleOperations(sessionID: session.id, epoch: session.epoch)
        return ClosingWork(
            cancelled: takeCancelledWork(of: session, coversAwaitedAgents: false),
            taskGraphOffer: cancelResumableTaskGraphOffer(sessionID: session.id, epoch: session.epoch),
            handlers: promptHandlerTokensSnapshot(sessionID: session.id)
        )
    }

    /// Ends the work of a session that closes, while the session is still live:
    /// first the foreground, which reports its own end and is saved, then what
    /// runs in the background. Returns early when the bridge shuts down, which
    /// ends the rest by itself.
    ///
    /// Everything the foreground can wait for is withdrawn first: its tasks are
    /// cancelled, the requests to the client too, and the MCP servers of the
    /// session stop.
    private func endWork(_ work: ClosingWork) async {
        let (sessionID, epoch) = (work.sessionID, work.epoch)
        await cancelWork(work.cancelled)
        // Of its child sessions too: the answer of the close comes after the end
        // of every request of the tree (`ACPWriter.endSession(_:)` ends the ones
        // the agents make from here on).
        await writer.cancelRequests(tree: sessionID)
        await sessionRunner.releaseSessionMCPOwnership(sessionID: sessionID, epoch: epoch)
        await work.taskGraphOffer?.value
        await waitForForeground { isForegroundFree(sessionID) }
        guard !isShutDown else { return }
        await waitForPromptHandlersToDrain(sessionID: sessionID, tokens: work.handlers)
        guard let session = liveSession(id: sessionID, epoch: epoch) else { return }
        // The rows and the child sessions of the sub-agents end with the session,
        // which the client knows: they get no state of their own.
        session.subAgentObserver?.task.cancel()
        await session.subAgentObserver?.task.value
        _ = await sessionRunner.interruptSubAgents(rootSessionID: sessionID)
        // Nobody is left to start another process.
        await stopBackgroundProcesses(sessionID: sessionID, epoch: epoch)
        await flushChildSessions(sessionID: sessionID, epoch: epoch)
        // A replay the close interrupted ends with its own request, and what it
        // held back belongs before the answer of the close.
        await writer.waitForReplayEnd(sessionID: sessionID)
    }
}
