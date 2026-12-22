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
    static let coordinatorSessionID = "coordinator_session"

    static let childWithoutTaskDenial = SessionTaskOrchestratorError.permissionDenied(
        "A delegated sub-agent cannot mutate the task graph or control task lifecycle."
    )

    static func supervisedRootDenial(
        coordinatorSessionID: String = coordinatorSessionID
    ) -> SessionTaskOrchestratorError {
        .permissionDenied(
            "Delegated coordinator session '\(coordinatorSessionID)' owns this session's task graph. Close the delegated coordinator with agent.close to take the task graph back."
        )
    }

    /// A root session supervised by `coordinator_session`, which owns an
    /// active graph `graph` with `a` and `b` (depending on `a`).
    func makeCoordinatedGraph() async throws -> (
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
}
