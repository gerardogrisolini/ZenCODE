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

    @Test
    func taskRecordPercentCompleteIsAnOptionalPersistedKey() throws {
        let json = """
        {
            "id": "legacy",
            "title": "Legacy task",
            "order": 1,
            "status": "pending",
            "priority": "normal",
            "createdAt": 0,
            "updatedAt": 0
        }
        """.data(using: .utf8)!
        var record = try JSONDecoder().decode(TaskRecord.self, from: json)
        #expect(record.percentComplete == nil)

        record.percentComplete = 40
        let decoded = try JSONDecoder().decode(TaskRecord.self, from: JSONEncoder().encode(record))
        #expect(decoded.percentComplete == 40)
    }

    @Test
    func taskRecordPercentCompleteNeverKeepsACheckpointFromOpening() throws {
        let encoded = try PropertyListEncoder().encode(TaskRecord(id: "a", title: "A", order: 1))
        var plist = try #require(
            PropertyListSerialization.propertyList(from: encoded, format: nil) as? [String: Any]
        )
        let cases: [(stored: Any, expected: Int?)] = [(42.5, 43), (1e100, 100), ("45%", nil)]
        for (stored, expected) in cases {
            plist["percentComplete"] = stored
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
            let record = try PropertyListDecoder().decode(TaskRecord.self, from: data)
            #expect(record.percentComplete == expected)
        }
    }

    @Test
    func scopedProgressReportBelongsToItsAttempt() async throws {
        let orchestrator = try await makeTwoTaskGraph()
        let first = try #require(try await orchestrator.claimTasks(
            sessionID: "session",
            claims: [TaskClaim(taskID: "a", agentID: "agent-a")]
        ).first)
        try await orchestrator.registerExecutionScope(
            executionSessionID: "worker",
            scope: TaskExecutionScope(
                rootSessionID: "session", graphID: first.graphID,
                taskID: first.taskID, attemptID: first.attemptID
            )
        )
        let reported = try await orchestrator.updateTask(
            sessionID: "worker", taskID: "a", update: TaskUpdate(percentComplete: 40)
        )
        #expect(reported.task.percentComplete == 40)

        _ = try await orchestrator.failAttempt(
            sessionID: "session", taskID: "a", attemptID: first.attemptID, error: "boom"
        )
        _ = try await orchestrator.retryTask(sessionID: "session", taskID: "a")
        let second = try #require(try await orchestrator.claimTasks(
            sessionID: "session",
            claims: [TaskClaim(taskID: "a", agentID: "agent-b")]
        ).first)
        #expect(try await orchestrator.task(sessionID: "session", taskID: "a").task.percentComplete == nil)

        _ = try await orchestrator.completeAttempt(
            sessionID: "session", taskID: "a", attemptID: second.attemptID,
            output: "A done", requiresValidation: false
        )
        _ = try await orchestrator.claimTasks(
            sessionID: "session",
            claims: [TaskClaim(taskID: "b", agentID: "agent-b")]
        )
        _ = try await orchestrator.updateTask(
            sessionID: "session", taskID: "b", update: TaskUpdate(percentComplete: 40)
        )
        let tasks = try await orchestrator.listTasks(sessionID: "session")
        #expect(tasks.map { TaskPresentation.completionPercent(of: $0.task) } == [100, 40])
        #expect(TaskPresentation.overallPercent(of: tasks) == 70)
    }

    @Test
    func scopedSessionKeepsItsLimitsOnTheRootGraph() async throws {
        let orchestrator = try await makeTwoTaskGraph()
        let claim = try #require(try await orchestrator.claimTasks(
            sessionID: "session",
            claims: [TaskClaim(taskID: "a", agentID: "worker")]
        ).first)
        let scope = TaskExecutionScope(
            rootSessionID: "session", graphID: claim.graphID,
            taskID: claim.taskID, attemptID: claim.attemptID
        )
        await #expect(throws: SessionTaskOrchestratorError.permissionDenied(
            "A delegated execution session must differ from its root session."
        )) {
            try await orchestrator.registerExecutionScope(executionSessionID: "session", scope: scope)
        }
        try await orchestrator.registerExecutionScope(executionSessionID: "worker", scope: scope)

        #expect(try await orchestrator.listTasks(sessionID: "worker").map(\.task.id) == ["a"])
        _ = try await orchestrator.updateTask(
            sessionID: "worker", taskID: "a", update: TaskUpdate(output: "progress")
        )
        await #expect(throws: SessionTaskOrchestratorError.permissionDenied(
            "A delegated sub-agent may only append progress output to its own attempt."
        )) {
            _ = try await orchestrator.updateTask(
                sessionID: "worker", taskID: "a", update: TaskUpdate(title: "Hijacked")
            )
        }
        #expect(try await orchestrator.completeAttempt(
            sessionID: "worker", taskID: "a", attemptID: claim.attemptID,
            output: "A done", requiresValidation: false
        ))
        #expect(try await orchestrator.task(sessionID: "session", taskID: "a").task.status == .completed)
    }

    /// The runtime ends the attempts of its agents with the root session ID.
    @Test
    func theEndOfAnAttemptDecidesTheStatusOfItsTask() async throws {
        let orchestrator = SessionTaskOrchestrator()
        let taskIDs = ["running", "completed", "failed", "cancelled", "interrupted"]
        _ = try await orchestrator.createGraph(
            sessionID: "session", id: "graph", source: .manual, state: .active,
            tasks: taskIDs.map { TaskDefinition(id: $0, title: $0.capitalized) }
        )
        let receipts = try await orchestrator.claimTasks(
            sessionID: "session",
            claims: taskIDs.map { TaskClaim(taskID: $0, agentID: "agent-\($0)") }
        )
        let attempts = Dictionary(uniqueKeysWithValues: receipts.map { ($0.taskID, $0.attemptID) })
        for taskID in taskIDs {
            #expect(try await orchestrator.markAttemptRunning(
                sessionID: "session", taskID: taskID, attemptID: try #require(attempts[taskID])
            ))
        }
        #expect(try await orchestrator.completeAttempt(
            sessionID: "session", taskID: "completed", attemptID: try #require(attempts["completed"]),
            output: "done", requiresValidation: false
        ))
        #expect(try await orchestrator.failAttempt(
            sessionID: "session", taskID: "failed", attemptID: try #require(attempts["failed"]),
            error: "boom"
        ))
        #expect(try await orchestrator.cancelAttempt(
            sessionID: "session", taskID: "cancelled", attemptID: try #require(attempts["cancelled"])
        ))
        #expect(try await orchestrator.interruptAttempt(
            sessionID: "session", taskID: "interrupted", attemptID: try #require(attempts["interrupted"])
        ))

        let statuses = Dictionary(uniqueKeysWithValues: try await orchestrator
            .listTasks(sessionID: "session").map { ($0.task.id, $0.task.status) })
        #expect(statuses == [
            "running": .inProgress,
            "completed": .completed,
            "failed": .failed,
            "cancelled": .cancelled,
            "interrupted": .blocked,
        ])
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
}
