//
//  SessionTaskOrchestrator+Reservations.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore

extension SessionTaskOrchestrator {
    /// Atomically verifies that a taskless delegation can begin and leases it,
    /// preventing a graph from becoming active until it finishes or closes; this
    /// closes the gap between checking graph state and creating an agent in
    /// another actor.
    func reserveTasklessDelegations(
        sessionID rawSessionID: String,
        count: Int,
        requiresExclusiveAccess: Bool
    ) throws -> [UUID] {
        let sessionID = try requireRootAccess(rawSessionID)
        // The delegated coordinator's own reservation never conflicts with the
        // taskless sub-agents it creates.
        let existingReservations = tasklessDelegationReservations(
            excludingDelegatedCoordinatorOf: sessionID
        )
        if let activeGraphID = sessionStates[sessionID]?.graphs.values
            .first(where: { $0.state == .active })?.id {
            throw SessionTaskOrchestratorError.tasklessDelegationRequiresTaskID(activeGraphID)
        }
        guard count >= 0 else {
            throw SessionTaskOrchestratorError.invalidSnapshot("Taskless delegation reservation count cannot be negative.")
        }
        if requiresExclusiveAccess {
            guard existingReservations.isEmpty, count == 1 else {
                throw SessionTaskOrchestratorError.tasklessDelegationConflict
            }
        }

        let reservationIDs = (0..<count).map { _ in UUID() }
        if !reservationIDs.isEmpty {
            tasklessDelegationReservations[sessionID, default: []]
                .formUnion(reservationIDs)
        }
        return reservationIDs
    }

    /// Releases a taskless delegation reservation. A supervised root session
    /// may still call it: the runtime releases the reservations of the
    /// sub-agents it closes with the root session ID.
    func releaseTasklessDelegationReservation(
        sessionID rawSessionID: String,
        reservationID: UUID
    ) throws {
        let sessionID = try requireOwnerAccess(rawSessionID)
        removeTasklessDelegationReservation(reservationID, rootSessionID: sessionID)
    }

    func removeTasklessDelegationReservation(_ reservationID: UUID, rootSessionID: String) {
        guard var reservations = tasklessDelegationReservations[rootSessionID] else {
            return
        }
        reservations.remove(reservationID)
        if reservations.isEmpty {
            tasklessDelegationReservations.removeValue(forKey: rootSessionID)
        } else {
            tasklessDelegationReservations[rootSessionID] = reservations
        }
    }

    /// Atomically reserves the delegated coordinator of a root session: the
    /// session `executionSessionID` will own the root task graph, and the root
    /// will only supervise until
    /// ``unregisterDelegatedSession(executionSessionID:)`` removes it.
    ///
    /// The checks run in this order: the root must not be a delegated session
    /// (scoped or not), must not already have a delegated coordinator;
    /// `executionSessionID` must not already be registered as delegated, have
    /// an execution scope, or have task-graph state of its own; the root must
    /// have no non-terminal `/goal` workflow graph, which the root session
    /// drives, no graph with an active attempt, whose agent or direct work
    /// belongs to the root, and no other taskless delegation reservation.
    /// Every refusal is `permissionDenied`. An active graph, or a current
    /// graph that is not terminal, does not stop the reservation: the
    /// delegated coordinator takes it over, since its session resolves to the
    /// root's graphs. On success a taskless delegation reservation is inserted
    /// for the root and the session is registered as delegated with that
    /// reservation ID, which is returned. The registry is in-memory only.
    ///
    /// The reservation is kept as prescribed, but the role depends only on
    /// the registration (see ``DelegatedSession``): the reservation is
    /// excluded from every check, and its release by the runtime at the end
    /// of a turn has no effect.
    func reserveDelegatedCoordinator(
        rootSessionID rawRootSessionID: String,
        executionSessionID rawExecutionSessionID: String
    ) throws -> UUID {
        let rootSessionID = try normalizedSessionID(rawRootSessionID)
        let executionSessionID = try normalizedSessionID(rawExecutionSessionID)
        guard executionSessionID != rootSessionID else {
            throw SessionTaskOrchestratorError.permissionDenied(
                "A delegated coordinator session must differ from its root session."
            )
        }
        guard executionScopes[rootSessionID] == nil,
              delegatedSessions[rootSessionID] == nil else {
            throw SessionTaskOrchestratorError.permissionDenied(
                "Session '\(rootSessionID)' is a delegated sub-agent session and cannot create a delegated coordinator. Only the root session can delegate coordination of its task graph."
            )
        }
        if let coordinatorSessionID = delegatedCoordinatorSessionID(forRootSessionID: rootSessionID) {
            throw SessionTaskOrchestratorError.permissionDenied(
                "Session '\(rootSessionID)' already has delegated coordinator session '\(coordinatorSessionID)'. Close it with agent.close before creating another delegated coordinator."
            )
        }
        try requireNoDelegatedRegistrationConflict(
            executionSessionID: executionSessionID,
            refusing: [.delegatedCoordinator, .delegatedSession, .executionScope, .ownTaskGraphState]
        )
        // Sorted, so that the graph a refusal names does not depend on the
        // order of the dictionary.
        let graphs = sessionStates[rootSessionID]?.graphs.values
            .sorted(by: Self.graphSortOrder) ?? []
        if let workflowGraph = graphs.first(where: {
            $0.source.isWorkflow && !$0.state.isTerminal
        }) {
            throw SessionTaskOrchestratorError.permissionDenied(
                "Task graph '\(workflowGraph.id)' is the /goal workflow, which the root session drives. Complete, cancel, or archive it before creating a delegated coordinator."
            )
        }
        if let busyGraph = graphs.first(where: \.hasActiveAttempt) {
            throw SessionTaskOrchestratorError.permissionDenied(
                "Task graph '\(busyGraph.id)' has a task attempt in progress. Let it finish, or close its sub-agent with agent.close, before creating a delegated coordinator, which takes the task graph over."
            )
        }
        if let reservations = tasklessDelegationReservations[rootSessionID],
           !reservations.isEmpty {
            throw SessionTaskOrchestratorError.permissionDenied(
                "Session '\(rootSessionID)' has \(reservations.count) taskless sub-agent(s) still open. Close them with agent.close before creating a delegated coordinator."
            )
        }

        let reservationID = UUID()
        tasklessDelegationReservations[rootSessionID, default: []].insert(reservationID)
        delegatedSessions[executionSessionID] = DelegatedSession(
            rootSessionID: rootSessionID,
            coordinatorReservationID: reservationID
        )
        return reservationID
    }

    /// The session ID of the delegated coordinator that owns the task graph of
    /// `rootSessionID`, or `nil` when the root owns it.
    public func delegatedCoordinatorSessionID(forRootSessionID rawRootSessionID: String) -> String? {
        guard let rootSessionID = rawRootSessionID.nilIfBlank else { return nil }
        return delegatedCoordinator(forRootSessionID: rootSessionID)?.sessionID
    }
}
