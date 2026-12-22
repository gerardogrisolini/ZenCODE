//
//  DirectSubAgentRuntime+AgentEnding.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import ToolCore

extension DirectSubAgentRuntime {
    // MARK: - End of an agent

    /// Takes over, for the exit whose synchronous write is stopping `agent`
    /// (closed, failed, cancelled, interrupted, shut down), the end of its
    /// role when `agent` is a delegated coordinator whose end no other exit
    /// took over yet: sets ``AgentRecord/coordinationEnding`` and records the
    /// end as in progress (``endingDelegatedCoordinatorIDs``). Returns whether
    /// this exit took it over and so owes ``endDelegatedCoordination(of:)``;
    /// `false` for any other agent.
    ///
    /// Each exit decides it once, in the write that stops the agent, so exits
    /// racing each other (a failure and an `agent.close`, a cancellation and
    /// the close that caused it) end the role exactly once.
    func takeOverCoordinationEnd(of agent: inout AgentRecord) -> Bool {
        guard agent.isDelegatedCoordinator, !agent.coordinationEnding else {
            return false
        }
        agent.coordinationEnding = true
        endingDelegatedCoordinatorIDs.insert(agent.id)
        return true
    }

    /// Releases what is keyed by the stopped `agent`, then shuts its backend
    /// down: its seat in the shared chat; its recall state, keyed by its own
    /// session id (delegated turns receive automatic recall, and the runtime
    /// recreates sub-agents freely, so a new one must not inherit a paused
    /// recall budget from the incarnation it replaces); and the borrowed
    /// `agent.*` surface.
    func shutDownBackend(of agent: AgentRecord) async {
        await sharedChat.unregisterParticipant(id: agent.id, roomID: agent.rootSessionID)
        await MemoryTurnCoordinator.shared.discard(sessionID: agent.sessionID)
        await agent.backend.updateBorrowedSubAgentToolExecutor(nil)
        await agent.backend.shutdown()
    }

    /// Ends the backend and the session of the stopped `agent`, the last step
    /// of every exit once its task attempt is settled:
    /// - a delegated coordinator whose end this exit took over
    ///   (`endsCoordination`, from ``takeOverCoordinationEnd(of:)``) ends its
    ///   role (``endDelegatedCoordination(of:)``), returning the sub-agents
    ///   that closed;
    /// - a delegated coordinator whose end another exit took over is left to
    ///   that exit;
    /// - any other agent shuts its backend down, and only then is its session
    ///   unregistered: a child without a task is registered as delegated for
    ///   the life of its backend.
    @discardableResult
    func endBackendAndSession(
        of agent: AgentRecord,
        endsCoordination: Bool
    ) async -> [AgentSnapshot] {
        if agent.isDelegatedCoordinator {
            guard endsCoordination else {
                return []
            }
            return await endDelegatedCoordination(of: agent)
        }
        await shutDownBackend(of: agent)
        if let taskOrchestrator {
            await taskOrchestrator.unregisterDelegatedSession(
                executionSessionID: agent.sessionID
            )
        }
        return []
    }

    /// Ends the role of the delegated coordinator `coordinator`, stopped
    /// (closed or failed) by the exit that took that end over
    /// (``takeOverCoordinationEnd(of:)``), its only caller:
    /// 1. closes, as `agent.close` does, every sub-agent it created that is
    ///    not closed yet (working, queued, idle, or in standby; an active task
    ///    attempt is cancelled). Its backend still runs, but being stopped it
    ///    creates no further sub-agent: the forwarded `agent.create`
    ///    re-checks it;
    /// 2. shuts its backend down (``shutDownBackend(of:)``);
    /// 3. unregisters its session, which also removes its reservation: the
    ///    root session owns its task graph and creates sub-agents again. Only
    ///    now, as an unregistered session whose backend were still alive could
    ///    open a private task graph;
    /// 4. completes the end (``completeDelegatedCoordinationEnd(of:closedSubAgents:)``),
    ///    waking the exits that wait for it.
    ///
    /// Returns the snapshots of the sub-agents it closed, in creation order.
    /// Does nothing unless the end of `coordinator` is in progress: neither
    /// while it is the active coordinator, nor once its end is complete.
    @discardableResult
    func endDelegatedCoordination(of coordinator: AgentRecord) async -> [AgentSnapshot] {
        guard coordinator.isDelegatedCoordinator,
              endingDelegatedCoordinatorIDs.contains(coordinator.id) else {
            return []
        }
        // Re-reading the registry each time skips the sub-agents closed
        // meanwhile by another path.
        var visitedIDs: Set<String> = []
        var closed: [AgentSnapshot] = []
        while let subAgent = delegatedSubAgents(of: coordinator.id).values
            .filter({ $0.status != .closed && !visitedIDs.contains($0.id) })
            .min(by: Self.agentSortOrder) {
            visitedIDs.insert(subAgent.id)
            await closeAgent(id: subAgent.id)
            var closedRecord = agents[subAgent.id] ?? subAgent
            if agents[subAgent.id] == nil {
                // Already pruned from the bounded terminal history.
                closedRecord.status = .closed
            }
            closed.append(snapshot(from: closedRecord))
        }
        await shutDownBackend(of: coordinator)
        if let taskOrchestrator {
            await taskOrchestrator.unregisterDelegatedSession(
                executionSessionID: coordinator.sessionID
            )
        }
        completeDelegatedCoordinationEnd(of: coordinator.id, closedSubAgents: closed)
        return closed
    }

    /// Records the end of the role of the delegated coordinator
    /// `coordinatorID` as complete, with the sub-agents it closed, and wakes
    /// the exits waiting for it (``awaitDelegatedCoordinationEnd(of:)``).
    func completeDelegatedCoordinationEnd(
        of coordinatorID: String,
        closedSubAgents: [AgentSnapshot]
    ) {
        mutateAgent(coordinatorID) { $0.coordinationEndClosedSubAgents = closedSubAgents }
        endingDelegatedCoordinatorIDs.remove(coordinatorID)
        signalWakeWaiters()
    }

    /// The longest an exit waits for the end of a delegated coordinator's
    /// role that another exit took over. A safety net only: the completion of
    /// that end wakes the wait.
    static let delegatedCoordinationEndTimeout: Duration = .seconds(60)

    /// Waits until the end of the role of the delegated coordinator
    /// `coordinatorID`, which another exit took over, is complete. The wait
    /// suspends without holding the actor, so that exit keeps progressing.
    ///
    /// Returns the sub-agents that end closed (none once the record is gone),
    /// at once when no end of it is in progress, or `nil` when
    /// ``delegatedCoordinationEndTimeout`` elapsed or the wait was cancelled
    /// before the end completed.
    func awaitDelegatedCoordinationEnd(of coordinatorID: String) async -> [AgentSnapshot]? {
        let clock = ContinuousClock()
        let deadline = clock.now + Self.delegatedCoordinationEndTimeout
        while true {
            // Read together with the state checked below: a completion that
            // lands during the wait makes it return at once.
            let wakeGeneration = currentWakeGeneration
            guard endingDelegatedCoordinatorIDs.contains(coordinatorID) else {
                return agents[coordinatorID]?.coordinationEndClosedSubAgents ?? []
            }
            let now = clock.now
            guard now < deadline else {
                return nil
            }
            do {
                try await waitForWake(after: wakeGeneration, upTo: now.duration(to: deadline))
            } catch {
                return nil
            }
        }
    }
}
