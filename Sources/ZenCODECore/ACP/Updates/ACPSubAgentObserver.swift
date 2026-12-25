//
//  ACPSubAgentObserver.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 13/12/26.
//
//  Feeds the sub-agent rows of a session (`ACPSubAgentRowPresentation`) and
//  writes them.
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
        for await snapshots in stream {
            guard !Task.isCancelled else { return }
            await applySubAgentSnapshots(snapshots, isComplete: true, sessionID: sessionID, epoch: epoch)
            await writeSubAgentPresentation(sessionID: sessionID, epoch: epoch)
        }
    }

    /// Reads the sub-agents of the session now and applies them, so what
    /// follows finds the row of the execution that is running: the observer
    /// may not have reached it yet. Returns the agents that can still run.
    @discardableResult
    func refreshSubAgentRows(
        sessionID: String,
        epoch: UInt64
    ) async -> [DirectSubAgentRuntime.AgentSnapshot] {
        let snapshots = await sessionRunner.subAgentSnapshots()
        await applySubAgentSnapshots(snapshots, isComplete: false, sessionID: sessionID, epoch: epoch)
        return snapshots.filter { $0.rootSessionID == sessionID && $0.status != .closed }
    }

    /// Applies `snapshots` to the rows in one synchronous step, after the read
    /// of the task titles a new row needs.
    ///
    /// The runtime drops the events of an agent that is closed or interrupted
    /// while a tool runs, so no completion ever comes for that call: a call of
    /// its own row ends with the agent, as `failed`, and the ledger ignores
    /// whatever follows.
    private func applySubAgentSnapshots(
        _ snapshots: [DirectSubAgentRuntime.AgentSnapshot],
        isComplete: Bool,
        sessionID: String,
        epoch: UInt64
    ) async {
        guard let session = liveSession(id: sessionID, epoch: epoch) else { return }
        let snapshots = snapshots.filter { $0.rootSessionID == sessionID }
        var taskTitles: [String: String] = [:]
        if session.subAgentRows.needsTaskTitles(for: snapshots),
           let graph = try? await sessionRunner.taskGraphSnapshot(sessionID: sessionID) {
            taskTitles = Dictionary(graph.tasks.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        }
        guard liveSession(id: sessionID, epoch: epoch) != nil else { return }
        let interruptedAgentIDs = sessions[sessionID]?.subAgentRows.apply(
            snapshots,
            taskTitles: taskTitles,
            isComplete: isComplete
        ) ?? []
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
        guard session.subAgentRows.hasPendingUpdates else {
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
        while liveSession(id: sessionID, epoch: epoch) != nil,
              let pending = sessions[sessionID]?.subAgentRows.takeUpdate() {
            let isDelivered = await writeSessionPresentation([pending.update], sessionID: sessionID, epoch: epoch)
            guard liveSession(id: sessionID, epoch: epoch) != nil else { return }
            sessions[sessionID]?.subAgentRows.didWrite(pending, delivered: isDelivered)
            guard isDelivered else { return }
        }
        await presentBackgroundWork(sessionID: sessionID, epoch: epoch)
    }
}
