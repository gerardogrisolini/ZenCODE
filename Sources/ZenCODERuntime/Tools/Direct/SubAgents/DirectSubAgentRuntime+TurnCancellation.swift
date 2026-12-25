//
//  DirectSubAgentRuntime+TurnCancellation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  The cancellation of a delegated agent's turn alone, which leaves the agent
//  open for the next prompt.
//

import Foundation

extension DirectSubAgentRuntime {
    /// What `agent.get` and `agent.wait` report of an agent left idle by the
    /// cancellation of its turn.
    package static let turnCancelledText = "Turn cancelled by the operator."

    /// Cancels the turn of the agent `id` and drops the prompts queued behind
    /// it. The agent keeps its backend and its session: once the turn is over
    /// it is idle, and the next prompt or live message starts a new one.
    ///
    /// Returns the execution that ends (``AgentSnapshot/executionRevision``), or
    /// `nil`, changing nothing, when there is no turn to cancel, or when the
    /// agent does not belong to `rootSessionID`, works on a task, or is a
    /// delegated coordinator: cancelling one of these two means closing it
    /// (``closeAgentIfWorking(id:rootSessionID:)``), since its task attempt or
    /// its role ends with its turn.
    ///
    /// It does not wait for the turn to end. A response that is already there
    /// wins, and the turn ends as completed. A queued agent takes its first
    /// prompt only to end that turn as cancelled, without calling the model,
    /// so a cancelled execution always has a revision, a start, and an end.
    public func cancelAgentTurn(id: String, rootSessionID: String) async -> UInt64? {
        guard let cancelled = mutateAgent(id, where: { agent in
            agent.rootSessionID == rootSessionID
                && agent.taskID == nil
                && !agent.isDelegatedCoordinator
                && agent.hasTurnToCancel
        }, { agent -> (turn: Task<Void, Never>?, executionRevision: UInt64) in
            agent.turnCancellationRequested = true
            agent.updatedAt = .now
            guard agent.isTurnInFlight else {
                // The loop may still be ending the previous turn: its task is
                // left alone.
                agent.pendingPrompts.removeSubrange(1...)
                return (nil, agent.executionRevision &+ 1)
            }
            agent.pendingPrompts.removeAll()
            // Not revoked: the loop owns its token until it has recorded the
            // end of the turn.
            return (agent.runTask, agent.executionRevision)
        }) else {
            return nil
        }
        cancelled.turn?.cancel()
        return cancelled.executionRevision
    }

    /// Throws `CancellationError` when the turn the work loop is about to run
    /// was cancelled.
    func requireTurnNotCancelled(agentID: String) throws {
        if agents[agentID]?.turnCancellationRequested == true {
            throw CancellationError()
        }
    }

    /// Records the end of a cancelled turn, leaving the agent as a completed
    /// one does: idle, its taskless reservation released. A prompt queued after
    /// the cancellation is new work, which keeps the reservation until its own
    /// end.
    func recordTurnCancellation(agentID: String) async {
        let reservation = mutateAgent(
            agentID,
            where: { $0.status != .closed }
        ) { agent -> (rootSessionID: String, reservationID: UUID)? in
            agent.endTurn()
            agent.resetActivityState()
            agent.updatedAt = .now
            guard agent.pendingPrompts.isEmpty else {
                agent.status = .queued
                return nil
            }
            agent.latestError = Self.turnCancelledText
            let reservation = takeTasklessDelegationReservation(from: &agent)
            // Pending until the reservation is released, as in
            // `recordCompletion`.
            agent.status = reservation == nil ? .idle : .running
            return reservation
        }
        await settleAgent(agentID, releasing: reservation ?? nil)
    }
}
