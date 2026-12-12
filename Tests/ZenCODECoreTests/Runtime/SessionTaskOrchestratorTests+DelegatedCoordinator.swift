//
//  SessionTaskOrchestratorTests+DelegatedCoordinator.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Tests for the delegated coordinator of a root session: the reservation
//  preconditions, the coordinator owning the root task graph, the
//  supervised root, and the in-memory-only registry.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

extension SessionTaskOrchestratorTests {
    private static let coordinatorSessionID = "coordinator_session"

    private static let childWithoutTaskDenial = SessionTaskOrchestratorError.permissionDenied(
        "A delegated sub-agent cannot mutate the task graph or control task lifecycle."
    )

    private static func supervisedRootDenial(
        coordinatorSessionID: String = coordinatorSessionID
    ) -> SessionTaskOrchestratorError {
        .permissionDenied(
            "Delegated coordinator session '\(coordinatorSessionID)' owns this session's task graph. Close the delegated coordinator with agent.close to take the task graph back."
        )
    }

    /// A root session supervised by `coordinator_session`, which owns an
    /// active graph `graph` with `a` and `b` (depending on `a`).
    private func makeCoordinatedGraph() async throws -> (
        orchestrator: SessionTaskOrchestrator,
        reservationID: UUID
    ) {
        let orchestrator = SessionTaskOrchestrator()
        let reservationID = try await orchestrator.reserveDelegatedCoordinator(
            rootSessionID: "root",
            executionSessionID: Self.coordinatorSessionID
        )
        _ = try await orchestrator.createGraph(
            sessionID: Self.coordinatorSessionID, id: "graph", source: .manual, state: .active,
            tasks: [
                TaskDefinition(id: "a", title: "A", order: 1),
                TaskDefinition(id: "b", title: "B", order: 2, dependsOn: ["a"]),
            ]
        )
        return (orchestrator, reservationID)
    }

    // MARK: Reservation preconditions

    @Test
    func reserveDelegatedCoordinatorRejectsEquivalentOrBlankIDs() async throws {
        let orchestrator = SessionTaskOrchestrator()
        let sameSession = SessionTaskOrchestratorError.permissionDenied(
            "A delegated coordinator session must differ from its root session."
        )
        await #expect(throws: sameSession) {
            _ = try await orchestrator.reserveDelegatedCoordinator(
                rootSessionID: "root", executionSessionID: "root"
            )
        }
        // IDs are compared after normalization.
        await #expect(throws: sameSession) {
            _ = try await orchestrator.reserveDelegatedCoordinator(
                rootSessionID: " root\n", executionSessionID: "root "
            )
        }
        await #expect(throws: SessionTaskOrchestratorError.invalidSessionID) {
            _ = try await orchestrator.reserveDelegatedCoordinator(
                rootSessionID: " ", executionSessionID: Self.coordinatorSessionID
            )
        }
        await #expect(throws: SessionTaskOrchestratorError.invalidSessionID) {
            _ = try await orchestrator.reserveDelegatedCoordinator(
                rootSessionID: "root", executionSessionID: ""
            )
        }

        #expect(await orchestrator.delegatedSessions.isEmpty)
        #expect(await orchestrator.tasklessDelegationReservations.isEmpty)
    }

    @Test
    func reserveDelegatedCoordinatorRejectsADelegatedRootSessionFirst() async throws {
        let orchestrator = try await makeTwoTaskGraph(rootSessionID: "root")
        // The scoped session also owns an active graph of its own: the
        // delegated-root check runs before the active-graph check.
        _ = try await orchestrator.createGraph(
            sessionID: "worker_session", id: "private", source: .manual, state: .active,
            tasks: [TaskDefinition(id: "p", title: "P")]
        )
        let claim = try #require(try await orchestrator.claimTasks(
            sessionID: "root", claims: [TaskClaim(taskID: "a", agentID: "worker")]
        ).first)
        try await orchestrator.registerExecutionScope(
            executionSessionID: "worker_session",
            scope: TaskExecutionScope(
                rootSessionID: "root", graphID: claim.graphID,
                taskID: claim.taskID, attemptID: claim.attemptID
            )
        )
        try await orchestrator.registerDelegatedSession(
            executionSessionID: "child_session", rootSessionID: "root"
        )

        for delegatedRoot in ["worker_session", "child_session"] {
            await #expect(throws: SessionTaskOrchestratorError.permissionDenied(
                "Session '\(delegatedRoot)' is a delegated sub-agent session and cannot create a delegated coordinator. Only the root session can delegate coordination of its task graph."
            )) {
                _ = try await orchestrator.reserveDelegatedCoordinator(
                    rootSessionID: delegatedRoot, executionSessionID: "nested_session"
                )
            }
        }
        #expect(await orchestrator.delegatedCoordinatorSessionID(forRootSessionID: "worker_session") == nil)
        #expect(await orchestrator.delegatedCoordinatorSessionID(forRootSessionID: "child_session") == nil)
        #expect(await orchestrator.tasklessDelegationReservations.isEmpty)

        // A delegated coordinator cannot delegate coordination in turn.
        let coordinatorOrchestrator = SessionTaskOrchestrator()
        _ = try await coordinatorOrchestrator.reserveDelegatedCoordinator(
            rootSessionID: "root", executionSessionID: Self.coordinatorSessionID
        )
        await #expect(throws: SessionTaskOrchestratorError.permissionDenied(
            "Session '\(Self.coordinatorSessionID)' is a delegated sub-agent session and cannot create a delegated coordinator. Only the root session can delegate coordination of its task graph."
        )) {
            _ = try await coordinatorOrchestrator.reserveDelegatedCoordinator(
                rootSessionID: Self.coordinatorSessionID, executionSessionID: "nested_session"
            )
        }
        #expect(await coordinatorOrchestrator.delegatedSessions.keys.sorted() == [Self.coordinatorSessionID])
    }

    @Test
    func reserveDelegatedCoordinatorRejectsASecondCoordinatorBeforeGraphChecks() async throws {
        let (orchestrator, reservationID) = try await makeCoordinatedGraph()
        // The root now has an active graph too: the second-coordinator check
        // runs before the active-graph check.
        let alreadyCoordinated = SessionTaskOrchestratorError.permissionDenied(
            "Session 'root' already has delegated coordinator session '\(Self.coordinatorSessionID)'. Close it with agent.close before creating another delegated coordinator."
        )
        for executionSessionID in ["other_session", Self.coordinatorSessionID] {
            await #expect(throws: alreadyCoordinated) {
                _ = try await orchestrator.reserveDelegatedCoordinator(
                    rootSessionID: "root", executionSessionID: executionSessionID
                )
            }
        }

        #expect(await orchestrator.delegatedSessions.keys.sorted() == [Self.coordinatorSessionID])
        #expect(await orchestrator.tasklessDelegationReservations["root"] == [reservationID])
    }

    @Test
    func reserveDelegatedCoordinatorTakesOverAnActiveGraphAndACurrentDraft() async throws {
        let orchestrator = SessionTaskOrchestrator()
        _ = try await orchestrator.createGraph(
            sessionID: "root", id: "active", source: .manual, state: .active,
            tasks: [TaskDefinition(id: "a", title: "A")]
        )
        // The draft becomes current while the other graph stays active.
        _ = try await orchestrator.createGraph(
            sessionID: "root", id: "draft", source: .manual, state: .draft,
            tasks: [TaskDefinition(id: "d", title: "D")],
            archivePreviousCurrent: false
        )

        let reservationID = try await orchestrator.reserveDelegatedCoordinator(
            rootSessionID: "root", executionSessionID: Self.coordinatorSessionID
        )
        #expect(await orchestrator.tasklessDelegationReservations["root"] == [reservationID])
        #expect(await orchestrator.delegatedSessions[Self.coordinatorSessionID]?.coordinatorReservationID == reservationID)

        // The delegate reads the root's graphs, current one included, and
        // drives their tasks; the root only supervises.
        #expect(try await orchestrator.graphSnapshots(sessionID: Self.coordinatorSessionID).map(\.id) == ["active", "draft"])
        #expect(try await orchestrator.graphSnapshot(sessionID: Self.coordinatorSessionID)?.id == "draft")
        await #expect(throws: Self.supervisedRootDenial()) {
            _ = try await orchestrator.updateTask(
                sessionID: "root", taskID: "a", graphID: "active", update: TaskUpdate(status: .inProgress)
            )
        }
        let started = try await orchestrator.updateTask(
            sessionID: Self.coordinatorSessionID, taskID: "a", graphID: "active",
            update: TaskUpdate(status: .inProgress)
        )
        #expect(started.task.status == .inProgress)
        #expect(await orchestrator.sessionStates.keys.sorted() == ["root"])
    }

    @Test
    func reserveDelegatedCoordinatorRefusesAWorkflowATaskAttemptAndTasklessSubAgents() async throws {
        let orchestrator = SessionTaskOrchestrator()
        // A running `/goal` workflow is driven by the root session.
        _ = try await orchestrator.createGraph(
            sessionID: "root", id: "workflow", source: .workflow, state: .active,
            tasks: [TaskDefinition(id: "w", title: "W")],
            originalGoal: "Ship it"
        )
        await #expect(throws: SessionTaskOrchestratorError.permissionDenied(
            "Task graph 'workflow' is the /goal workflow, which the root session drives. Complete, cancel, or archive it before creating a delegated coordinator."
        )) {
            _ = try await orchestrator.reserveDelegatedCoordinator(
                rootSessionID: "root", executionSessionID: Self.coordinatorSessionID
            )
        }

        // Once the workflow is archived, a task attempt still in progress
        // refuses the delegate, which could neither wait for nor close it.
        _ = try await orchestrator.archiveGraph(id: "workflow", sessionID: "root")
        _ = try await orchestrator.createGraph(
            sessionID: "root", id: "active", source: .manual, state: .active,
            tasks: [TaskDefinition(id: "a", title: "A"), TaskDefinition(id: "b", title: "B")]
        )
        _ = try await orchestrator.updateTask(
            sessionID: "root", taskID: "a", update: TaskUpdate(status: .inProgress)
        )
        await #expect(throws: SessionTaskOrchestratorError.permissionDenied(
            "Task graph 'active' has a task attempt in progress. Let it finish, or close its sub-agent with agent.close, before creating a delegated coordinator, which takes the task graph over."
        )) {
            _ = try await orchestrator.reserveDelegatedCoordinator(
                rootSessionID: "root", executionSessionID: Self.coordinatorSessionID
            )
        }

        // With no attempt in progress, another open taskless sub-agent still
        // refuses it. A taskless sub-agent needs no active graph.
        _ = try await orchestrator.updateTask(
            sessionID: "root", taskID: "a", update: TaskUpdate(status: .completed)
        )
        _ = try await orchestrator.archiveGraph(id: "active", sessionID: "root")
        let tasklessReservations = try await orchestrator.reserveTasklessDelegations(
            sessionID: "root", count: 1, requiresExclusiveAccess: false
        )
        await #expect(throws: SessionTaskOrchestratorError.permissionDenied(
            "Session 'root' has 1 taskless sub-agent(s) still open. Close them with agent.close before creating a delegated coordinator."
        )) {
            _ = try await orchestrator.reserveDelegatedCoordinator(
                rootSessionID: "root", executionSessionID: Self.coordinatorSessionID
            )
        }
        #expect(await orchestrator.delegatedSessions.isEmpty)
        #expect(await orchestrator.tasklessDelegationReservations["root"] == Set(tasklessReservations))

        for reservationID in tasklessReservations {
            try await orchestrator.releaseTasklessDelegationReservation(
                sessionID: "root", reservationID: reservationID
            )
        }
        let reservationID = try await orchestrator.reserveDelegatedCoordinator(
            rootSessionID: " root ", executionSessionID: " \(Self.coordinatorSessionID)\n"
        )
        #expect(await orchestrator.tasklessDelegationReservations["root"] == [reservationID])
        #expect(await orchestrator.delegatedSessions[Self.coordinatorSessionID]?.rootSessionID == "root")
        #expect(await orchestrator.delegatedSessions[Self.coordinatorSessionID]?.coordinatorReservationID == reservationID)
        #expect(await orchestrator.delegatedCoordinatorSessionID(forRootSessionID: " root") == Self.coordinatorSessionID)
    }

    @Test
    func reserveDelegatedCoordinatorAcceptsATerminalCurrentGraph() async throws {
        let orchestrator = SessionTaskOrchestrator()
        _ = try await orchestrator.createGraph(
            sessionID: "root", id: "done", source: .manual, state: .active,
            tasks: [TaskDefinition(id: "a", title: "A")]
        )
        _ = try await orchestrator.updateTask(
            sessionID: "root", taskID: "a", update: TaskUpdate(status: .inProgress)
        )
        _ = try await orchestrator.updateTask(
            sessionID: "root", taskID: "a", update: TaskUpdate(status: .completed)
        )
        #expect(try await orchestrator.graphSnapshot(sessionID: "root")?.state == .completed)

        _ = try await orchestrator.reserveDelegatedCoordinator(
            rootSessionID: "root", executionSessionID: Self.coordinatorSessionID
        )
        #expect(await orchestrator.delegatedCoordinatorSessionID(forRootSessionID: "root") == Self.coordinatorSessionID)
    }

    // MARK: The delegated coordinator owns the root graph

    @Test
    func delegatedCoordinatorOwnsTheWholeRootTaskGraph() async throws {
        let orchestrator = SessionTaskOrchestrator()
        let reservationID = try await orchestrator.reserveDelegatedCoordinator(
            rootSessionID: "root", executionSessionID: Self.coordinatorSessionID
        )
        let coordinator = Self.coordinatorSessionID

        // A draft activated despite the coordinator's own reservation.
        _ = try await orchestrator.createGraph(
            sessionID: coordinator, id: "graph", source: .manual, state: .draft,
            tasks: [
                TaskDefinition(id: "a", title: "A", order: 1),
                TaskDefinition(id: "b", title: "B", order: 2, dependsOn: ["a"]),
            ]
        )
        let activated = try await orchestrator.activateGraph(id: "graph", sessionID: coordinator)
        #expect(activated.state == .active)
        let extended = try await orchestrator.createTasks(
            sessionID: coordinator,
            tasks: [
                TaskDefinition(id: "c", title: "C", order: 3),
                TaskDefinition(id: "d", title: "D", order: 4),
            ]
        )
        #expect(extended.id == "graph")

        // Everything lives in the root session, read in full by the coordinator.
        #expect(await orchestrator.sessionStates.keys.sorted() == ["root"])
        #expect(try await orchestrator.graphSnapshot(sessionID: coordinator)
            == (try await orchestrator.graphSnapshot(sessionID: "root")))
        #expect(try await orchestrator.graphSnapshots(sessionID: coordinator).map(\.id) == ["graph"])
        #expect(try await orchestrator.listTasks(sessionID: coordinator).map(\.task.id) == ["a", "b", "c", "d"])
        #expect(try await orchestrator.task(sessionID: coordinator, taskID: "b").blockedBy == ["a"])

        // Definition and status updates, like the root.
        let renamed = try await orchestrator.updateTask(
            sessionID: coordinator, taskID: "c",
            update: TaskUpdate(title: "Renamed C", priority: .high, complexity: 7)
        )
        #expect(renamed.task.title == "Renamed C")
        #expect(renamed.task.priority == .high)
        _ = try await orchestrator.updateTask(
            sessionID: coordinator, taskID: "c", update: TaskUpdate(status: .inProgress)
        )
        let completed = try await orchestrator.updateTask(
            sessionID: coordinator, taskID: "c",
            update: TaskUpdate(status: .completed, output: "C done")
        )
        #expect(completed.task.status == .completed)

        // Claim, failure reported by the runtime with the root ID, retry, cancel.
        let claim = try #require(try await orchestrator.claimTasks(
            sessionID: coordinator, claims: [TaskClaim(taskID: "a", agentID: "worker")]
        ).first)
        #expect(claim.graphID == "graph")
        #expect(try await orchestrator.failAttempt(
            sessionID: "root", taskID: "a", attemptID: claim.attemptID, error: "boom"
        ))
        let retried = try await orchestrator.retryTask(sessionID: coordinator, taskID: "a")
        #expect(retried.task.status == .pending)
        let cancellation = try await orchestrator.cancelTask(
            sessionID: coordinator, taskID: "d", reason: "Not needed."
        )
        #expect(cancellation.taskID == "d")
        #expect(try await orchestrator.task(sessionID: "root", taskID: "d").task.status == .cancelled)

        // Validation stays a coordinator action.
        let second = try #require(try await orchestrator.claimTasks(
            sessionID: coordinator, claims: [TaskClaim(taskID: "a", agentID: "worker")]
        ).first)
        #expect(try await orchestrator.completeAttempt(
            sessionID: "root", taskID: "a", attemptID: second.attemptID,
            output: "A done", requiresValidation: true
        ))
        let validated = try await orchestrator.validateTaskResult(
            sessionID: coordinator, taskID: "a", succeeded: true
        )
        #expect(validated.task.status == .completed)
        #expect(try await orchestrator.task(sessionID: coordinator, taskID: "b").isRunnable)

        // Only the coordinator's reservation remains.
        #expect(await orchestrator.tasklessDelegationReservations["root"] == [reservationID])
    }

    @Test
    func delegatedCoordinatorReservationDoesNotBlockItsOwnTasklessSubAgents() async throws {
        let orchestrator = SessionTaskOrchestrator()
        let coordinatorReservationID = try await orchestrator.reserveDelegatedCoordinator(
            rootSessionID: "root", executionSessionID: Self.coordinatorSessionID
        )
        // Exclusive access ignores the coordinator's own reservation.
        let childReservations = try await orchestrator.reserveTasklessDelegations(
            sessionID: Self.coordinatorSessionID, count: 1, requiresExclusiveAccess: true
        )
        #expect(await orchestrator.tasklessDelegationReservations["root"]
            == Set(childReservations + [coordinatorReservationID]))
        await #expect(throws: SessionTaskOrchestratorError.tasklessDelegationConflict) {
            _ = try await orchestrator.reserveTasklessDelegations(
                sessionID: Self.coordinatorSessionID, count: 1, requiresExclusiveAccess: true
            )
        }
        // The child's reservation still blocks activation.
        await #expect(throws: SessionTaskOrchestratorError.activeGraphBlockedByTasklessDelegation) {
            _ = try await orchestrator.createTasks(
                sessionID: Self.coordinatorSessionID,
                tasks: [TaskDefinition(id: "a", title: "A")]
            )
        }

        // The coordinator releases through its own session.
        for reservationID in childReservations {
            try await orchestrator.releaseTasklessDelegationReservation(
                sessionID: Self.coordinatorSessionID, reservationID: reservationID
            )
        }
        #expect(await orchestrator.tasklessDelegationReservations["root"] == [coordinatorReservationID])
        let graph = try await orchestrator.createTasks(
            sessionID: Self.coordinatorSessionID,
            tasks: [TaskDefinition(id: "a", title: "A")]
        )
        #expect(graph.state == .active)
        await #expect(throws: SessionTaskOrchestratorError.tasklessDelegationRequiresTaskID(graph.id)) {
            _ = try await orchestrator.reserveTasklessDelegations(
                sessionID: Self.coordinatorSessionID, count: 1, requiresExclusiveAccess: false
            )
        }
    }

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

    // MARK: Registry lifetime

    @Test
    func discardingSupervisedRootReleasesCoordinatorAndReservation() async throws {
        let orchestrator = SessionTaskOrchestrator()
        _ = try await orchestrator.reserveDelegatedCoordinator(
            rootSessionID: "root", executionSessionID: Self.coordinatorSessionID
        )
        let otherReservationID = try await orchestrator.reserveDelegatedCoordinator(
            rootSessionID: "other_root", executionSessionID: "other_coordinator_session"
        )

        try await orchestrator.discardSession(id: "root")

        #expect(await orchestrator.delegatedCoordinatorSessionID(forRootSessionID: "root") == nil)
        #expect(await orchestrator.tasklessDelegationReservations["root"] == nil)
        #expect(await orchestrator.delegatedSessions[Self.coordinatorSessionID] == nil)
        #expect(await orchestrator.delegatedCoordinatorSessionID(forRootSessionID: "other_root")
            == "other_coordinator_session")
        #expect(await orchestrator.tasklessDelegationReservations["other_root"] == [otherReservationID])
        // The discarded root owns its (new) task graph again.
        _ = try await orchestrator.createTasks(
            sessionID: "root", tasks: [TaskDefinition(id: "a", title: "A")]
        )
    }

    @Test
    func delegatedCoordinatorRegistryNeverEntersTheCheckpoint() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "SessionTaskOrchestratorTests-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        let support = directory.appendingPathComponent("support", isDirectory: true)
        let working = directory.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: working, withIntermediateDirectories: true)

        let store = SessionTaskGraphStore(supportDirectoryURL: support)
        let orchestrator = SessionTaskOrchestrator(store: store)
        try await orchestrator.registerSession(id: "root", workingDirectory: working)
        let reservationID = try await orchestrator.reserveDelegatedCoordinator(
            rootSessionID: "root", executionSessionID: Self.coordinatorSessionID
        )
        _ = try await orchestrator.createTasks(
            sessionID: Self.coordinatorSessionID,
            graphID: "graph",
            tasks: [TaskDefinition(id: "a", title: "A")]
        )

        let fileURL = store.checkpointFileURL(sessionID: "root", workingDirectory: working)
        let data = try Data(contentsOf: fileURL)
        let propertyList = try PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: nil
        )
        let checkpoint = try #require(propertyList as? [String: Any])
        #expect(
            Set(checkpoint.keys)
                == ["schemaVersion", "sessionID", "currentGraphID", "graphs", "savedAt"]
        )
        #expect(checkpoint["sessionID"] as? String == "root")
        #expect(checkpoint["currentGraphID"] as? String == "graph")
        for fragment in [
            Self.coordinatorSessionID,
            reservationID.uuidString,
            reservationID.uuidString.lowercased(),
            "coordinatorReservationID",
            "delegatedSessions",
        ] {
            #expect(data.range(of: Data(fragment.utf8)) == nil, "checkpoint contains \(fragment)")
        }
        // The coordinator session persists nothing of its own.
        let coordinatorFileURL = store.checkpointFileURL(
            sessionID: Self.coordinatorSessionID, workingDirectory: working
        )
        #expect(!FileManager.default.fileExists(atPath: coordinatorFileURL.path))
    }

    // MARK: Restore and plan drafts of a supervised root

    @Test
    func supervisedRootRestoreCannotDisplaceTheCoordinatorsCurrentGraph() async throws {
        let (orchestrator, _) = try await makeCoordinatedGraph()
        // A new plan draft stays allowed: it does not become current.
        let planDraft = try await orchestrator.savePlanDraft(
            Self.savedPlan(id: "plan"), sessionID: "root",
            tasks: [TaskDefinition(id: "plan-1", title: "Do plan")]
        )
        let foreign = try await SessionTaskOrchestrator().createGraph(
            sessionID: "elsewhere", id: "foreign", source: .manual, state: .draft,
            tasks: [TaskDefinition(id: "f", title: "F")]
        )
        let before = try #require(try await orchestrator.graphSnapshot(sessionID: "root"))
        #expect(before.id == "graph")

        // The rollback of `/plan approve` restores the plan draft, which
        // would move the current graph away from the coordinator's work.
        for snapshot in [planDraft, foreign] {
            await #expect(throws: Self.supervisedRootDenial()) {
                _ = try await orchestrator.restoreTaskGraph(snapshot, sessionID: "root")
            }
        }

        #expect(try await orchestrator.graphSnapshot(sessionID: "root") == before)
        #expect(try await orchestrator.graphSnapshots(sessionID: "root").map(\.id).sorted() == ["graph", "plan"])
    }

    @Test
    func supervisedRootRestoreCannotReplaceAGraphWithActiveAttempts() async throws {
        let (orchestrator, _) = try await makeCoordinatedGraph()
        let claim = try #require(try await orchestrator.claimTasks(
            sessionID: Self.coordinatorSessionID, claims: [TaskClaim(taskID: "a", agentID: "worker")]
        ).first)
        let claimed = try #require(try await orchestrator.graphSnapshot(sessionID: "root"))

        // Restoring the current graph onto itself would interrupt (or
        // overwrite) the coordinator's live attempt.
        for interruptActiveAttempts in [true, false] {
            await #expect(throws: Self.supervisedRootDenial()) {
                _ = try await orchestrator.restoreTaskGraph(
                    claimed, sessionID: "root", interruptActiveAttempts: interruptActiveAttempts
                )
            }
        }
        #expect(try await orchestrator.graphSnapshot(sessionID: "root") == claimed)
        #expect(try await orchestrator.task(sessionID: "root", taskID: "a").task.activeAttemptID
            == claim.attemptID)

        // Without active attempts the current graph may be restored onto
        // itself.
        #expect(try await orchestrator.failAttempt(
            sessionID: "root", taskID: "a", attemptID: claim.attemptID, error: "boom"
        ))
        let settled = try #require(try await orchestrator.graphSnapshot(sessionID: "root"))
        let restored = try await orchestrator.restoreTaskGraph(settled, sessionID: "root")
        #expect(restored == settled)
        #expect(try await orchestrator.graphSnapshot(sessionID: "root")?.id == "graph")
    }

    @Test
    func supervisedRootRestoreMayReplaceATerminalCurrentGraph() async throws {
        let (orchestrator, _) = try await makeCoordinatedGraph()
        for taskID in ["a", "b"] {
            for status in [TaskStatus.inProgress, .completed] {
                _ = try await orchestrator.updateTask(
                    sessionID: Self.coordinatorSessionID, taskID: taskID,
                    update: TaskUpdate(status: status)
                )
            }
        }
        #expect(try await orchestrator.graphSnapshot(sessionID: "root")?.state == .completed)
        let planDraft = try await orchestrator.savePlanDraft(
            Self.savedPlan(id: "plan"), sessionID: "root",
            tasks: [TaskDefinition(id: "plan-1", title: "Do plan")]
        )

        let restored = try await orchestrator.restoreTaskGraph(planDraft, sessionID: "root")
        #expect(restored.id == "plan")
        #expect(try await orchestrator.graphSnapshot(sessionID: "root")?.id == "plan")
    }

    @Test
    func restoreWithoutSupervisionIsUnchanged() async throws {
        let orchestrator = try await makeTwoTaskGraph(rootSessionID: "root")
        _ = try #require(try await orchestrator.claimTasks(
            sessionID: "root", claims: [TaskClaim(taskID: "a", agentID: "worker")]
        ).first)
        let claimed = try #require(try await orchestrator.graphSnapshot(sessionID: "root"))
        let planDraft = try await orchestrator.savePlanDraft(
            Self.savedPlan(id: "plan"), sessionID: "root",
            tasks: [TaskDefinition(id: "plan-1", title: "Do plan")]
        )

        // Another graph may become current over the non-terminal one...
        _ = try await orchestrator.restoreTaskGraph(planDraft, sessionID: "root")
        #expect(try await orchestrator.graphSnapshot(sessionID: "root")?.id == "plan")
        // ...and a graph with an active attempt may be replaced: the restore
        // interrupts the attempt.
        let restored = try await orchestrator.restoreTaskGraph(claimed, sessionID: "root")
        #expect(restored.id == "graph")
        #expect(!restored.hasActiveAttempt)
        #expect(try await orchestrator.task(sessionID: "root", taskID: "a").task.status == .blocked)
        #expect(try await orchestrator.graphSnapshot(sessionID: "root")?.id == "graph")
    }

    @Test
    func supervisedRootSavesPlanDraftsOnlyAsNewOrNonCurrentGraphs() async throws {
        let orchestrator = SessionTaskOrchestrator()
        _ = try await orchestrator.reserveDelegatedCoordinator(
            rootSessionID: "root", executionSessionID: Self.coordinatorSessionID
        )
        // The coordinator's current graph comes from the plan `plan`.
        _ = try await orchestrator.createGraph(
            sessionID: Self.coordinatorSessionID, id: "plan", source: .plan(planID: "plan"),
            state: .draft, tasks: [TaskDefinition(id: "plan-1", title: "Do plan")]
        )
        let current = try #require(try await orchestrator.graphSnapshot(sessionID: "root"))

        await #expect(throws: Self.supervisedRootDenial()) {
            _ = try await orchestrator.savePlanDraft(
                Self.savedPlan(id: "plan"), sessionID: "root",
                tasks: [TaskDefinition(id: "plan-1", title: "Rewritten")]
            )
        }

        // New and non-current drafts stay allowed.
        let created = try await orchestrator.savePlanDraft(
            Self.savedPlan(id: "other"), sessionID: "root",
            tasks: [TaskDefinition(id: "other-1", title: "Do other")]
        )
        let rewritten = try await orchestrator.savePlanDraft(
            Self.savedPlan(id: "other"), sessionID: "root",
            tasks: [TaskDefinition(id: "other-1", title: "Do other again")]
        )
        #expect(rewritten.revision > created.revision)

        // A batch that would rewrite the current graph saves nothing.
        await #expect(throws: Self.supervisedRootDenial()) {
            _ = try await orchestrator.savePlanDrafts(
                [
                    SavedPlanDraft(
                        savedPlan: Self.savedPlan(id: "other"),
                        tasks: [TaskDefinition(id: "other-1", title: "Batch")]
                    ),
                    SavedPlanDraft(
                        savedPlan: Self.savedPlan(id: "plan"),
                        tasks: [TaskDefinition(id: "plan-1", title: "Batch")]
                    ),
                ],
                sessionID: "root"
            )
        }
        #expect(try await orchestrator.graphSnapshot(sessionID: "root") == current)
        #expect(try await orchestrator.graphSnapshot(sessionID: "root", graphID: "other") == rewritten)

        // Without supervision the current draft is rewritten and detached,
        // as before.
        await orchestrator.unregisterDelegatedSession(executionSessionID: Self.coordinatorSessionID)
        let detached = try await orchestrator.savePlanDraft(
            Self.savedPlan(id: "plan"), sessionID: "root",
            tasks: [TaskDefinition(id: "plan-1", title: "Rewritten")]
        )
        #expect(detached.tasks.map(\.title) == ["Rewritten"])
        #expect(try await orchestrator.graphSnapshot(sessionID: "root") == nil)
    }

    // MARK: Resumable graphs

    @Test
    func resumeTaskGraphRequiresRootAccess() async throws {
        let (orchestrator, _) = try await makeCoordinatedGraph()
        let workingDirectory = Self.unusedWorkingDirectory()
        let claim = try #require(try await orchestrator.claimTasks(
            sessionID: Self.coordinatorSessionID, claims: [TaskClaim(taskID: "a", agentID: "worker")]
        ).first)
        try await orchestrator.registerExecutionScope(
            executionSessionID: "worker_session",
            scope: TaskExecutionScope(
                rootSessionID: "root", graphID: claim.graphID,
                taskID: claim.taskID, attemptID: claim.attemptID
            )
        )
        try await orchestrator.registerDelegatedSession(
            executionSessionID: "child_session", rootSessionID: "root"
        )
        let before = try #require(try await orchestrator.graphSnapshot(sessionID: "root"))

        await #expect(throws: Self.supervisedRootDenial()) {
            _ = try await orchestrator.resumeTaskGraph(
                Self.resumable(sessionID: "root", graphID: "graph"),
                workingDirectory: workingDirectory
            )
        }
        for delegated in ["worker_session", "child_session"] {
            await #expect(throws: Self.childWithoutTaskDenial) {
                _ = try await orchestrator.resumeTaskGraph(
                    Self.resumable(sessionID: delegated, graphID: "graph"),
                    workingDirectory: workingDirectory
                )
            }
        }

        // The source of an adoption needs root access too.
        let sources: [(sessionID: String, denial: SessionTaskOrchestratorError)] = [
            ("root", Self.supervisedRootDenial()),
            ("worker_session", Self.childWithoutTaskDenial),
            ("child_session", Self.childWithoutTaskDenial),
        ]
        for source in sources {
            await #expect(throws: source.denial) {
                _ = try await orchestrator.adoptResumableTaskGraph(
                    Self.resumable(sessionID: source.sessionID, graphID: "graph"),
                    intoSessionID: "other_root",
                    workingDirectory: workingDirectory
                )
            }
        }

        #expect(try await orchestrator.graphSnapshot(sessionID: "root") == before)
        #expect(await orchestrator.sessionStates.keys.sorted() == ["root"])
        #expect(await orchestrator.registeredSessionIDs() == ["root"])
    }

    @Test
    func delegatedCoordinatorResumesAndAdoptsTheRootGraphs() async throws {
        let orchestrator = SessionTaskOrchestrator()
        _ = try await orchestrator.reserveDelegatedCoordinator(
            rootSessionID: "root", executionSessionID: Self.coordinatorSessionID
        )
        let workingDirectory = Self.unusedWorkingDirectory()
        _ = try await orchestrator.createGraph(
            sessionID: Self.coordinatorSessionID, id: "first", source: .manual, state: .draft,
            tasks: [TaskDefinition(id: "a", title: "A")]
        )
        _ = try await orchestrator.createGraph(
            sessionID: Self.coordinatorSessionID, id: "second", source: .manual, state: .draft,
            tasks: [TaskDefinition(id: "b", title: "B")],
            makeCurrent: false
        )

        // The coordinator session stands for the root it owns.
        let resumed = try await orchestrator.resumeTaskGraph(
            Self.resumable(sessionID: Self.coordinatorSessionID, graphID: "first"),
            workingDirectory: workingDirectory
        )
        #expect(resumed.state == .active)
        #expect(try await orchestrator.graphSnapshot(sessionID: "root")?.id == "first")

        // Adopting a root graph into the coordinator resumes it in place.
        let adopted = try await orchestrator.adoptResumableTaskGraph(
            Self.resumable(sessionID: "root", graphID: "second"),
            intoSessionID: Self.coordinatorSessionID,
            workingDirectory: workingDirectory
        )
        #expect(adopted.id == "second")
        #expect(adopted.state == .active)
        #expect(try await orchestrator.graphSnapshot(sessionID: "root")?.id == "second")
        #expect(try await orchestrator.graphSnapshot(sessionID: "root", graphID: "first")?.state == .archived)
        #expect(await orchestrator.sessionStates.keys.sorted() == ["root"])
    }

    @Test
    func supervisedRootCannotDriveTheWorkflowOrResumableGraphs() async throws {
        let orchestrator = SessionTaskOrchestrator()
        _ = try await orchestrator.reserveDelegatedCoordinator(
            rootSessionID: "root", executionSessionID: Self.coordinatorSessionID
        )
        let workflow = try await orchestrator.createGraph(
            sessionID: Self.coordinatorSessionID, id: "workflow", source: .workflow, state: .active,
            tasks: [TaskDefinition(id: "w", title: "W")],
            originalGoal: "Ship it"
        )
        let workingDirectory = Self.unusedWorkingDirectory()
        let denied = Self.supervisedRootDenial()

        await #expect(throws: denied) {
            _ = try await orchestrator.updateWorkflow(
                sessionID: "root", graphID: workflow.id, state: .awaitingUser,
                message: "Question?", expectedRevision: workflow.revision
            )
        }
        await #expect(throws: denied) {
            _ = try await orchestrator.resumeWorkflow(sessionID: "root", expectedGraph: workflow)
        }
        await #expect(throws: denied) {
            try await orchestrator.rollbackWorkflowResume(
                sessionID: "root", previousGraph: workflow, resumedGraph: workflow
            )
        }
        await #expect(throws: denied) {
            _ = try await orchestrator.adoptResumableTaskGraph(
                Self.resumable(sessionID: "old_session", graphID: "old"),
                intoSessionID: "root",
                workingDirectory: workingDirectory
            )
        }
        await #expect(throws: denied) {
            try await orchestrator.removeResumableTaskGraphs(
                [Self.resumable(sessionID: "root", graphID: "workflow")],
                workingDirectory: workingDirectory
            )
        }
        #expect(try await orchestrator.graphSnapshot(sessionID: "root") == workflow)
        #expect(await orchestrator.sessionStates.keys.sorted() == ["root"])

        // The coordinator drives the same workflow.
        let paused = try await orchestrator.updateWorkflow(
            sessionID: Self.coordinatorSessionID, graphID: workflow.id, state: .awaitingUser,
            message: "Question?", expectedRevision: workflow.revision
        )
        let resumed = try await orchestrator.resumeWorkflow(
            sessionID: Self.coordinatorSessionID, expectedGraph: paused
        )
        #expect(resumed.workflow?.state == .running)
    }

    // MARK: Events and persistence through the coordinator session

    @Test
    func delegatedCoordinatorMutationsReachRootObservers() async throws {
        let orchestrator = SessionTaskOrchestrator()
        _ = try await orchestrator.reserveDelegatedCoordinator(
            rootSessionID: "root", executionSessionID: Self.coordinatorSessionID
        )
        let rootEvents = await orchestrator.events(sessionID: "root")
        let coordinatorEvents = await orchestrator.events(sessionID: Self.coordinatorSessionID)

        let graph = try await orchestrator.createGraph(
            sessionID: Self.coordinatorSessionID, id: "graph", source: .manual, state: .active,
            tasks: [TaskDefinition(id: "a", title: "A")]
        )
        var rootIterator = rootEvents.makeAsyncIterator()
        let createdEvent = await rootIterator.next()
        let created = try #require(createdEvent)
        #expect(created.sessionID == "root")
        #expect(created.kind == .created)
        #expect(created.graphID == "graph")
        #expect(created.revision == graph.revision)
        // An observer of the coordinator session watches the root graph.
        var coordinatorIterator = coordinatorEvents.makeAsyncIterator()
        let coordinatorEvent = await coordinatorIterator.next()
        #expect(coordinatorEvent == created)

        let updated = try await orchestrator.updateTask(
            sessionID: Self.coordinatorSessionID, taskID: "a",
            update: TaskUpdate(status: .inProgress)
        )
        let nextEvent = await rootIterator.next()
        let taskEvent = try #require(nextEvent)
        #expect(taskEvent.sessionID == "root")
        #expect(taskEvent.graphID == "graph")
        #expect(taskEvent.revision == updated.graphRevision)
    }

    @Test
    func flushingTheDelegatedCoordinatorSessionPersistsTheRootGraph() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "SessionTaskOrchestratorTests-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        let support = directory.appendingPathComponent("support", isDirectory: true)
        let working = directory.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: working, withIntermediateDirectories: true)

        let store = SessionTaskGraphStore(supportDirectoryURL: support)
        let orchestrator = SessionTaskOrchestrator(store: store)
        try await orchestrator.registerSession(id: "root", workingDirectory: working)
        _ = try await orchestrator.reserveDelegatedCoordinator(
            rootSessionID: "root", executionSessionID: Self.coordinatorSessionID
        )
        // A root state installed without persisting it.
        let graph = try await SessionTaskOrchestrator().createGraph(
            sessionID: "root", id: "graph", source: .manual, state: .active,
            tasks: [TaskDefinition(id: "a", title: "A")]
        )
        try await orchestrator.restoreCheckpoint(
            SessionTaskGraphCheckpoint(sessionID: "root", currentGraphID: "graph", graphs: [graph]),
            interruptActiveAttempts: false,
            persist: false
        )
        #expect(try store.load(sessionID: "root", workingDirectory: working) == nil)

        try await orchestrator.flush(sessionID: " \(Self.coordinatorSessionID) ")

        let checkpoint = try #require(try store.load(sessionID: "root", workingDirectory: working))
        #expect(checkpoint.sessionID == "root")
        #expect(checkpoint.currentGraphID == "graph")
        #expect(checkpoint.graphs.map(\.id) == ["graph"])
        #expect(checkpoint.graphs.first?.tasks.map(\.id) == ["a"])
        let coordinatorFileURL = store.checkpointFileURL(
            sessionID: Self.coordinatorSessionID, workingDirectory: working
        )
        #expect(!FileManager.default.fileExists(atPath: coordinatorFileURL.path))
    }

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

    private static func savedPlan(id: String) -> TaskGraphSavedPlan {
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

    private static func resumable(sessionID: String, graphID: String) -> ResumableTaskGraph {
        ResumableTaskGraph(
            sessionID: sessionID, graphID: graphID, state: .draft, source: .manual,
            totalTaskCount: 1, pendingTaskCount: 1, updatedAt: Date()
        )
    }

    /// A unique working directory that is never created: without a store
    /// the orchestrator only records it.
    private static func unusedWorkingDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(
            "SessionTaskOrchestratorTests-\(UUID().uuidString)",
            isDirectory: true
        )
    }

    private func makeTwoTaskGraph(rootSessionID: String) async throws -> SessionTaskOrchestrator {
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
