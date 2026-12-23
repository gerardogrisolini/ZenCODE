//
//  SessionTaskOrchestratorTests+RegistrationGuards.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

extension SessionTaskOrchestratorTests {
    // MARK: Registration guards

    @Test
    func reserveDelegatedCoordinatorReportsATaskAttemptInProgressAsPermissionDenied() async throws {
        let orchestrator = try await makeTwoTaskGraph(rootSessionID: "root")
        _ = try await orchestrator.updateTask(
            sessionID: "root", taskID: "a", update: TaskUpdate(status: .inProgress)
        )
        await #expect(throws: SessionTaskOrchestratorError.permissionDenied(
            "Task graph 'graph' has a task attempt in progress. Let it finish, or close its sub-agent with agent.close, before creating a delegated coordinator, which takes the task graph over."
        )) {
            _ = try await orchestrator.reserveDelegatedCoordinator(
                rootSessionID: "root", executionSessionID: Self.coordinatorSessionID
            )
        }
        #expect(await orchestrator.delegatedSessions.isEmpty)
        #expect(await orchestrator.tasklessDelegationReservations.isEmpty)
    }

    @Test
    func delegatedRegistrationsRefuseASessionWithAnotherRole() async throws {
        let (orchestrator, reservationID) = try await makeCoordinatedGraph()
        let coordinator = Self.coordinatorSessionID
        let claim = try #require(try await orchestrator.claimTasks(
            sessionID: coordinator, claims: [TaskClaim(taskID: "a", agentID: "worker")]
        ).first)
        let scope = TaskExecutionScope(
            rootSessionID: "root", graphID: claim.graphID,
            taskID: claim.taskID, attemptID: claim.attemptID
        )
        try await orchestrator.registerExecutionScope(executionSessionID: "worker_session", scope: scope)
        try await orchestrator.registerDelegatedSession(
            executionSessionID: "child_session", rootSessionID: "root"
        )
        _ = try await orchestrator.createTasks(
            sessionID: "owner_session", tasks: [TaskDefinition(id: "o", title: "O")]
        )
        func denial(_ sessionID: String, _ reason: String) -> SessionTaskOrchestratorError {
            .permissionDenied(
                "Session '\(sessionID)' \(reason), so it cannot be registered as a delegated session."
            )
        }
        let isCoordinator = "is already a delegated coordinator session"
        let hasScope = "already has a task execution scope"
        let hasState = "has task graph state of its own"

        // A child without a task.
        for (sessionID, reason) in [(coordinator, isCoordinator), ("worker_session", hasScope), ("owner_session", hasState)] {
            await #expect(throws: denial(sessionID, reason)) {
                try await orchestrator.registerDelegatedSession(
                    executionSessionID: sessionID, rootSessionID: "other_root"
                )
            }
        }
        // Registering the same child again is still allowed.
        try await orchestrator.registerDelegatedSession(
            executionSessionID: "child_session", rootSessionID: "root"
        )

        // A task-bound sub-agent.
        await #expect(throws: denial(coordinator, isCoordinator)) {
            try await orchestrator.registerExecutionScope(executionSessionID: coordinator, scope: scope)
        }

        // A delegated coordinator.
        for (sessionID, reason) in [
            (coordinator, isCoordinator),
            ("child_session", "is already registered as a delegated session"),
            ("worker_session", hasScope),
            ("owner_session", hasState),
        ] {
            await #expect(throws: denial(sessionID, reason)) {
                _ = try await orchestrator.reserveDelegatedCoordinator(
                    rootSessionID: "other_root", executionSessionID: sessionID
                )
            }
        }

        // Nothing changed.
        #expect(await orchestrator.delegatedSessions.keys.sorted() == [coordinator, "child_session"].sorted())
        #expect(await orchestrator.delegatedSessions[coordinator]?.coordinatorReservationID == reservationID)
        #expect(await orchestrator.delegatedSessions["child_session"]?.coordinatorReservationID == nil)
        #expect(await orchestrator.executionScope(for: coordinator) == nil)
        #expect(await orchestrator.executionScope(for: "worker_session")?.rootSessionID == "root")
        #expect(await orchestrator.delegatedCoordinatorSessionID(forRootSessionID: "other_root") == nil)
        #expect(await orchestrator.tasklessDelegationReservations.keys.sorted() == ["root"])
    }

    @Test
    func discardingTheDelegatedCoordinatorSessionKeepsItsRegistration() async throws {
        let (orchestrator, reservationID) = try await makeCoordinatedGraph()
        let before = try #require(try await orchestrator.graphSnapshot(sessionID: "root"))

        try await orchestrator.discardSession(id: Self.coordinatorSessionID)

        // Only the runtime's unregistration, after the backend shutdown, ends
        // the role: the root stays supervised and its graph untouched.
        #expect(await orchestrator.delegatedCoordinatorSessionID(forRootSessionID: "root") == Self.coordinatorSessionID)
        #expect(await orchestrator.delegatedSessions[Self.coordinatorSessionID]?.coordinatorReservationID == reservationID)
        #expect(await orchestrator.tasklessDelegationReservations["root"] == [reservationID])
        #expect(try await orchestrator.graphSnapshot(sessionID: "root") == before)
        await #expect(throws: Self.supervisedRootDenial()) {
            _ = try await orchestrator.createTasks(
                sessionID: "root", tasks: [TaskDefinition(id: "x", title: "X")]
            )
        }
        let extended = try await orchestrator.createTasks(
            sessionID: Self.coordinatorSessionID, tasks: [TaskDefinition(id: "c", title: "C")]
        )
        #expect(extended.tasks.map(\.id) == ["a", "b", "c"])

        await orchestrator.unregisterDelegatedSession(executionSessionID: Self.coordinatorSessionID)
        _ = try await orchestrator.createTasks(
            sessionID: "root", tasks: [TaskDefinition(id: "d", title: "D")]
        )
    }

    static func savedPlan(id: String) -> TaskGraphSavedPlan {
        TaskGraphSavedPlan(
            plan: TerminalSessionPlan(
                id: id,
                originalGoal: "Plan \(id)",
                consolidatedText: "Plan \(id). Inspect, implement, and validate.",
                createdAt: Date(),
                points: [TerminalSessionPlanPoint(id: "\(id)-1", text: "Do \(id)")]
            ),
            savedAt: Date(),
            savingAgentName: "Planner"
        )
    }

    static func resumable(sessionID: String, graphID: String) -> ResumableTaskGraph {
        ResumableTaskGraph(
            sessionID: sessionID, graphID: graphID, state: .draft, source: .manual,
            totalTaskCount: 1, pendingTaskCount: 1, updatedAt: Date()
        )
    }

    /// A unique working directory that is never created: without a store
    /// the orchestrator only records it.
    static func unusedWorkingDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(
            "SessionTaskOrchestratorTests-\(UUID().uuidString)",
            isDirectory: true
        )
    }

    func makeTwoTaskGraph(rootSessionID: String) async throws -> SessionTaskOrchestrator {
        let orchestrator = SessionTaskOrchestrator()
        _ = try await orchestrator.createGraph(
            sessionID: rootSessionID, id: "graph", source: .manual, state: .active,
            tasks: [
                TaskDefinition(id: "a", title: "A", order: 1),
                TaskDefinition(id: "b", title: "B", order: 2, dependsOn: ["a"]),
            ]
        )
        return orchestrator
    }
}
