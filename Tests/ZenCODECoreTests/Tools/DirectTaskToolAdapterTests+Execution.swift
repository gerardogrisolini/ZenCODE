//
//  DirectTaskToolAdapterTests+Execution.swift
//  ZenCODE
//
//  Execution tests of the task tool adapter: workflow creation and
//  validation, delegated scopes, legacy input forms and retries.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

extension DirectTaskToolAdapterTests {

    @Test
    func workflowValidationFailureIsRetriedThroughTaskAdapterBeforeANewClaim() async throws {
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
        _ = try await orchestrator.completeAttempt(
            sessionID: "workflow-session",
            taskID: "implementation",
            attemptID: first.attemptID,
            output: "implementation complete",
            requiresValidation: false
        )
        _ = try await orchestrator.validateTaskResult(
            sessionID: "workflow-session",
            taskID: "implementation",
            succeeded: false,
            failureReason: "validation failed"
        )

        let adapter = DirectTaskToolAdapter(orchestrator: orchestrator)
        _ = try await adapter.execute(
            sessionID: "workflow-session",
            toolCall: call(name: "tasks.retry", arguments: ["id": "implementation"])
        )

        let pending = try await orchestrator.task(
            sessionID: "workflow-session",
            taskID: "implementation"
        ).task
        #expect(pending.status == .pending)
        #expect(pending.attempts.count == 1)
        let second = try #require(try await orchestrator.claimTasks(
            sessionID: "workflow-session",
            claims: [TaskClaim(taskID: "implementation", agentID: "worker-2")]
        ).first)
        #expect(second.ordinal == 2)
        #expect(second.attemptID != first.attemptID)
    }

    @Test
    func invalidBatchDoesNotPartiallyCreateTasks() async throws {
        let orchestrator = SessionTaskOrchestrator()
        let adapter = DirectTaskToolAdapter(orchestrator: orchestrator)

        await #expect(throws: SessionTaskOrchestratorError.self) {
            _ = try await adapter.execute(
                sessionID: "session",
                toolCall: call(
                    name: "tasks.create",
                    arguments: [
                        "tasks": [
                            ["id": "a", "title": "A"],
                            ["id": "b", "title": "B", "dependsOn": ["missing"]],
                        ]
                    ]
                )
            )
        }
        #expect(try await orchestrator.graphSnapshot(sessionID: "session") == nil)
    }

    @Test
    func executorEnforcesScopedTaskUpdateBeyondAdvertisedDescriptor() async throws {
        let orchestrator = SessionTaskOrchestrator()
        _ = try await orchestrator.createGraph(
            sessionID: "root",
            id: "graph",
            source: .manual,
            state: .active,
            tasks: [TaskDefinition(id: "work", title: "Work")]
        )
        let receipt = try #require(try await orchestrator.claimTasks(
            sessionID: "root",
            claims: [TaskClaim(taskID: "work", agentID: "worker")]
        ).first)
        try await orchestrator.registerExecutionScope(
            executionSessionID: "child",
            scope: TaskExecutionScope(
                rootSessionID: "root",
                graphID: receipt.graphID,
                taskID: receipt.taskID,
                attemptID: receipt.attemptID
            )
        )
        let executor = DirectToolExecutor(
            subAgentContextualBackendFactory:
                DirectSubAgentRuntime.unavailableContextualBackendFactory
        )
        await executor.installTaskOrchestrator(orchestrator)

        let forbidden = await executor.execute(
            sessionID: "child",
            toolCall: call(
                name: "tasks.update",
                arguments: ["id": "work", "status": "completed"]
            ),
            workingDirectory: URL(fileURLWithPath: "/tmp"),
            allowedToolNames: ["tasks.update"]
        )
        #expect(forbidden.status == .failed)
        #expect(
            forbidden.output.contains(
                "may only append progress output to its own attempt"
            )
        )
        #expect(
            try await orchestrator.task(sessionID: "root", taskID: "work").task.status
                == .inProgress
        )

        let progress = await executor.execute(
            sessionID: "child",
            toolCall: call(
                name: "tasks.update",
                arguments: ["id": "work", "output": "still working"]
            ),
            workingDirectory: URL(fileURLWithPath: "/tmp"),
            allowedToolNames: ["tasks.update"]
        )
        #expect(progress.status == .completed)
        #expect(
            try await orchestrator.task(sessionID: "root", taskID: "work")
                .task.activeAttempt?.output == "still working"
        )
    }

    @Test
    func executorRejectsTaskCancelWithoutExplicitSessionInsteadOfUsingDefault() async throws {
        let orchestrator = SessionTaskOrchestrator()
        _ = try await orchestrator.createGraph(
            sessionID: "default",
            id: "graph",
            source: .manual,
            state: .active,
            tasks: [TaskDefinition(id: "work", title: "Work")]
        )
        let executor = DirectToolExecutor(
            subAgentContextualBackendFactory:
                DirectSubAgentRuntime.unavailableContextualBackendFactory
        )
        await executor.installTaskOrchestrator(orchestrator)

        let result = await executor.execute(
            sessionID: nil,
            toolCall: call(name: "tasks.cancel", arguments: ["id": "work"]),
            workingDirectory: URL(fileURLWithPath: "/tmp"),
            allowedToolNames: ["tasks.cancel"]
        )

        #expect(result.status == .failed)
        #expect(result.output.contains("requires an explicit sessionID"))
        #expect(
            try await orchestrator.task(sessionID: "default", taskID: "work").task.status
                == .pending
        )
    }

    // MARK: - Legacy input forms
    //
    // The model-visible schemas expose only canonical properties. The tests below
    // pin the aliases and legacy shapes that stay invisible but accepted.

    @Test
    func tasksCreateAcceptsLegacyItemsAndSnakeCaseKeys() async throws {
        let orchestrator = SessionTaskOrchestrator()
        let adapter = DirectTaskToolAdapter(orchestrator: orchestrator)
        let sessionID = "legacy-create-\(UUID().uuidString)"

        _ = try await adapter.execute(
            sessionID: sessionID,
            toolCall: call(name: "tasks.create", arguments: [
                "graph_id": "legacy-graph",
                "items": [
                    [
                        "task_id": "base",
                        "name": "Base",
                        "details": "Foundation work",
                        "execution": ["executor": "coordinator"],
                    ],
                    [
                        "id": "feature",
                        "title": "Feature",
                        "depends_on": ["base"],
                        "acceptance_criteria": ["It compiles", "It is tested"],
                        "execution": ["executor": "sub_agent", "file_scopes": ["Sources/Feature"]],
                    ],
                ],
            ])
        )

        let graph = try #require(try await orchestrator.graphSnapshot(
            sessionID: sessionID, graphID: "legacy-graph"
        ))
        #expect(graph.id == "legacy-graph")
        #expect(graph.tasks.map(\.id) == ["base", "feature"])

        let base = try await orchestrator.task(
            sessionID: sessionID, taskID: "base", graphID: "legacy-graph"
        ).task
        #expect(base.title == "Base")
        #expect(base.details == "Foundation work")
        #expect(base.execution.executor == .coordinator)

        let feature = try await orchestrator.task(
            sessionID: sessionID, taskID: "feature", graphID: "legacy-graph"
        ).task
        #expect(feature.dependsOn == ["base"])
        #expect(feature.acceptanceCriteria == ["It compiles", "It is tested"])
        #expect(feature.execution.executor == .subAgent)
        #expect(feature.execution.fileScopes == ["Sources/Feature"])
    }

    @Test
    func tasksUpdateAcceptsLegacySnakeCaseKeys() async throws {
        let orchestrator = SessionTaskOrchestrator()
        let sessionID = "legacy-update-\(UUID().uuidString)"
        _ = try await orchestrator.createGraph(
            sessionID: sessionID,
            id: "legacy-graph",
            source: .manual,
            state: .active,
            tasks: [TaskDefinition(id: "work", title: "Work")]
        )
        let adapter = DirectTaskToolAdapter(orchestrator: orchestrator)

        _ = try await adapter.execute(
            sessionID: sessionID,
            toolCall: call(name: "tasks.update", arguments: [
                "task_id": "work",
                "graph_id": "legacy-graph",
                "status": "in_progress",
                "status_reason": "picked up",
                "progress": "step 1",
            ])
        )
        let started = try await orchestrator.task(
            sessionID: sessionID, taskID: "work", graphID: "legacy-graph"
        ).task
        #expect(started.status == .inProgress)
        #expect(started.statusReason == "picked up")
        #expect(started.activeAttempt?.output == "step 1")

        // A stale expected_revision must be read and enforced, leaving the task untouched.
        do {
            _ = try await adapter.execute(
                sessionID: sessionID,
                toolCall: call(name: "tasks.update", arguments: [
                    "task_id": "work",
                    "graph_id": "legacy-graph",
                    "expected_revision": started.revision + 100,
                    "progress": "step 2",
                ])
            )
            Issue.record("A stale expected_revision should have been rejected.")
        } catch SessionTaskOrchestratorError.staleRevision(let expected, let actual) {
            #expect(expected == started.revision + 100)
            #expect(actual == started.revision)
        }
        #expect(try await orchestrator.task(
            sessionID: sessionID, taskID: "work", graphID: "legacy-graph"
        ).task.activeAttempt?.output == "step 1")

        _ = try await adapter.execute(
            sessionID: sessionID,
            toolCall: call(name: "tasks.update", arguments: [
                "task_id": "work",
                "graph_id": "legacy-graph",
                "expected_revision": started.revision,
                "progress": "step 2",
            ])
        )
        #expect(try await orchestrator.task(
            sessionID: sessionID, taskID: "work", graphID: "legacy-graph"
        ).task.activeAttempt?.output == "step 2")
    }

    private func call(name: String, arguments: [String: Any]) -> DirectAgentToolCall {
        let data = try? JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys])
        return DirectAgentToolCall(
            id: UUID().uuidString,
            name: name,
            argumentsObject: arguments,
            argumentsJSON: data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        )
    }
}
