//
//  ACPSubAgentObserver.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 13/12/26.
//
//  Feeds the sub-agent rows of a session (`ACPSubAgentRowPresentation`) and its
//  child sessions (`ACPChildSessions`), and writes both.
//
//  A sub-agent keeps working after the prompt that started it ended or was
//  cancelled, so its row is followed until its final state by an observer of
//  the session's incarnation, as the plan is (see `ACPTaskGraphObserver.swift`),
//  and not by the prompt. The observer reads the runtime's snapshot stream; the
//  tool events and the shared chat add the activity.
//
//  Everything the sub-agents owe the client goes through one writer per
//  incarnation (``ZenCODEACPBridge/writeSubAgentPresentation(sessionID:epoch:)``):
//  it writes one update at a time, and builds a row's update only when its turn
//  comes. An update is therefore never older than one already written, whatever
//  order the events and the snapshots arrive in, the `tool_call` of a row or of
//  a call precedes its updates, and what is not written yet stays owed.
//
//  For a client that reads child sessions the writer takes everything that is
//  owed in one step: a row and the child it links to say the same thing. On ACP v2
//  it takes its place among the states of the session
//  (`ZenCODEACPBridge+SessionActivity.swift`) in the same step: a state that lists
//  a row or a child is always read while that is still true.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// The incarnation's observer of the sub-agent snapshots of one backend.
struct ACPSubAgentObserver: Sendable {
    /// The backend whose snapshots it reads (see
    /// ``AgentCoreSessionRunner/subAgentBackendGeneration``).
    let backendGeneration: UInt64
    let task: Task<Void, Never>
}

/// A turn of a delegated agent the runtime told the end of.
struct ACPEndedTurn: Sendable {
    let agentID: String
    let revision: UInt64
    let outcome: DirectSubAgentStreamEvent.Outcome
}

extension ZenCODEACPBridge {
    /// Starts the incarnation's observer once the backend exists, and replaces
    /// the one of a backend that is gone. Called when a prompt starts, before
    /// every tool call of the session's agent (an `agent.create` among them),
    /// and at every delegated tool event; it does nothing while the observer
    /// follows the current backend.
    func ensureSubAgentObserver(sessionID: String, epoch: UInt64) async {
        let generation = await sessionRunner.subAgentBackendGeneration
        func needsObserver() -> Bool {
            guard let session = liveSession(id: sessionID, epoch: epoch) else { return false }
            return session.subAgentObserver?.backendGeneration != generation
        }
        // Checked again after the subscription: of two callers only one starts
        // the observer, and the stream of the other ends with its reference.
        guard needsObserver(),
              let stream = await sessionRunner.existingSubAgentSnapshotEvents(rootSessionID: sessionID),
              needsObserver() else { return }
        let replaced = sessions[sessionID]?.subAgentObserver
        replaced?.task.cancel()
        let task = Task(name: "ZenCODE.ACP.sub-agent-observer") { [weak self] in
            await replaced?.task.value
            await self?.followSubAgents(in: stream, sessionID: sessionID, epoch: epoch)
        }
        sessions[sessionID]?.subAgentObserver = ACPSubAgentObserver(backendGeneration: generation, task: task)
    }

    private func followSubAgents(
        in stream: AsyncStream<[DirectSubAgentRuntime.AgentSnapshot]>,
        sessionID: String,
        epoch: UInt64
    ) async {
        guard liveSession(id: sessionID, epoch: epoch) != nil else { return }
        sessions[sessionID]?.subAgentRows.sourceDidChange()
        sessions[sessionID]?.childSessions.sourceDidChange()
        for await snapshots in stream {
            guard !Task.isCancelled else { return }
            await applySubAgentSnapshots(snapshots, isComplete: true, sessionID: sessionID, epoch: epoch)
            await writeSubAgentPresentation(sessionID: sessionID, epoch: epoch)
        }
    }

    /// Reads the sub-agents of the session now and applies them, so what
    /// follows finds the row of the execution that is running: the observer
    /// may not have reached it yet. `endedTurn` is the turn the runtime tells the
    /// end of, if any. Returns the agents that can still run.
    @discardableResult
    func refreshSubAgentRows(
        sessionID: String,
        epoch: UInt64,
        endedTurn: ACPEndedTurn? = nil
    ) async -> [DirectSubAgentRuntime.AgentSnapshot] {
        let snapshots = await sessionRunner.subAgentSnapshots()
        await applySubAgentSnapshots(
            snapshots, endedTurn: endedTurn, isComplete: false, sessionID: sessionID, epoch: epoch
        )
        return snapshots.filter { $0.rootSessionID == sessionID && $0.status != .closed }
    }

    /// Applies `snapshots` to the child sessions and to the rows, which link to
    /// them, in one synchronous step, after the read of the task titles a new
    /// one needs. The turn of a child and the row of the same execution end in
    /// that step, whoever tells the end first: the snapshots, or `endedTurn`.
    /// `goneAgentIDs` are agents the runtime does not have any more, which only a
    /// complete snapshot says by itself.
    ///
    /// The runtime drops the events of an agent that is closed or interrupted
    /// while a tool runs, so no completion ever comes for that call: a call of
    /// its own row ends with the agent, as `failed`, and the ledger ignores
    /// whatever follows.
    func applySubAgentSnapshots(
        _ snapshots: [DirectSubAgentRuntime.AgentSnapshot],
        endedTurn: ACPEndedTurn? = nil,
        goneAgentIDs: Set<String> = [],
        isComplete: Bool,
        sessionID: String,
        epoch: UInt64
    ) async {
        guard let session = liveSession(id: sessionID, epoch: epoch) else { return }
        let snapshots = snapshots.filter { $0.rootSessionID == sessionID }
        var taskTitles: [String: String] = [:]
        if session.subAgentRows.needsTaskTitles(for: snapshots)
            || exposesChildSessions && session.childSessions.needsTaskTitles(for: snapshots),
           let graph = try? await sessionRunner.taskGraphSnapshot(sessionID: sessionID) {
            taskTitles = Dictionary(graph.tasks.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        }
        guard liveSession(id: sessionID, epoch: epoch) != nil else { return }
        // An agent without a child session has its row alone, which the snapshots
        // end. And the end of a turn can be told after the next one began, when the
        // snapshots ended it already.
        let endedTurn = endedTurn.flatMap { turn in
            sessions[sessionID]?.childSessions.shows(turn.revision, ofAgent: turn.agentID) == true ? turn : nil
        }
        if exposesChildSessions {
            let modelNames = modelNames(for: snapshots, sessionID: sessionID)
            if let endedTurn {
                sessions[sessionID]?.childSessions.endTurn(of: endedTurn.agentID, endedTurn.outcome)
            }
            sessions[sessionID]?.childSessions.apply(
                snapshots,
                goneAgentIDs: goneAgentIDs,
                taskTitles: taskTitles,
                modelNames: modelNames,
                isComplete: isComplete
            )
        }
        let childSessionIDs = sessions[sessionID]?.childSessions.sessionIDs ?? [:]
        var runningRevisions = sessions[sessionID]?.childSessions.runningRevisions ?? [:]
        if let endedTurn {
            // Its row ends below, for the reason the runtime gives.
            runningRevisions[endedTurn.agentID] = endedTurn.revision
        }
        let interruptedAgentIDs = sessions[sessionID]?.subAgentRows.apply(
            snapshots,
            goneAgentIDs: goneAgentIDs,
            taskTitles: taskTitles,
            childSessionIDs: childSessionIDs,
            runningRevisions: runningRevisions,
            isComplete: isComplete
        ) ?? []
        if let endedTurn {
            sessions[sessionID]?.subAgentRows.endRow(
                ofAgent: endedTurn.agentID, revision: endedTurn.revision, outcome: endedTurn.outcome
            )
        }
        for agentID in interruptedAgentIDs {
            for id in sessions[sessionID]?.delegatedToolCalls.finishOpenCalls(of: agentID) ?? [] {
                sessions[sessionID]?.subAgentRows.enqueue(.object([
                    "sessionUpdate": .string("tool_call_update"),
                    "toolCallId": .string(id),
                    "status": .string("failed"),
                ]), agentID: agentID)
            }
        }
    }

    /// Writes everything the session's sub-agents owe the client, and returns
    /// once what was owed at the call is written.
    func writeSubAgentPresentation(sessionID: String, epoch: UInt64) async {
        guard let session = liveSession(id: sessionID, epoch: epoch) else { return }
        let previous = session.subAgentWriter
        guard session.subAgentRows.hasPendingUpdates || session.childSessions.hasMessages else {
            // Another caller may be writing it right now.
            await previous?.value
            return
        }
        let writer = Task(name: "ZenCODE.ACP.sub-agent-writer") {
            await previous?.value
            await writePendingSubAgentUpdates(sessionID: sessionID, epoch: epoch)
        }
        sessions[sessionID]?.subAgentWriter = writer
        await writer.value
    }

    /// The body of the incarnation's writer: only one runs at a time.
    private func writePendingSubAgentUpdates(sessionID: String, epoch: UInt64) async {
        guard !exposesChildSessions else {
            while let batch = enqueuePendingSubAgentUpdates(sessionID: sessionID, epoch: epoch) {
                await batch.value
            }
            return
        }
        while liveSession(id: sessionID, epoch: epoch) != nil,
              let pending = sessions[sessionID]?.subAgentRows.takeUpdate() {
            let isDelivered = await writeSessionPresentation([pending.update], sessionID: sessionID, epoch: epoch)
            guard liveSession(id: sessionID, epoch: epoch) != nil else { return }
            sessions[sessionID]?.subAgentRows.didWrite(pending, delivered: isDelivered)
            guard isDelivered else { return }
        }
    }

    /// Takes what the sub-agents of a session with child sessions owe, gives it its
    /// place among the states, and then the state that follows from it when the
    /// background changed (on ACP v2 alone), all without suspending. Returns the
    /// task that writes the last of it; `nil` when nothing is owed.
    ///
    /// The child sessions go first: a row links to a child that is announced.
    private func enqueuePendingSubAgentUpdates(sessionID: String, epoch: UInt64) -> Task<Void, Never>? {
        guard liveSession(id: sessionID, epoch: epoch) != nil else { return nil }
        let messages = sessions[sessionID]?.childSessions.takeMessages() ?? []
        var updates: [JSONValue] = []
        while let pending = sessions[sessionID]?.subAgentRows.takeUpdate() {
            sessions[sessionID]?.subAgentRows.didWrite(pending, delivered: true)
            updates.append(pending.update)
        }
        guard !messages.isEmpty || !updates.isEmpty else { return nil }
        let batch = enqueueInActivityOrder(sessionID: sessionID, epoch: epoch) { [self, updates] _ in
            await write(messages, sessionID: sessionID, epoch: epoch)
            if !updates.isEmpty {
                await writeSessionPresentation(updates, sessionID: sessionID, epoch: epoch)
            }
        }
        let toolCalls = sessions[sessionID]?.subAgentRows.detachedToolCalls ?? []
        let children = sessions[sessionID]?.childSessions.backgroundSessions ?? []
        let state = changeActivity(sessionID: sessionID, epoch: epoch) { activity in
            let didChangeRows = activity.setDetachedToolCalls(toolCalls)
            return activity.setBackgroundSessions(children) || didChangeRows
        }
        return state ?? batch
    }
}
