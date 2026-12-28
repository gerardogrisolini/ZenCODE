//
//  SessionTaskOrchestratorTests+DelegatedWithoutTask.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

extension SessionTaskOrchestratorTests {
    // MARK: Delegated sessions without a task

    static let delegatedMutationDenied = SessionTaskOrchestratorError.permissionDenied(
        "A delegated sub-agent cannot mutate the task graph or control task lifecycle."
    )

    @Test
    func delegatedSessionWithoutTaskCannotMutateTaskGraph() async throws {
        let orchestrator = try await makeTwoTaskGraph(sessionID: "root")
        // A failed task makes `retryTask` otherwise legitimate for the root.
        let claim = try #require(try await orchestrator.claimTasks(
            sessionID: "root",
            claims: [TaskClaim(taskID: "a", agentID: "agent-a")]
        ).first)
        #expect(try await orchestrator.failAttempt(
            sessionID: "root", taskID: "a", attemptID: claim.attemptID, error: "boom"
        ))
        let before = try #require(try await orchestrator.graphSnapshot(sessionID: "root"))

        try await orchestrator.registerDelegatedSession(
            executionSessionID: "child_session",
            rootSessionID: "root"
        )
        let denied = Self.delegatedMutationDenied

        await #expect(throws: denied) {
            _ = try await orchestrator.createTasks(
                sessionID: "child_session",
                tasks: [TaskDefinition(id: "private", title: "Private")]
            )
        }
        await #expect(throws: denied) {
            _ = try await orchestrator.createGraph(
                sessionID: "child_session", id: "private", source: .manual, state: .active,
                tasks: [TaskDefinition(id: "private", title: "Private")]
            )
        }
        await #expect(throws: denied) {
            _ = try await orchestrator.activateGraph(id: "graph", sessionID: "child_session")
        }
        await #expect(throws: denied) {
            _ = try await orchestrator.retryTask(
                sessionID: "child_session", taskID: "a", graphID: "graph"
            )
        }
        await #expect(throws: denied) {
            _ = try await orchestrator.cancelTask(
                sessionID: "child_session", taskID: "a", graphID: "graph"
            )
        }
        await #expect(throws: denied) {
            _ = try await orchestrator.updateTask(
                sessionID: "child_session", taskID: "a", graphID: "graph",
                update: TaskUpdate(title: "Hijacked")
            )
        }
        await #expect(throws: denied) {
            _ = try await orchestrator.claimTasks(
                sessionID: "child_session", graphID: "graph",
                claims: [TaskClaim(taskID: "a", agentID: "worker")]
            )
        }
        await #expect(throws: denied) {
            try await orchestrator.releaseTasklessDelegationReservation(
                sessionID: "child_session", reservationID: UUID()
            )
        }
        await #expect(throws: denied) {
            _ = try await orchestrator.archiveGraph(id: "graph", sessionID: "child_session")
        }
        await #expect(throws: denied) {
            _ = try await orchestrator.removeGraph(id: "graph", sessionID: "child_session")
        }
        await #expect(throws: denied) {
            try await orchestrator.clearTaskGraphs(sessionID: "child_session")
        }

        // No private graph was created and the root graph is untouched.
        #expect(await orchestrator.sessionStates["child_session"] == nil)
        #expect(await orchestrator.sessionStates.keys.sorted() == ["root"])
        #expect(try await orchestrator.graphSnapshot(sessionID: "root") == before)
    }

    @Test
    func delegatedSessionWithoutTaskStillSeesNoGraph() async throws {
        let orchestrator = try await makeTwoTaskGraph(sessionID: "root")
        try await orchestrator.registerDelegatedSession(
            executionSessionID: "child_session",
            rootSessionID: "root"
        )

        // Reads are not resolved to the root: the child has no graph of its own.
        #expect(try await orchestrator.graphSnapshot(sessionID: "child_session") == nil)
        #expect(try await orchestrator.graphSnapshots(sessionID: "child_session").isEmpty)
        #expect(try await orchestrator.listTasks(sessionID: "child_session").isEmpty)
        await #expect(throws: SessionTaskOrchestratorError.taskNotFound("a")) {
            _ = try await orchestrator.task(sessionID: "child_session", taskID: "a")
        }
        #expect(await orchestrator.sessionStates["child_session"] == nil)
        #expect(try await orchestrator.graphSnapshot(sessionID: "root")?.id == "graph")
    }

    @Test
    func unregisteredDelegatedSessionBehavesAsRootSession() async throws {
        let orchestrator = SessionTaskOrchestrator()
        try await orchestrator.registerDelegatedSession(
            executionSessionID: "child_session",
            rootSessionID: "root"
        )
        await #expect(throws: Self.delegatedMutationDenied) {
            _ = try await orchestrator.createTasks(
                sessionID: "child_session",
                tasks: [TaskDefinition(id: "a", title: "A")]
            )
        }

        await orchestrator.unregisterDelegatedSession(executionSessionID: "child_session")
        // Idempotent: unknown and blank IDs are ignored.
        await orchestrator.unregisterDelegatedSession(executionSessionID: "child_session")
        await orchestrator.unregisterDelegatedSession(executionSessionID: "never_registered")
        await orchestrator.unregisterDelegatedSession(executionSessionID: "")
        await orchestrator.unregisterDelegatedSession(executionSessionID: "  \n")

        let graph = try await orchestrator.createTasks(
            sessionID: "child_session",
            tasks: [TaskDefinition(id: "a", title: "A")]
        )
        #expect(graph.tasks.map(\.id) == ["a"])
        #expect(await orchestrator.sessionStates["child_session"] != nil)
    }

    @Test
    func registerDelegatedSessionRejectsEquivalentOrBlankIDs() async throws {
        let orchestrator = SessionTaskOrchestrator()
        let sameSession = SessionTaskOrchestratorError.permissionDenied(
            "A delegated session must differ from its root session."
        )
        await #expect(throws: sameSession) {
            try await orchestrator.registerDelegatedSession(
                executionSessionID: "root",
                rootSessionID: "root"
            )
        }
        // IDs are compared after normalization.
        await #expect(throws: sameSession) {
            try await orchestrator.registerDelegatedSession(
                executionSessionID: "  root\n",
                rootSessionID: "root"
            )
        }
        await #expect(throws: SessionTaskOrchestratorError.invalidSessionID) {
            try await orchestrator.registerDelegatedSession(
                executionSessionID: " ",
                rootSessionID: "root"
            )
        }
        await #expect(throws: SessionTaskOrchestratorError.invalidSessionID) {
            try await orchestrator.registerDelegatedSession(
                executionSessionID: "child_session",
                rootSessionID: ""
            )
        }

        // A rejected registration leaves the session usable as a root session.
        #expect(await orchestrator.delegatedSessions.isEmpty)
        _ = try await orchestrator.createTasks(
            sessionID: "root",
            tasks: [TaskDefinition(id: "a", title: "A")]
        )
    }

    @Test
    func discardingRootSessionRemovesItsDelegatedSessions() async throws {
        let orchestrator = SessionTaskOrchestrator()
        try await orchestrator.registerDelegatedSession(
            executionSessionID: "child_session",
            rootSessionID: "root"
        )
        try await orchestrator.registerDelegatedSession(
            executionSessionID: "other_child_session",
            rootSessionID: "other_root"
        )
        #expect(await orchestrator.delegatedSessions.keys.sorted()
            == ["child_session", "other_child_session"])

        try await orchestrator.discardSession(id: "root")

        #expect(await orchestrator.delegatedSessions.keys.sorted() == ["other_child_session"])
        #expect(await orchestrator.delegatedSessions["child_session"] == nil)
        #expect(await orchestrator.delegatedSessions["other_child_session"] == "other_root")
        // The registration of the other root keeps restricting its child.
        await #expect(throws: Self.delegatedMutationDenied) {
            _ = try await orchestrator.createTasks(
                sessionID: "other_child_session",
                tasks: [TaskDefinition(id: "a", title: "A")]
            )
        }
    }

    /// Only the unregistration, after the backend shutdown, ends the
    /// restriction of a child.
    @Test
    func discardingADelegatedSessionKeepsItsRegistration() async throws {
        let orchestrator = try await makeTwoTaskGraph(sessionID: "root")
        let before = try #require(try await orchestrator.graphSnapshot(sessionID: "root"))
        try await orchestrator.registerDelegatedSession(
            executionSessionID: "child_session", rootSessionID: "root"
        )

        try await orchestrator.discardSession(id: "child_session")

        #expect(try await orchestrator.graphSnapshot(sessionID: "root") == before)
        await #expect(throws: Self.delegatedMutationDenied) {
            _ = try await orchestrator.createTasks(
                sessionID: "child_session", tasks: [TaskDefinition(id: "x", title: "X")]
            )
        }
    }

    @Test
    func registerDelegatedSessionRefusesASessionWithAnotherRole() async throws {
        let orchestrator = try await makeTwoTaskGraph(sessionID: "root")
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
        _ = try await orchestrator.createTasks(
            sessionID: "owner_session", tasks: [TaskDefinition(id: "o", title: "O")]
        )

        for (sessionID, reason) in [
            ("worker_session", "already has a task execution scope"),
            ("owner_session", "has task graph state of its own"),
        ] {
            await #expect(throws: SessionTaskOrchestratorError.permissionDenied(
                "Session '\(sessionID)' \(reason), so it cannot be registered as a delegated session."
            )) {
                try await orchestrator.registerDelegatedSession(
                    executionSessionID: sessionID, rootSessionID: "other_root"
                )
            }
        }
        // Registering the same child again is allowed.
        for _ in 0..<2 {
            try await orchestrator.registerDelegatedSession(
                executionSessionID: "child_session", rootSessionID: "root"
            )
        }
        #expect(await orchestrator.delegatedSessions == ["child_session": "root"])
        #expect(await orchestrator.executionScope(for: "worker_session")?.rootSessionID == "root")
    }

    func makeTwoTaskGraph(sessionID: String = "session") async throws -> SessionTaskOrchestrator {
        let orchestrator = SessionTaskOrchestrator()
        _ = try await orchestrator.createGraph(
            sessionID: sessionID, id: "graph", source: .manual, state: .active,
            tasks: [
                TaskDefinition(id: "a", title: "A", order: 1),
                TaskDefinition(id: "b", title: "B", order: 2, dependsOn: ["a"]),
            ]
        )
        return orchestrator
    }
}
