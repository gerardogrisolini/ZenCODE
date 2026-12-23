//
//  SessionTaskOrchestratorTests+SupervisedRoot.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

extension SessionTaskOrchestratorTests {
    // MARK: The supervised root

    @Test
    func supervisedRootCannotMutateTheTaskGraphOrTaskLifecycle() async throws {
        let (orchestrator, reservationID) = try await makeCoordinatedGraph()
        let claim = try #require(try await orchestrator.claimTasks(
            sessionID: Self.coordinatorSessionID, claims: [TaskClaim(taskID: "a", agentID: "worker")]
        ).first)
        // A failed task makes `retryTask` otherwise legitimate.
        #expect(try await orchestrator.failAttempt(
            sessionID: "root", taskID: "a", attemptID: claim.attemptID, error: "boom"
        ))
        let before = try #require(try await orchestrator.graphSnapshot(sessionID: "root"))
        let denied = Self.supervisedRootDenial()

        await #expect(throws: denied) {
            _ = try await orchestrator.createTasks(
                sessionID: "root", tasks: [TaskDefinition(id: "x", title: "X")]
            )
        }
        await #expect(throws: denied) {
            _ = try await orchestrator.createGraph(
                sessionID: "root", id: "workflow", source: .workflow, state: .draft,
                tasks: [TaskDefinition(id: "x", title: "X")]
            )
        }
        await #expect(throws: denied) {
            _ = try await orchestrator.activateGraph(id: "graph", sessionID: "root")
        }
        await #expect(throws: denied) {
            try await orchestrator.clearTaskGraphs(sessionID: "root")
        }
        await #expect(throws: denied) {
            _ = try await orchestrator.retryTask(sessionID: "root", taskID: "a")
        }
        await #expect(throws: denied) {
            _ = try await orchestrator.cancelTask(sessionID: "root", taskID: "b")
        }
        await #expect(throws: denied) {
            _ = try await orchestrator.updateTask(
                sessionID: "root", taskID: "b", update: TaskUpdate(title: "Hijacked")
            )
        }
        await #expect(throws: denied) {
            _ = try await orchestrator.updateTask(
                sessionID: "root", taskID: "b", update: TaskUpdate(output: "progress")
            )
        }
        await #expect(throws: denied) {
            _ = try await orchestrator.claimTasks(
                sessionID: "root", claims: [TaskClaim(taskID: "b", agentID: "worker")]
            )
        }
        await #expect(throws: denied) {
            _ = try await orchestrator.reserveTasklessDelegations(
                sessionID: "root", count: 1, requiresExclusiveAccess: false
            )
        }
        await #expect(throws: denied) {
            _ = try await orchestrator.archiveGraph(id: "graph", sessionID: "root")
        }
        await #expect(throws: denied) {
            _ = try await orchestrator.removeGraph(id: "graph", sessionID: "root")
        }
        await #expect(throws: denied) {
            _ = try await orchestrator.validateTaskResult(
                sessionID: "root", taskID: "a", succeeded: true
            )
        }

        // Nothing changed, and the root still reads its graph.
        #expect(try await orchestrator.graphSnapshot(sessionID: "root") == before)
        #expect(try await orchestrator.listTasks(sessionID: "root").map(\.task.id) == ["a", "b"])
        #expect(await orchestrator.sessionStates.keys.sorted() == ["root"])
        #expect(await orchestrator.tasklessDelegationReservations["root"] == [reservationID])
    }

    @Test
    func supervisedRootKeepsDraftsRestoreReservationReleaseAndAttemptLifecycle() async throws {
        let orchestrator = SessionTaskOrchestrator()
        let coordinatorReservationID = try await orchestrator.reserveDelegatedCoordinator(
            rootSessionID: "root", executionSessionID: Self.coordinatorSessionID
        )
        // The runtime releases the reservation of a sub-agent it closes with
        // the root session ID.
        let childReservations = try await orchestrator.reserveTasklessDelegations(
            sessionID: Self.coordinatorSessionID, count: 1, requiresExclusiveAccess: false
        )
        for reservationID in childReservations {
            try await orchestrator.releaseTasklessDelegationReservation(
                sessionID: "root", reservationID: reservationID
            )
        }
        #expect(await orchestrator.tasklessDelegationReservations["root"] == [coordinatorReservationID])

        let taskIDs = ["running", "completed", "failed", "cancelled", "interrupted"]
        _ = try await orchestrator.createGraph(
            sessionID: Self.coordinatorSessionID, id: "graph", source: .manual, state: .active,
            tasks: taskIDs.map { TaskDefinition(id: $0, title: $0.capitalized) }
        )
        let receipts = try await orchestrator.claimTasks(
            sessionID: Self.coordinatorSessionID,
            claims: taskIDs.map { TaskClaim(taskID: $0, agentID: "agent-\($0)") }
        )
        let attempts = Dictionary(uniqueKeysWithValues: receipts.map { ($0.taskID, $0.attemptID) })

        // The runtime drives its agents' attempts with the root session ID.
        for taskID in taskIDs {
            #expect(try await orchestrator.markAttemptRunning(
                sessionID: "root", taskID: taskID, attemptID: try #require(attempts[taskID])
            ))
        }
        #expect(try await orchestrator.completeAttempt(
            sessionID: "root", taskID: "completed", attemptID: try #require(attempts["completed"]),
            output: "done", requiresValidation: false
        ))
        #expect(try await orchestrator.failAttempt(
            sessionID: "root", taskID: "failed", attemptID: try #require(attempts["failed"]),
            error: "boom"
        ))
        #expect(try await orchestrator.cancelAttempt(
            sessionID: "root", taskID: "cancelled", attemptID: try #require(attempts["cancelled"])
        ))
        #expect(try await orchestrator.interruptAttempt(
            sessionID: "root", taskID: "interrupted", attemptID: try #require(attempts["interrupted"])
        ))
        let statuses = Dictionary(uniqueKeysWithValues: try await orchestrator
            .listTasks(sessionID: "root").map { ($0.task.id, $0.task.status) })
        #expect(statuses == [
            "running": .inProgress,
            "completed": .completed,
            "failed": .failed,
            "cancelled": .cancelled,
            "interrupted": .blocked,
        ])
        #expect(try await orchestrator.interruptAttempt(
            sessionID: "root", taskID: "running", attemptID: try #require(attempts["running"])
        ))

        // Plan drafts and graph restore stay available to the supervised root.
        let savedPlan = TaskGraphSavedPlan(
            plan: TerminalSessionPlan(
                id: "plan",
                originalGoal: "Plan",
                consolidatedText: "Plan. Inspect, implement, and validate.",
                createdAt: Date(),
                points: [TerminalSessionPlanPoint(id: "plan-1", text: "Do the plan")]
            ),
            savedAt: Date(),
            savingAgentName: "Planner"
        )
        let draft = try await orchestrator.savePlanDraft(
            savedPlan, sessionID: "root",
            tasks: [TaskDefinition(id: "plan-1", title: "Do the plan")]
        )
        #expect(draft.state == .draft)
        #expect(try await orchestrator.graphSnapshot(sessionID: "root")?.id == "graph")

        let snapshot = try #require(try await orchestrator.graphSnapshot(sessionID: "root"))
        let restored = try await orchestrator.restoreTaskGraph(snapshot, sessionID: "root")
        #expect(restored.id == "graph")
        #expect(try await orchestrator.graphSnapshots(sessionID: "root").map(\.id).sorted() == ["graph", "plan"])

        // Still supervised afterwards.
        await #expect(throws: Self.supervisedRootDenial()) {
            _ = try await orchestrator.createTasks(
                sessionID: "root", tasks: [TaskDefinition(id: "x", title: "X")]
            )
        }
    }

    @Test
    func unregisteringDelegatedCoordinatorReturnsTheGraphToTheRoot() async throws {
        let orchestrator = SessionTaskOrchestrator()
        let coordinatorReservationID = try await orchestrator.reserveDelegatedCoordinator(
            rootSessionID: "root", executionSessionID: Self.coordinatorSessionID
        )
        // A sub-agent of the coordinator is still open when it is closed.
        let childReservations = try await orchestrator.reserveTasklessDelegations(
            sessionID: Self.coordinatorSessionID, count: 1, requiresExclusiveAccess: false
        )
        for reservationID in childReservations {
            try await orchestrator.releaseTasklessDelegationReservation(
                sessionID: Self.coordinatorSessionID, reservationID: reservationID
            )
        }
        _ = try await orchestrator.createGraph(
            sessionID: Self.coordinatorSessionID, id: "graph", source: .manual, state: .active,
            tasks: [TaskDefinition(id: "a", title: "A")]
        )
        let otherChildReservations = try await orchestrator.reserveTasklessDelegations(
            sessionID: "other_root", count: 1, requiresExclusiveAccess: false
        )
        await #expect(throws: Self.supervisedRootDenial()) {
            _ = try await orchestrator.createTasks(
                sessionID: "root", tasks: [TaskDefinition(id: "b", title: "B")]
            )
        }

        await orchestrator.unregisterDelegatedSession(executionSessionID: " \(Self.coordinatorSessionID) ")
        #expect(await orchestrator.delegatedCoordinatorSessionID(forRootSessionID: "root") == nil)
        #expect(await orchestrator.delegatedSessions.isEmpty)
        #expect(await orchestrator.tasklessDelegationReservations["root"] == nil)
        #expect(await orchestrator.tasklessDelegationReservations["other_root"] == Set(otherChildReservations))
        #expect(!(await orchestrator.tasklessDelegationReservations.values
            .contains { $0.contains(coordinatorReservationID) }))
        // Idempotent.
        await orchestrator.unregisterDelegatedSession(executionSessionID: Self.coordinatorSessionID)

        // The root owns the same graph again.
        let graph = try await orchestrator.createTasks(
            sessionID: "root", tasks: [TaskDefinition(id: "b", title: "B")]
        )
        #expect(graph.id == "graph")
        #expect(graph.tasks.map(\.id) == ["a", "b"])
        #expect(try await orchestrator.claimTasks(
            sessionID: "root", claims: [TaskClaim(taskID: "a", agentID: "worker")]
        ).count == 1)
        // The former coordinator session resolves to itself again.
        #expect(try await orchestrator.graphSnapshot(sessionID: Self.coordinatorSessionID) == nil)
        #expect(try await orchestrator.listTasks(sessionID: Self.coordinatorSessionID).isEmpty)
    }

    @Test
    func unregisteringDelegatedCoordinatorToleratesAnAlreadyReleasedReservation() async throws {
        let orchestrator = SessionTaskOrchestrator()
        let coordinatorReservationID = try await orchestrator.reserveDelegatedCoordinator(
            rootSessionID: "root", executionSessionID: Self.coordinatorSessionID
        )
        try await orchestrator.releaseTasklessDelegationReservation(
            sessionID: "root", reservationID: coordinatorReservationID
        )
        #expect(await orchestrator.tasklessDelegationReservations["root"] == nil)
        // The registration, not the reservation, makes the root supervised.
        await #expect(throws: Self.supervisedRootDenial()) {
            _ = try await orchestrator.createTasks(
                sessionID: "root", tasks: [TaskDefinition(id: "a", title: "A")]
            )
        }

        await orchestrator.unregisterDelegatedSession(executionSessionID: Self.coordinatorSessionID)
        #expect(await orchestrator.delegatedSessions.isEmpty)
        #expect(await orchestrator.tasklessDelegationReservations.isEmpty)
        _ = try await orchestrator.createTasks(
            sessionID: "root", tasks: [TaskDefinition(id: "a", title: "A")]
        )
    }

    // MARK: Other delegated sessions of a supervised root

    @Test
    func childWithoutTaskOfSupervisedRootStaysDenied() async throws {
        let (orchestrator, _) = try await makeCoordinatedGraph()
        try await orchestrator.registerDelegatedSession(
            executionSessionID: "child_session", rootSessionID: "root"
        )
        // A coordinator session given as root stands for the real root.
        try await orchestrator.registerDelegatedSession(
            executionSessionID: "grandchild_session", rootSessionID: Self.coordinatorSessionID
        )
        #expect(await orchestrator.delegatedSessions["grandchild_session"]?.rootSessionID == "root")
        #expect(await orchestrator.delegatedSessions["grandchild_session"]?.coordinatorReservationID == nil)
        let before = try #require(try await orchestrator.graphSnapshot(sessionID: "root"))

        for child in ["child_session", "grandchild_session"] {
            await #expect(throws: Self.childWithoutTaskDenial) {
                _ = try await orchestrator.createTasks(
                    sessionID: child, tasks: [TaskDefinition(id: "x", title: "X")]
                )
            }
            await #expect(throws: Self.childWithoutTaskDenial) {
                _ = try await orchestrator.updateTask(
                    sessionID: child, taskID: "a", graphID: "graph",
                    update: TaskUpdate(title: "Hijacked")
                )
            }
            await #expect(throws: Self.childWithoutTaskDenial) {
                _ = try await orchestrator.claimTasks(
                    sessionID: child, graphID: "graph",
                    claims: [TaskClaim(taskID: "a", agentID: "worker")]
                )
            }
            await #expect(throws: Self.childWithoutTaskDenial) {
                try await orchestrator.releaseTasklessDelegationReservation(
                    sessionID: child, reservationID: UUID()
                )
            }
            // Reads are still not resolved to the root.
            #expect(try await orchestrator.graphSnapshot(sessionID: child) == nil)
            #expect(try await orchestrator.listTasks(sessionID: child).isEmpty)
        }
        #expect(try await orchestrator.graphSnapshot(sessionID: "root") == before)

        let sameSession = SessionTaskOrchestratorError.permissionDenied(
            "A delegated session must differ from its root session."
        )
        for executionSessionID in ["root", Self.coordinatorSessionID] {
            await #expect(throws: sameSession) {
                try await orchestrator.registerDelegatedSession(
                    executionSessionID: executionSessionID, rootSessionID: Self.coordinatorSessionID
                )
            }
        }
        #expect(await orchestrator.delegatedSessions[Self.coordinatorSessionID]?.coordinatorReservationID != nil)
    }

    @Test
    func executionScopeUnderDelegatedCoordinatorRecordsTheRealRoot() async throws {
        let (orchestrator, _) = try await makeCoordinatedGraph()
        let claim = try #require(try await orchestrator.claimTasks(
            sessionID: Self.coordinatorSessionID, claims: [TaskClaim(taskID: "a", agentID: "worker")]
        ).first)
        let sameSession = SessionTaskOrchestratorError.permissionDenied(
            "A delegated execution session must differ from its root session."
        )
        for executionSessionID in ["root", Self.coordinatorSessionID] {
            await #expect(throws: sameSession) {
                try await orchestrator.registerExecutionScope(
                    executionSessionID: executionSessionID,
                    scope: TaskExecutionScope(
                        rootSessionID: Self.coordinatorSessionID, graphID: claim.graphID,
                        taskID: claim.taskID, attemptID: claim.attemptID
                    )
                )
            }
        }

        try await orchestrator.registerExecutionScope(
            executionSessionID: "worker_session",
            scope: TaskExecutionScope(
                rootSessionID: Self.coordinatorSessionID, graphID: claim.graphID,
                taskID: claim.taskID, attemptID: claim.attemptID
            )
        )
        #expect(await orchestrator.executionScope(for: "worker_session")?.rootSessionID == "root")

        // The task-bound sub-agent keeps its own limits on the root graph.
        #expect(try await orchestrator.listTasks(sessionID: "worker_session").map(\.task.id) == ["a"])
        _ = try await orchestrator.updateTask(
            sessionID: "worker_session", taskID: "a", update: TaskUpdate(output: "progress")
        )
        await #expect(throws: SessionTaskOrchestratorError.permissionDenied(
            "A delegated sub-agent may only append progress output to its own attempt."
        )) {
            _ = try await orchestrator.updateTask(
                sessionID: "worker_session", taskID: "a", update: TaskUpdate(title: "Hijacked")
            )
        }
        #expect(try await orchestrator.completeAttempt(
            sessionID: "worker_session", taskID: "a", attemptID: claim.attemptID,
            output: "A done", requiresValidation: false
        ))
        #expect(try await orchestrator.task(sessionID: "root", taskID: "a").task.status == .completed)
    }
}
