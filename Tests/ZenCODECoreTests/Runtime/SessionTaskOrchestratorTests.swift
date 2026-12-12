//
//  SessionTaskOrchestratorTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct SessionTaskOrchestratorTests {
    @Test
    func creationIsAtomicWhenDependencyIsMissing() async throws {
        let orchestrator = SessionTaskOrchestrator()
        await #expect(throws: SessionTaskOrchestratorError.self) {
            _ = try await orchestrator.createGraph(
                sessionID: "session", id: "graph", source: .manual, state: .active,
                tasks: [
                    TaskDefinition(id: "a", title: "A"),
                    TaskDefinition(id: "b", title: "B", dependsOn: ["missing"]),
                ]
            )
        }
        #expect(try await orchestrator.graphSnapshot(sessionID: "session") == nil)
    }

    @Test
    func rejectsDuplicateSelfAndCyclicDependencies() async throws {
        let duplicate = SessionTaskOrchestrator()
        await #expect(throws: SessionTaskOrchestratorError.self) {
            _ = try await duplicate.createGraph(
                sessionID: "session", id: "duplicate", source: .manual, state: .active,
                tasks: [
                    TaskDefinition(id: "a", title: "A"),
                    TaskDefinition(id: "a", title: "Again"),
                ]
            )
        }

        let selfDependency = SessionTaskOrchestrator()
        await #expect(throws: SessionTaskOrchestratorError.self) {
            _ = try await selfDependency.createGraph(
                sessionID: "session", id: "self", source: .manual, state: .active,
                tasks: [TaskDefinition(id: "a", title: "A", dependsOn: ["a"])]
            )
        }

        let cycle = SessionTaskOrchestrator()
        await #expect(throws: SessionTaskOrchestratorError.self) {
            _ = try await cycle.createGraph(
                sessionID: "session", id: "cycle", source: .manual, state: .active,
                tasks: [
                    TaskDefinition(id: "a", title: "A", dependsOn: ["b"]),
                    TaskDefinition(id: "b", title: "B", dependsOn: ["a"]),
                ]
            )
        }
    }

    @Test
    func runnableTasksRespectDependenciesAndPriorityOrder() async throws {
        let orchestrator = SessionTaskOrchestrator()
        _ = try await orchestrator.createGraph(
            sessionID: "session", id: "graph", source: .manual, state: .active,
            tasks: [
                TaskDefinition(id: "normal", title: "Normal", order: 1),
                TaskDefinition(id: "high-b", title: "High B", order: 3, priority: .high),
                TaskDefinition(id: "high-a", title: "High A", order: 2, priority: .high),
                TaskDefinition(id: "dependent", title: "Dependent", order: 4, dependsOn: ["normal"]),
            ]
        )

        let runnable = try await orchestrator.listTasks(sessionID: "session", runnableOnly: true)
        #expect(runnable.map(\.task.id) == ["high-a", "high-b", "normal"])
        let dependent = try await orchestrator.task(sessionID: "session", taskID: "dependent")
        #expect(!dependent.isRunnable)
        #expect(dependent.blockedBy == ["normal"])
    }

    @Test
    func completionUnlocksDependentsAndCompletesGraph() async throws {
        let orchestrator = try await makeTwoTaskGraph()
        let first = try #require(try await orchestrator.claimTasks(
            sessionID: "session",
            claims: [TaskClaim(taskID: "a", agentID: "agent-a")]
        ).first)
        let running = try await orchestrator.task(sessionID: "session", taskID: "a")
        #expect(running.task.status == .inProgress)
        #expect(running.blockedReason == nil)
        #expect(try await orchestrator.completeAttempt(
            sessionID: "session", taskID: "a", attemptID: first.attemptID,
            output: "A done", requiresValidation: false
        ))
        #expect(try await orchestrator.task(sessionID: "session", taskID: "b").isRunnable)

        let second = try #require(try await orchestrator.claimTasks(
            sessionID: "session",
            claims: [TaskClaim(taskID: "b", agentID: "agent-b")]
        ).first)
        #expect(try await orchestrator.completeAttempt(
            sessionID: "session", taskID: "b", attemptID: second.attemptID,
            output: "B done", requiresValidation: false
        ))
        #expect(try await orchestrator.graphSnapshot(sessionID: "session")?.state == .completed)
    }

    @Test
    func failureBlocksDescendantAndRetryPreservesHistory() async throws {
        let orchestrator = try await makeTwoTaskGraph()
        let first = try #require(try await orchestrator.claimTasks(
            sessionID: "session",
            claims: [TaskClaim(taskID: "a", agentID: "agent-a")]
        ).first)
        #expect(try await orchestrator.failAttempt(
            sessionID: "session", taskID: "a", attemptID: first.attemptID,
            error: "boom", output: "partial"
        ))

        let dependent = try await orchestrator.task(sessionID: "session", taskID: "b")
        #expect(dependent.task.status == .pending)
        #expect(!dependent.isRunnable)
        #expect(dependent.blockedReason == "dependency a failed")

        let retried = try await orchestrator.retryTask(sessionID: "session", taskID: "a")
        #expect(retried.task.status == .pending)
        #expect(retried.task.attempts.count == 1)
        #expect(retried.task.attempts[0].status == .failed)
        #expect(retried.task.attempts[0].output == "partial")
        #expect(retried.task.attempts[0].error == "boom")
        let second = try #require(try await orchestrator.claimTasks(
            sessionID: "session",
            claims: [TaskClaim(taskID: "a", agentID: "agent-a-2")]
        ).first)
        #expect(second.ordinal == 2)
    }

    @Test
    func revisionAndAttemptFencingRejectStaleEvents() async throws {
        let orchestrator = SessionTaskOrchestrator()
        _ = try await orchestrator.createGraph(
            sessionID: "session", id: "graph", source: .manual, state: .active,
            tasks: [TaskDefinition(id: "a", title: "A")]
        )
        let original = try await orchestrator.task(sessionID: "session", taskID: "a")
        _ = try await orchestrator.updateTask(
            sessionID: "session", taskID: "a",
            update: TaskUpdate(title: "Updated", expectedRevision: original.task.revision)
        )
        await #expect(throws: SessionTaskOrchestratorError.self) {
            _ = try await orchestrator.updateTask(
                sessionID: "session", taskID: "a",
                update: TaskUpdate(title: "Stale", expectedRevision: original.task.revision)
            )
        }

        let first = try #require(try await orchestrator.claimTasks(
            sessionID: "session", claims: [TaskClaim(taskID: "a", agentID: "old")]
        ).first)
        _ = try await orchestrator.failAttempt(
            sessionID: "session", taskID: "a", attemptID: first.attemptID, error: "failed"
        )
        _ = try await orchestrator.retryTask(sessionID: "session", taskID: "a")
        let second = try #require(try await orchestrator.claimTasks(
            sessionID: "session", claims: [TaskClaim(taskID: "a", agentID: "new")]
        ).first)
        #expect(!(try await orchestrator.completeAttempt(
            sessionID: "session", taskID: "a", attemptID: first.attemptID,
            output: "late", requiresValidation: false
        )))
        #expect(try await orchestrator.task(
            sessionID: "session", taskID: "a"
        ).task.activeAttemptID == second.attemptID)
    }

    @Test
    func workflowCompletionRequiresValidationAndFailedValidationRequiresRetry() async throws {
        let orchestrator = SessionTaskOrchestrator()
        _ = try await orchestrator.createGraph(
            sessionID: "workflow-session",
            id: "workflow",
            source: .workflow,
            state: .active,
            tasks: [
                TaskDefinition(
                    id: "implementation",
                    title: "Implement",
                    execution: TaskExecutionSpec(executor: .subAgent)
                )
            ]
        )

        let first = try #require(try await orchestrator.claimTasks(
            sessionID: "workflow-session",
            claims: [TaskClaim(taskID: "implementation", agentID: "worker-1")]
        ).first)
        #expect(try await orchestrator.completeAttempt(
            sessionID: "workflow-session",
            taskID: "implementation",
            attemptID: first.attemptID,
            output: "implementation complete",
            requiresValidation: false
        ))

        let awaitingValidation = try await orchestrator.task(
            sessionID: "workflow-session",
            taskID: "implementation"
        ).task
        #expect(awaitingValidation.status == .awaitingValidation)
        #expect(awaitingValidation.activeAttemptID == nil)
        #expect(awaitingValidation.attempts.count == 1)
        #expect(awaitingValidation.attempts[0].id == first.attemptID)
        #expect(awaitingValidation.attempts[0].status == .completed)
        #expect(awaitingValidation.attempts[0].output == "implementation complete")

        let failedValidation = try await orchestrator.validateTaskResult(
            sessionID: "workflow-session",
            taskID: "implementation",
            succeeded: false,
            failureReason: "focused validation failed",
            blocked: true
        )
        #expect(failedValidation.task.status == .failed)
        #expect(failedValidation.task.statusReason == "focused validation failed")

        let retried = try await orchestrator.retryTask(
            sessionID: "workflow-session",
            taskID: "implementation"
        )
        #expect(retried.task.status == .pending)
        #expect(retried.task.attempts.count == 1)
        let second = try #require(try await orchestrator.claimTasks(
            sessionID: "workflow-session",
            claims: [TaskClaim(taskID: "implementation", agentID: "worker-2")]
        ).first)
        #expect(second.ordinal == 2)
        #expect(second.attemptID != first.attemptID)
    }

    @Test
    func manualValidationKeepsBlockedOutcomeForBackwardCompatibility() async throws {
        let orchestrator = SessionTaskOrchestrator()
        _ = try await orchestrator.createGraph(
            sessionID: "manual-session",
            id: "manual",
            source: .manual,
            state: .active,
            tasks: [TaskDefinition(id: "implementation", title: "Implement")]
        )
        let attempt = try #require(try await orchestrator.claimTasks(
            sessionID: "manual-session",
            claims: [TaskClaim(taskID: "implementation", agentID: "worker")]
        ).first)
        _ = try await orchestrator.completeAttempt(
            sessionID: "manual-session",
            taskID: "implementation",
            attemptID: attempt.attemptID,
            output: "implementation complete",
            requiresValidation: true
        )

        let blockedValidation = try await orchestrator.validateTaskResult(
            sessionID: "manual-session",
            taskID: "implementation",
            succeeded: false,
            blocked: true
        )
        #expect(blockedValidation.task.status == .blocked)
    }

    @Test
    func restoreInterruptsRunningAttempt() async throws {
        let source = SessionTaskOrchestrator()
        _ = try await source.createGraph(
            sessionID: "session", id: "graph", source: .manual, state: .active,
            tasks: [TaskDefinition(id: "a", title: "A")]
        )
        _ = try await source.claimTasks(
            sessionID: "session", claims: [TaskClaim(taskID: "a", agentID: "worker")]
        )
        let snapshot = try #require(try await source.graphSnapshot(sessionID: "session"))

        let restored = SessionTaskOrchestrator()
        _ = try await restored.restoreTaskGraph(snapshot, sessionID: "session")
        let task = try await restored.task(sessionID: "session", taskID: "a")
        #expect(task.task.status == .blocked)
        #expect(task.task.activeAttemptID == nil)
        #expect(task.task.attempts.last?.status == .interrupted)
        #expect(task.task.statusReason == "execution interrupted during session restore")
    }

    @Test
    func taskRecordDecodesWithoutComplexityKeyForBackwardCompat() throws {
        let json = """
        {
            "id": "legacy",
            "title": "Legacy task",
            "details": null,
            "order": 1,
            "status": "pending",
            "priority": "normal",
            "dependsOn": [],
            "execution": {"executor": "coordinator", "toolNames": [], "fileScopes": []},
            "acceptanceCriteria": [],
            "activeAttemptID": null,
            "attempts": [],
            "result": null,
            "statusReason": null,
            "revision": 1,
            "createdAt": 0,
            "updatedAt": 0
        }
        """.data(using: .utf8)!
        let record = try JSONDecoder().decode(TaskRecord.self, from: json)
        #expect(record.complexity == 5)
        #expect(record.id == "legacy")
    }

    /// The checkpoint is a property list encoded from `SessionTaskGraphCheckpoint`;
    /// its top-level keys are the persisted format a future change must not alter
    /// silently. The set of keys holds for this state: optional fields that are
    /// nil are omitted from the encoded property list, so a state that sets one
    /// of them persists one more key.
    @Test
    func rootSessionCheckpointPersistsExactlyTheDocumentedTopLevelKeys() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "SessionTaskOrchestratorTests-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? FileManager.default.removeItem(at: root) }
        let support = root.appendingPathComponent("support", isDirectory: true)
        let working = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(
            at: working,
            withIntermediateDirectories: true
        )

        let store = SessionTaskGraphStore(supportDirectoryURL: support)
        let orchestrator = SessionTaskOrchestrator(store: store)
        try await orchestrator.registerSession(id: "root", workingDirectory: working)
        _ = try await orchestrator.createTasks(
            sessionID: "root",
            graphID: "graph",
            tasks: [TaskDefinition(id: "a", title: "A")]
        )

        let fileURL = store.checkpointFileURL(sessionID: "root", workingDirectory: working)
        #expect(FileManager.default.fileExists(atPath: fileURL.path))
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
        // A property list integer bridges to `NSNumber`, not to `Int`, on Linux.
        #expect(
            (checkpoint["schemaVersion"] as? NSNumber)?.intValue
                == SessionTaskGraphCheckpoint.currentSchemaVersion
        )
        #expect(checkpoint["sessionID"] as? String == "root")
        #expect(checkpoint["currentGraphID"] as? String == "graph")
    }

    // MARK: Delegated sessions without a task

    private static let delegatedMutationDenied = SessionTaskOrchestratorError.permissionDenied(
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
        #expect(await orchestrator.delegatedSessions["other_child_session"]?.rootSessionID == "other_root")
        // The registration of the other root keeps restricting its child.
        await #expect(throws: Self.delegatedMutationDenied) {
            _ = try await orchestrator.createTasks(
                sessionID: "other_child_session",
                tasks: [TaskDefinition(id: "a", title: "A")]
            )
        }
    }

    private func makeTwoTaskGraph(sessionID: String = "session") async throws -> SessionTaskOrchestrator {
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
