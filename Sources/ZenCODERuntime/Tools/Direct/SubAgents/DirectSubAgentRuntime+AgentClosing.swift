//
//  DirectSubAgentRuntime+AgentClosing.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import ToolCore

extension DirectSubAgentRuntime {
    /// Closes the agent of `rootSessionID` that `arguments` name, as
    /// `agent.close` does, and records the verdict they may carry. An agent
    /// already closed only takes the verdict: its close does not run again.
    public func closeAgent(
        arguments: [String: JSONValue],
        rootSessionID: String
    ) async throws -> String {
        guard let id = try resolveCloseTargetID(arguments: arguments, rootSessionID: rootSessionID) else {
            throw DirectSubAgentRuntimeError.missingArgument("id")
        }
        if let agent = agents[id], agent.status == .closed {
            return "Delegated sub-agent \(id) is already closed." + recordVerdict(arguments: arguments, of: agent)
        }
        guard let agent = try await closeRecord(id, where: { $0.rootSessionID == rootSessionID }) else {
            throw DirectSubAgentRuntimeError.missingArgument("id")
        }
        // A call that judges the result comes after `agent.wait` has delivered it.
        let report = Self.renderSnapshots(
            [snapshot(from: agent)],
            includeLatestOutput: Self.firstBool(["accepted"], in: arguments) == nil
        )
        return "Closed delegated sub-agent.\n" + report + recordVerdict(arguments: arguments, of: agent)
    }

    /// Records the `accepted` judgment of a closed `agent` on a model binding with a completed turn,
    /// once per agent and with the complexity of its task when it has one, and returns the line to
    /// add to the report, empty when there is nothing to say.
    private func recordVerdict(arguments: [String: JSONValue], of agent: AgentRecord) -> String {
        let recorder = UsageStatisticsRecorder.current
        guard recorder.isEnabled,
              let accepted = Self.firstBool(["accepted"], in: arguments),
              agent.completedExecutionRevision > 0,
              let profile = agent.profileName,
              let model = agent.configuredModelID else {
            return ""
        }
        // The live record: another call may have judged the agent while this one was closing it.
        if agents[agent.id]?.hasVerdict == true {
            return "\nVerdict already recorded for this agent."
        }
        guard let complexity = agent.taskComplexity
            ?? DirectTodoRuntime.firstInt(["complexity"], in: arguments) else {
            return "\nVerdict not recorded: call agent.close again with both accepted and complexity."
        }
        mutateAgent(agent.id) { $0.hasVerdict = true }
        recorder.recordVerdict(
            accepted: accepted,
            complexity: TaskRecord.clampedComplexity(complexity),
            model: model,
            profile: profile
        )
        return ""
    }

    @discardableResult
    public func closeAgent(id: String) async -> Bool {
        await closeAgent(id: id, where: { _ in true })
    }

    /// Closes the agent `id` of `rootSessionID` if there is a turn of it to
    /// cancel, as ``cancelAgentTurn(id:rootSessionID:)`` reads it: for an agent
    /// that ends with its turn, because it works on a task.
    ///
    /// Returns `false`, changing nothing, for one that rests. That is decided
    /// in the step that closes it, so a turn that ends meanwhile keeps its own
    /// end: closing the agent then would undo what it did.
    public func closeAgentIfWorking(id: String, rootSessionID: String) async -> Bool {
        await closeAgent(id: id, where: { $0.rootSessionID == rootSessionID && $0.hasTurnToCancel })
    }

    private func closeAgent(id: String, where predicate: (AgentRecord) -> Bool) async -> Bool {
        do {
            return try await closeRecord(id, where: predicate) != nil
        } catch {
            mutateAgent(id) { agent in
                agent.latestError = "Unable to close delegated task attempt: \(error.localizedDescription)"
                agent.updatedAt = .now
            }
            return false
        }
    }

    /// Closes the agent `id` and returns its closed record; `nil`, changing
    /// nothing, when there is none or `predicate` rejects its record, read in
    /// the same step that closes it.
    private func closeRecord(_ id: String, where predicate: (AgentRecord) -> Bool) async throws -> AgentRecord? {
        guard let closing = mutateAgent(id, where: predicate, { agent in
            let task = agent.revokeWorkLoop()
            agent.pendingPrompts.removeAll()
            agent.pendingRelease = false
            agent.status = .closed
            agent.latestError = nil
            agent.prepareForTerminalRetention()
            agent.updatedAt = .now
            let releasedReservation = takeTasklessDelegationReservation(from: &agent)
            return (agent: agent, task: task, releasedReservation: releasedReservation)
        }) else {
            return nil
        }
        defer { pruneTerminalAgentRecords() }

        let agent = closing.agent
        var taskCancellationError: (any Error)?
        if let taskID = agent.taskID,
           let attemptID = agent.taskAttemptID,
           let taskOrchestrator {
            do {
                _ = try await taskOrchestrator.cancelAttempt(
                    sessionID: agent.rootSessionID,
                    graphID: agent.taskGraphID,
                    taskID: taskID,
                    attemptID: attemptID,
                    reason: "Delegated sub-agent closed."
                )
            } catch {
                taskCancellationError = error
                // Annotates the current record: a close or prune during the await is kept.
                mutateAgent(id) { current in
                    current.latestError = "Closed delegated sub-agent, but unable to cancel task attempt: \(error.localizedDescription)"
                    current.updatedAt = .now
                }
            }
            await taskOrchestrator.unregisterExecutionScope(
                executionSessionID: agent.sessionID
            )
        }
        closing.task?.cancel()
        await endBackendAndSession(of: agent)
        await releaseTasklessDelegationReservation(closing.releasedReservation)

        if let taskCancellationError {
            throw taskCancellationError
        }
        return agent
    }

    /// Ends the backend and the session of the stopped `agent`, the last step
    /// of every exit once its task attempt is settled. Releases what is keyed
    /// by the agent: its seat in the shared chat; its recall state, keyed by its
    /// own session id (delegated turns receive automatic recall, and the runtime
    /// recreates sub-agents freely, so a new one must not inherit a paused
    /// recall budget from the incarnation it replaces); and the borrowed
    /// `agent.*` surface. Only once its backend has shut down is its session
    /// unregistered: a child without a task is registered as delegated for the
    /// life of its backend.
    func endBackendAndSession(of agent: AgentRecord) async {
        await sharedChat.unregisterParticipant(id: agent.id, roomID: agent.rootSessionID)
        await MemoryTurnCoordinator.shared.discard(sessionID: agent.sessionID)
        await agent.backend.updateBorrowedSubAgentToolExecutor(nil)
        await agent.backend.shutdown()
        if let taskOrchestrator {
            await taskOrchestrator.unregisterDelegatedSession(
                executionSessionID: agent.sessionID
            )
        }
    }
}
