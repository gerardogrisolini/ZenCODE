//
//  DirectSubAgentRuntime+AgentClosing.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import ToolCore

extension DirectSubAgentRuntime {
    public func closeAgent(arguments: [String: JSONValue]) async throws -> String {
        guard let id = try resolveCloseTargetID(arguments: arguments),
              let closing = mutateAgent(id, { agent in
                  let task = agent.revokeWorkLoop()
                  agent.pendingPrompts.removeAll()
                  agent.pendingOperatorReplyFlags.removeAll()
                  agent.pendingRelease = false
                  agent.status = .closed
                  agent.latestError = nil
                  agent.prepareForTerminalRetention()
                  agent.updatedAt = .now
                  // Decided once, with the status change: whether this close
                  // ends the role of a delegated coordinator, or another exit
                  // (its failure or cancellation) already took that end over.
                  let endsCoordination = takeOverCoordinationEnd(of: &agent)
                  let releasedReservation = takeTasklessDelegationReservation(from: &agent)
                  return (
                      agent: agent,
                      task: task,
                      releasedReservation: releasedReservation,
                      endsCoordination: endsCoordination
                  )
              }) else {
            throw DirectSubAgentRuntimeError.missingArgument("id")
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
        let closedSubAgents = await endBackendAndSession(
            of: agent,
            endsCoordination: closing.endsCoordination
        )
        await releaseTasklessDelegationReservation(closing.releasedReservation)

        var coordinationEndText = ""
        if agent.isDelegatedCoordinator {
            if closing.endsCoordination {
                coordinationEndText = Self.delegatedCoordinationEndText(closedSubAgents: closedSubAgents)
            } else {
                // Another exit is ending its role: wait for that end, so that
                // when this call returns its sub-agents are closed and the root
                // session coordinates its task graph again.
                let endedSubAgents = await awaitDelegatedCoordinationEnd(of: agent.id)
                coordinationEndText = Self.earlierDelegatedCoordinationEndText(closedSubAgents: endedSubAgents)
            }
        }

        if let taskCancellationError {
            throw taskCancellationError
        }
        return "Closed delegated sub-agent.\n"
            + Self.renderSnapshots([snapshot(from: agent)], includeLatestOutput: true)
            + coordinationEndText
    }

    static let delegatedCoordinationEndedLine =
        "Delegated coordination ended: the root session coordinates its task graph again."

    /// The end of the `agent.close` output of a delegated coordinator whose
    /// role this close ended, closing `closedSubAgents`.
    static func delegatedCoordinationEndText(closedSubAgents: [AgentSnapshot]) -> String {
        var text = "\n" + delegatedCoordinationEndedLine
        if !closedSubAgents.isEmpty {
            text += "\nAlso closed the \(closedSubAgents.count) sub-agent(s) it created.\n"
                + renderSnapshots(closedSubAgents)
        }
        return text
    }

    /// The end of the `agent.close` output of a delegated coordinator whose
    /// role an earlier exit (its failure or cancellation) ended, closing
    /// `closedSubAgents`; `nil` when that end was still in progress as the
    /// close stopped waiting for it.
    static func earlierDelegatedCoordinationEndText(closedSubAgents: [AgentSnapshot]?) -> String {
        guard let closedSubAgents else {
            return "\nDelegated coordination is still ending: the coordinator stopped before this close "
                + "and its sub-agents are still being closed. The root session coordinates its task "
                + "graph again once that completes."
        }
        let text = "\n" + delegatedCoordinationEndedLine + "\nIts role had already ended when it stopped"
        guard !closedSubAgents.isEmpty else {
            return text + "."
        }
        return text + ", closing the \(closedSubAgents.count) sub-agent(s) it created.\n"
            + renderSnapshots(closedSubAgents)
    }
}
