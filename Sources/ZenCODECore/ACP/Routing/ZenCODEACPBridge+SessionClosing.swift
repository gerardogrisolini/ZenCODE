//
//  ZenCODEACPBridge+SessionClosing.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODEACPBridge {
    public func cancel(id: JSONValue?, params: [String: Any]) async throws {
        // After shutdown every prompt was already cancelled and `sessions` is
        // empty; without this fence the handler would answer "unknown session"
        // on a transport that is closing.
        try ensureNotShutDown()
        if exposesChildSessions, let child = Self.sessionID(from: params).flatMap(ACPChildSessionID.parse) {
            await cancelChildSession(ofAgent: child.agentID, rootSessionID: child.rootSessionID)
            await writer.sendResultIfRequest(id: id, result: .object([:]))
            return
        }
        guard let sessionID = Self.sessionID(from: params),
              let session = sessions[sessionID] else {
            throw ACPError.invalidParams("Unknown or missing sessionId.")
        }
        // The task of the prompt being cancelled is read before the hop to the
        // host: it is the only task a cancel may touch, so a prompt reserved
        // right after the host dropped this reservation keeps its own. The
        // host fences the controller and drops the reservation in one step,
        // arming workflow recovery only when the cancelled prompt is the
        // workflow prompt; the cancelled turn can no longer write command
        // state back while it unwinds. The reply route projects any newer
        // persisted pause before consuming the armed recovery. A
        // reconfiguration in progress is not a prompt and is left to its
        // owner. A turn from Telegram (the slot's Telegram channel holds the
        // reservation while it drives the slot) is stopped in the channel too,
        // so it ends now and the chat is told it stopped.
        // The agents the prompt waits for, which only a client that reads child
        // sessions sees stop, are taken in the same step.
        let awaitedAgentIDs = sessions[sessionID]?.activity.takeAwaitedAgents() ?? []
        _ = sessions[sessionID]?.activity.cancel()
        // The turns that wait to read the coordinator's chat have no
        // reservation yet, and must not get the one this cancel frees.
        _ = dropQueuedPrompts(of: SessionBinding(sessionID: sessionID, epoch: session.epoch))
        let cancelledTask = session.activePromptTask
        let cancelledTaskPromptID = session.activePromptTaskID
        let workflowPromptID = session.activeWorkflowPromptID
        // A prompt still waiting for the startup offer of old task graphs has
        // no reservation yet: it is marked, so it ends as `cancelled` once the
        // offer ends (the client answers the pending elicitation with `cancel`
        // itself).
        cancelPromptsAwaitingResumableTaskGraphOffer(sessionID: sessionID, epoch: session.epoch)
        let cancelledPromptID = await host.cancelPrompt(in: session.slotID) { promptID in
            promptID == workflowPromptID
        }
        cancelledTask?.cancel()
        updateLiveSession(id: sessionID, epoch: session.epoch) { live in
            if let cancelledTaskPromptID, live.activePromptTaskID == cancelledTaskPromptID {
                live.activePromptTask = nil
                live.activePromptTaskID = nil
            }
            if let cancelledPromptID, live.activeWorkflowPromptID == cancelledPromptID {
                live.activeWorkflowPromptID = nil
            }
        }
        if let cancelledPromptID {
            await host.stopTelegramTurnIfReserved(cancelledPromptID, in: session.slotID)
        }
        await clearACPPlanBrainstorming(sessionID: sessionID, epoch: session.epoch)
        await stopAwaitedAgents(awaitedAgentIDs, of: session)
        await writer.sendResultIfRequest(id: id, result: .object([:]))
    }

    public func close(id: JSONValue?, params: [String: Any]) async throws {
        try ensureNotShutDown()
        guard let sessionID = Self.sessionID(from: params) else {
            throw ACPError.invalidParams("session/close requires params.sessionId.")
        }
        await closeACPSession(sessionID: sessionID)
        // `closeACPSession` suspends: a shutdown landing there already failed all
        // pending requests, so do not write a late reply.
        try ensureNotShutDown()
        await writer.sendResultIfRequest(id: id, result: .object([:]))
    }

    /// `session/delete` of ACP v1: ends the session as `session/close` does
    /// when the bridge runs it (``closeACPSession(sessionID:)``, the same path), then
    /// deletes, in every project, the saved sessions of its id that ACP saved
    /// by itself (``deleteAutosavedSessions(sessionID:)``). A session id that
    /// is unknown, already deleted, or has nothing saved answers `{}` too; a
    /// saved session that cannot be removed answers with the error. The saved
    /// sessions of the id that the user saved with `/sessions` stay.
    func deleteSession(id: JSONValue?, params: [String: Any]) async throws {
        try ensureNotShutDown()
        guard let sessionID = Self.sessionID(from: params) else {
            throw ACPError.invalidParams("session/delete requires params.sessionId.")
        }
        // The entry is dropped before the files: no save of this incarnation
        // can write its file again once they are gone. A restore of this id
        // that is still opening is fenced too, before the files go: it answers
        // the error of a closed session and does not write the deleted
        // conversation back. It keeps the id claimed until it unwinds, so no
        // second restore starts meanwhile.
        invalidateSessionRestore(sessionID)
        if sessions[sessionID] != nil {
            await closeACPSession(sessionID: sessionID)
        }
        var deletionError: Error?
        do {
            try await deleteAutosavedSessions(sessionID: sessionID)
        } catch {
            deletionError = error
        }
        try ensureNotShutDown()
        if let deletionError {
            throw deletionError
        }
        await writer.sendResultIfRequest(id: id, result: .object([:]))
    }

    /// Ends the session `sessionID` for `session/close` and
    /// `session/delete` of ACP v1, up to their reply
    /// (``tearDownSession(_:)``).
    func closeACPSession(sessionID: String) async {
        // A restore of this id that is still opening is fenced too, and before
        // any suspension: it answers the error of a closed session instead of
        // publishing an incarnation whose slot this close never saw.
        invalidateSessionRestore(sessionID)
        await tearDownSession(sessionID)
    }

    /// Ends whatever the bridge runs for `sessionID`: the live incarnation, if
    /// any, is dropped before any suspension and retired in the host, its
    /// prompts and lifecycle operations are cancelled and drained, its MCP
    /// servers released, and its slot closed with its runner session. ACP v2
    /// calls it once the work of the session has ended
    /// (`ZenCODEACPBridge+SessionClosingV2.swift`).
    func tearDownSession(_ sessionID: String) async {
        // Drop the session before any suspension so a prompt finishing
        // concurrently cannot restore it through refreshSessionStateIfAvailable.
        // In the same step the host retires the incarnation: its controller is
        // fenced and nothing more is reserved on its slot (no `session/prompt`
        // served late, no turn the slot's Telegram channel reads meanwhile),
        // while the slot itself lives until the drains below are done.
        let closedSession = sessions.removeValue(forKey: sessionID)
        if let closedSession {
            dropMCPComposition(sessionID: sessionID, epoch: closedSession.epoch)
            host.retireIncarnation(in: closedSession.slotID, controller: closedSession.controller)
        }
        // A cancelled prompt waits for no agent of a session that is gone.
        foregroundDidChange()
        closedSession?.subAgentObserver?.task.cancel()
        closedSession?.taskGraphObserver?.cancel()
        // Withdraw the startup offer of old task graphs before anything
        // suspends: its pending `session/request_permission` returns, so the
        // offer ends as Start fresh and the prompts waiting for it can be
        // drained below.
        let cancelledTaskGraphOffer = closedSession.flatMap {
            cancelResumableTaskGraphOffer(sessionID: sessionID, epoch: $0.epoch)
        }
        // Snapshot before the first suspension. Teardown below awaits several
        // collaborators; a session recreated with this id during that window
        // owns different prompt handlers and must not hold this close hostage.
        let promptHandlersToDrain = promptHandlerTokensSnapshot(sessionID: sessionID)
        await permissionBroker.removeCachedDecisions(sessionID: sessionID)
        await closedSession?.subAgentObserver?.task.value
        await closedSession?.subAgentWriter?.value
        await closedSession?.taskGraphObserver?.value
        await closedSession?.promptUpdatePipeline?.drain()
        for (childID, pipeline) in closedSession?.childPipelines ?? [:] {
            await pipeline.drain()
            // The text it had accepted, which nothing else writes once the
            // session is gone.
            for update in pipeline.buffer.flushAll() {
                await writer.sendSessionUpdate(sessionID: childID, update: update)
            }
        }
        if let childIDs = closedSession?.childSessions.sessionIDs.values, !childIDs.isEmpty {
            await writer.endChildSessions(Set(childIDs), of: sessionID)
        }
        closedSession?.activePromptTask?.cancel()
        if let closedEpoch = closedSession?.epoch {
            // Invalidate the lifecycle work bound to the incarnation we are
            // closing: a `set_model`, `set_config_option` or restore suspended
            // inside the runner must not complete, re-create the session in the
            // backend, and answer success for a session that is now gone.
            invalidateLifecycleOperations(sessionID: sessionID, epoch: closedEpoch)
            // The MCP servers this session provided are torn down with it.
            // Registrations owned by other sessions or with no session
            // ownership (borrowed/non-ACP installs) survive untouched.
            await sessionRunner.releaseSessionMCPOwnership(sessionID: sessionID, epoch: closedEpoch)
        }
        // The withdrawn offer ends before the drain: nothing of it reaches the
        // wire after this close's reply, and the prompts it held wake up.
        await cancelledTaskGraphOffer?.value
        // Quiesce the ACP prompt wrapper before anything else can answer: with
        // the backend turn already cancelled above, its unwind — the buffered
        // update flush, the snapshot refresh and the `cancelled` reply — is
        // guaranteed to finish, and it belongs on the wire strictly before this
        // close's own reply. The runner's `closeSession` below additionally
        // waits for the backend-side prompt tasks it owns.
        await waitForPromptHandlersToDrain(sessionID: sessionID, tokens: promptHandlersToDrain)
        // The host ends the incarnation and closes the runner session.
        // `AgentCoreSessionRunner` keys its state by session id, not ACP
        // incarnation: if a `session/load` recreated this id while the old
        // prompt wrapper was draining, closing the runner now would cancel the
        // new prompt as well. The host closes the runner session only while no
        // other slot runs the id, so the replacement owns the runner entry
        // from the moment it exists. An id the bridge never ran is closed in
        // the runner directly, as before.
        if let closedSession {
            await host.closeSlot(closedSession.slotID, runtimeSession: .close)
        } else if sessions[sessionID] == nil {
            await sessionRunner.closeSession(id: sessionID)
        }
        // Re-drop in case a racing handler re-created the entry while the
        // runner was closing the session.
        if let resurrected = sessions[sessionID],
           resurrected.epoch == closedSession?.epoch {
            sessions.removeValue(forKey: sessionID)
            dropMCPComposition(sessionID: sessionID, epoch: resurrected.epoch)
        }
    }
}
