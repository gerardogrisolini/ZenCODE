//
//  ZenCODEACPBridge+LiveSessionRestoration.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  The `session/load` and the `session/resume` of ACP v1 for a session that is
//  already live, and what they tell again of its child sessions.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODEACPBridge {
    /// Restores the live `session` as `setup` asks, and answers the request `id`.
    func restoreLiveSession(
        _ session: SessionState,
        with setup: ACPSessionSetup,
        id: JSONValue?,
        replayHistory: Bool,
        operation: UInt64
    ) async throws {
        let sessionID = session.id
        let failedServerNames = try await reconcileLiveSession(
            with: setup,
            sessionID: sessionID,
            epoch: session.epoch,
            operation: operation
        )
        try await applyInitialValuesV1(setup.initialValues, to: session, operation: operation)
        // ACP load/resume is a restore boundary even when the client reuses
        // an already-live id. Never infer an unfinished Planner exchange
        // from replayed chat history.
        await clearACPPlanBrainstorming(sessionID: sessionID, epoch: session.epoch)
        // The approval handshake is the controller's transient state: it
        // is cleared under the controller's lock, inside the fenced step.
        _ = updateLiveSession(id: sessionID, epoch: session.epoch) { live in
            live.controller.commitCommandState(ifToken: nil) { $0.pendingPlanApprovalPlanID = nil }
        }
        try ensureLifecycleOperationLive(operation)
        // The remaining replay belongs to the same fenced incarnation.
        if replayHistory {
            await writer.replayChildSessions(of: sessionID)
            // Asked before the history is read: a turn that ends in between left
            // its results there.
            let isTurnRunning = await isTurnRunning(in: session)
            if let snapshot = await sessionRunner.snapshotSession(id: sessionID) {
                try ensureLifecycleOperationLive(operation)
                await replaySessionHistory(snapshot, isLastTurnRunning: isTurnRunning)
            }
        }
        try ensureLifecycleOperationLive(operation)
        await writer.answerLoad(operation, of: sessionID, id: id, result: JSONValue(
            jsonObject: sessionLifecycleResult(sessionID: sessionID, includeSessionID: false)
        ))
        // The reply is written, so a close or shutdown that lands now owes
        // it nothing: a second response for the same id is never written,
        // and neither is an update for a session that is gone.
        guard isLifecycleOperationLive(operation) else {
            return
        }
        await presentUnavailableMCPServers(failedServerNames, sessionID: sessionID)
        // The title the session already has, once more for this restore;
        // a session without one is titled by its next prompt.
        if let title = liveSession(id: sessionID, epoch: session.epoch)?.sessionTitle {
            await sendSessionInfoUpdate(sessionID: sessionID, title: title)
        }
        // A restore of a live id is a new presentation boundary: the plan
        // the client shows again is the graph's, whatever this incarnation
        // had presented before.
        await publishTaskGraphPlan(sessionID: sessionID, epoch: session.epoch, force: true)
    }

    /// Whether a turn runs on the model in the live `session`, of a
    /// `session/prompt` or from Telegram.
    private func isTurnRunning(in session: SessionState) async -> Bool {
        if liveSession(id: session.id, epoch: session.epoch)?.activePromptTaskID != nil {
            return true
        }
        return await host.reservedPromptIsTelegramTurn(in: session.slotID)
    }

    /// Runs `restore`, which answers the request `id`, for a client that forgets
    /// the children of `session` when it asks: each is announced again before
    /// anything that names it, and as it is now after the answer. What it does and
    /// what can be sent for it is told only there: before the answer of a load it
    /// is history. The same goes for a request that fails, which is answered here:
    /// the client drops what it heard meanwhile.
    func restoringChildSessions(
        of session: SessionState,
        id: JSONValue?,
        isLoad: Bool,
        operation: UInt64,
        _ restore: () async throws -> Void
    ) async throws {
        guard exposesChildSessions else {
            try await restore()
            return
        }
        let closedAgentIDs = Set(session.childSessions.closedAgentIDs)
        // What the client was owed when it asked belongs to what it forgets.
        await writeSubAgentPresentation(sessionID: session.id, epoch: session.epoch)
        if isLoad {
            await writer.beginLoad(operation, of: session.id)
        } else {
            await writer.forgetChildSessions(of: session.id)
        }
        do {
            try await restore()
        } catch {
            await writer.failLoad(operation, of: session.id)
            await answerFailure(error, id: id)
        }
        updateChildSessions(sessionID: session.id, epoch: session.epoch) { children in
            children.repeatCurrent(except: closedAgentIDs)
        }
        await writeSubAgentPresentation(sessionID: session.id, epoch: session.epoch)
    }
}
