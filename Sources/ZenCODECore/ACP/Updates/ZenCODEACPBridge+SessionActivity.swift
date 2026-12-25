//
//  ZenCODEACPBridge+SessionActivity.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  The `state_update` notifications of ACP v2: what a session is doing, in the
//  foreground and in the background. Nothing here writes on a v1 connection.
//
//  Foreground work is a `session/prompt` turn or a turn from the linked
//  Telegram chat. Only one runs at a time (``ACPSessionActivity/begin(_:)``),
//  and its end is a state of its own: the next one waits for it. The host's
//  reservation is not enough for that, because a cancellation releases it at
//  once, while the cancelled turn still winds down.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODEACPBridge {
    /// Changes the activity of the live incarnation `epoch` of `sessionID` in
    /// one synchronous step, and writes the new state when `change` says that
    /// the client is owed one. Returns once it is written.
    ///
    /// The states are written in the order of the changes, each as it was at
    /// its change: one writer per incarnation, as for the sub-agents' rows.
    func presentActivity(
        sessionID: String,
        epoch: UInt64,
        _ change: (inout ACPSessionActivity) -> Bool
    ) async {
        observeTerminalsIfNeeded(sessionID: sessionID, epoch: epoch)
        await changeActivity(sessionID: sessionID, epoch: epoch, change)?.value
    }

    /// ``presentActivity(sessionID:epoch:_:)`` without waiting: the task that
    /// writes the new state, whose place among the states is taken when this
    /// returns; `nil` when the client is owed none.
    func changeActivity(
        sessionID: String,
        epoch: UInt64,
        _ change: (inout ACPSessionActivity) -> Bool
    ) -> Task<Void, Never>? {
        guard protocolVersion == .v2, let session = liveSession(id: sessionID, epoch: epoch) else { return nil }
        var activity = session.activity
        let isOwed = change(&activity)
        sessions[sessionID]?.activity = activity
        guard isOwed else { return nil }
        let update = activity.update
        return enqueueInActivityOrder(sessionID: sessionID, epoch: epoch) { writer in
            await writer.sendSessionUpdate(sessionID: sessionID, update: update)
        }
    }

    /// Runs `write` after every state already owed to the client, and before
    /// every later one. Its place is taken before the first suspension.
    func writeInActivityOrder(
        sessionID: String,
        epoch: UInt64,
        _ write: @escaping @Sendable (ACPWriter) async -> Void
    ) async {
        await enqueueInActivityOrder(sessionID: sessionID, epoch: epoch, write)?.value
    }

    /// ``writeInActivityOrder(sessionID:epoch:_:)`` without waiting for `write`,
    /// whose place is taken when this returns. `nil` when the incarnation is no
    /// longer the live one, and nothing is written.
    ///
    /// Every write waits for the one before it, and a delegated agent waits for
    /// some of them: `write` must not wait for a turn, for an answer of the
    /// client, or for the end of the session.
    func enqueueInActivityOrder(
        sessionID: String,
        epoch: UInt64,
        _ write: @escaping @Sendable (ACPWriter) async -> Void
    ) -> Task<Void, Never>? {
        guard let session = liveSession(id: sessionID, epoch: epoch) else { return nil }
        let previous = session.activityWriter
        let task = Task(name: "ZenCODE.ACP.activity-writer") { [writer] in
            await previous?.value
            await write(writer)
        }
        sessions[sessionID]?.activityWriter = task
        return task
    }

    /// Reports what the session is doing now, whether or not it changed: every
    /// child session and every row, then every terminal in the background, then
    /// the state of the children, and the session's own last: a state names only
    /// what was reported before it. For a client that resumes the session.
    ///
    /// The rows go through the one writer of the session's rows, so a row that
    /// reached its final state meanwhile is not reported as running again.
    func presentCurrentActivity(sessionID: String, epoch: UInt64) async {
        guard protocolVersion == .v2, liveSession(id: sessionID, epoch: epoch) != nil else { return }
        sessions[sessionID]?.childSessions.repeatAnnouncements()
        sessions[sessionID]?.subAgentRows.repeatDetachedToolCalls()
        await writeSubAgentPresentation(sessionID: sessionID, epoch: epoch)
        if liveSession(id: sessionID, epoch: epoch) != nil {
            sessions[sessionID]?.terminals.repeatAll()
        }
        await writeTerminals(sessionID: sessionID, epoch: epoch)
        if liveSession(id: sessionID, epoch: epoch) != nil {
            sessions[sessionID]?.childSessions.repeatStates()
        }
        await writeSubAgentPresentation(sessionID: sessionID, epoch: epoch)
        await presentActivity(sessionID: sessionID, epoch: epoch) { _ in true }
    }

    // MARK: - Foreground

    /// Starts the foreground work `work` of the session of `controller`, a turn
    /// no `session/prompt` asked for, once the previous one has ended.
    /// `false` when the session closed meanwhile, or is closing.
    func beginForegroundWork(_ work: UUID, of controller: ChatSessionController) async -> Bool {
        guard protocolVersion == .v2 else { return true }
        guard let session = liveSession(of: controller) else { return false }
        let (sessionID, epoch) = (session.id, session.epoch)
        await waitForForeground {
            sessions[sessionID]?.epoch != epoch || isClosing(sessionID) || isForegroundFree(sessionID)
        }
        guard liveSession(id: sessionID, epoch: epoch) != nil, !isClosing(sessionID) else { return false }
        await presentActivity(sessionID: sessionID, epoch: epoch) { $0.begin(work) }
        return true
    }

    /// Whether no foreground work runs in the session.
    func isForegroundFree(_ sessionID: String) -> Bool {
        sessions[sessionID]?.activity.foregroundWork == nil
    }

    /// Ends the foreground work `work`: what it still owes the client is
    /// written first, then the idle state, and only then the next work starts.
    /// `toolCalls` are the calls the work showed: the ones it leaves unfinished
    /// get a final status.
    ///
    /// Work that a close cancelled ends here too: the session stays live until
    /// then.
    func endForegroundWork(
        _ work: UUID,
        sessionID: String,
        epoch: UInt64,
        stop: ACPSessionActivity.Stop,
        toolCalls: ACPPresentedToolCalls? = nil
    ) async {
        guard protocolVersion == .v2 else { return }
        await settleUserMessages(sessionID: sessionID, epoch: epoch)
        // The agents the work started are in the background list from its end,
        // and the observer follows them from here on.
        await ensureSubAgentObserver(sessionID: sessionID, epoch: epoch)
        await refreshSubAgentRows(sessionID: sessionID, epoch: epoch)
        await writeSubAgentPresentation(sessionID: sessionID, epoch: epoch)
        // So are the processes it started.
        await writeTerminals(sessionID: sessionID, epoch: epoch)
        let isCancelled = liveSession(id: sessionID, epoch: epoch)?.activity.isCancelled ?? true
        let status = if case .error = stop, !isCancelled { "failed" } else { "cancelled" }
        for id in toolCalls?.takeUnfinished() ?? [] {
            await writer.sendSessionUpdate(sessionID: sessionID, update: .object([
                "sessionUpdate": .string("tool_call_update"),
                "toolCallId": .string(id),
                "status": .string(status),
            ]))
        }
        await presentActivity(sessionID: sessionID, epoch: epoch) { $0.end(work, stop) }
        foregroundDidChange()
    }

    // MARK: - Tool calls and permissions

    /// Follows a tool call of the session's own agent the client was told of:
    /// it started (`isRunning`), or it ended. While it waits for sub-agents
    /// they are not in the background.
    func foregroundToolCallDidChange(
        _ toolCall: DirectAgentToolCall,
        isRunning: Bool,
        sessionID: String,
        epoch: UInt64
    ) async {
        guard protocolVersion == .v2 else { return }
        var awaitedAgentIDs: Set<String>?
        if DirectSubAgentRuntime.canonicalSubAgentToolName(for: toolCall.name) == "agent.wait" {
            // Read also when the wait ends: an agent that has finished gets its
            // final state now, instead of going back to the background first.
            let agents = await refreshSubAgentRows(sessionID: sessionID, epoch: epoch)
            await writeSubAgentPresentation(sessionID: sessionID, epoch: epoch)
            if isRunning {
                awaitedAgentIDs = Self.agentIDs(awaitedBy: toolCall, among: agents)
            }
        }
        if !isRunning {
            // A process the call started is in the background list from its end.
            await writeTerminals(sessionID: sessionID, epoch: epoch)
        }
        await presentActivity(sessionID: sessionID, epoch: epoch) { activity in
            let didChangeBackground = activity.setAwaitedAgentIDs(awaitedAgentIDs, by: toolCall.id)
            return updateBlock(of: &activity, sessionID: sessionID) || didChangeBackground
        }
    }

    /// Follows a permission request of the session's own agent that is about to
    /// be written. One of a delegated agent does not block the foreground: it is
    /// the turn of that agent that waits.
    func foregroundWillAskPermission(_ request: AgentToolAuthorizationRequest) async {
        guard protocolVersion == .v2, request.delegatedIdentity == nil,
              let sessionID = request.sessionID,
              let epoch = sessions[sessionID]?.epoch else { return }
        await presentActivity(sessionID: sessionID, epoch: epoch) { activity in
            activity.willAskPermission(toolCallID: request.toolCallID)
            return updateBlock(of: &activity, sessionID: sessionID)
        }
    }

    /// Follows the end of a permission request of the session's own agent: the
    /// work goes on, unless something else still blocks it, and the call the
    /// user allowed runs. A v1 client is not told of it, as before.
    func foregroundDidAskPermission(
        _ request: AgentToolAuthorizationRequest,
        decision: ChatConsentDecision?
    ) async {
        guard protocolVersion == .v2, request.delegatedIdentity == nil,
              let sessionID = request.sessionID,
              let epoch = sessions[sessionID]?.epoch else { return }
        let isAllowed = decision == .allowOnce || decision == .allowAlways
        await presentActivity(sessionID: sessionID, epoch: epoch) { activity in
            activity.didAskPermission(toolCallID: request.toolCallID, isAllowed: isAllowed)
            return updateBlock(of: &activity, sessionID: sessionID)
        }
        // Through the pipeline of the turn, which refuses it once the turn was
        // cancelled: the call then gets its final status with the turn.
        guard isAllowed, let session = liveSession(id: sessionID, epoch: epoch),
              let pipeline = session.promptUpdatePipeline,
              session.promptPresentedToolCalls?.unfinished.contains(request.toolCallID) == true else { return }
        await pipeline.enqueue(.init(kind: .consume(.object([
            "sessionUpdate": .string("tool_call_update"),
            "toolCallId": .string(request.toolCallID),
            "status": .string("in_progress"),
        ])))).value
    }

    private func updateBlock(of activity: inout ACPSessionActivity, sessionID: String) -> Bool {
        activity.updateBlock(
            unfinishedToolCallIDs: sessions[sessionID]?.promptPresentedToolCalls?.unfinished ?? []
        )
    }

    /// The agents of `agents` that `toolCall`, an `agent.wait`, waits for: the
    /// ones it names, or every one with work to do.
    static func agentIDs(
        awaitedBy toolCall: DirectAgentToolCall,
        among agents: [DirectSubAgentRuntime.AgentSnapshot]
    ) -> Set<String> {
        let identifiers = Set(DirectSubAgentRuntime.requestedAgentIdentifiers(
            from: toolCall.argumentsObject.mapValues { JSONValue(jsonObject: $0) }
        ).map { $0.lowercased() })
        let awaited = agents.filter { agent in
            identifiers.isEmpty
                ? agent.status.isPending
                : [agent.id, agent.name, agent.taskID].compactMap { $0?.lowercased() }.contains(where: identifiers.contains)
        }
        return Set(awaited.map(\.id))
    }
}
