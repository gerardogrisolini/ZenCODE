//
//  SessionTaskOrchestratorTests+DelegatedPersistence.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

extension SessionTaskOrchestratorTests {
    // MARK: Restore and plan drafts

    @Test
    func restoreMayDisplaceTheCurrentGraphAndInterruptsAnActiveAttempt() async throws {
        let orchestrator = try await makeTwoTaskGraph(sessionID: "root")
        _ = try #require(try await orchestrator.claimTasks(
            sessionID: "root", claims: [TaskClaim(taskID: "a", agentID: "worker")]
        ).first)
        let claimed = try #require(try await orchestrator.graphSnapshot(sessionID: "root"))
        let planDraft = try await orchestrator.savePlanDraft(
            Self.savedPlan(id: "plan"), sessionID: "root",
            tasks: [TaskDefinition(id: "plan-1", title: "Do plan")]
        )
        #expect(try await orchestrator.graphSnapshot(sessionID: "root") == claimed)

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
    func savingAPlanDraftRewritesAndDetachesTheCurrentDraft() async throws {
        let orchestrator = SessionTaskOrchestrator()
        _ = try await orchestrator.createGraph(
            sessionID: "root", id: "plan", source: .plan(planID: "plan"), state: .draft,
            tasks: [TaskDefinition(id: "plan-1", title: "Do plan")]
        )
        let detached = try await orchestrator.savePlanDraft(
            Self.savedPlan(id: "plan"), sessionID: "root",
            tasks: [TaskDefinition(id: "plan-1", title: "Rewritten")]
        )
        #expect(detached.tasks.map(\.title) == ["Rewritten"])
        #expect(try await orchestrator.graphSnapshot(sessionID: "root") == nil)
        #expect(try await orchestrator.graphSnapshot(sessionID: "root", graphID: "plan") == detached)
    }

    // MARK: Resumable graphs

    @Test
    func onlyTheRootSessionResumesAndAdoptsItsGraphs() async throws {
        let orchestrator = try await makeTwoTaskGraph(sessionID: "root")
        let workingDirectory = Self.unusedWorkingDirectory()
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
        let before = try #require(try await orchestrator.graphSnapshot(sessionID: "root"))

        for delegated in ["worker_session", "child_session"] {
            let graph = Self.resumable(sessionID: delegated, graphID: "graph")
            await #expect(throws: Self.delegatedMutationDenied) {
                _ = try await orchestrator.resumeTaskGraph(graph, workingDirectory: workingDirectory)
            }
            // The source and the target of an adoption need root access too.
            await #expect(throws: Self.delegatedMutationDenied) {
                _ = try await orchestrator.adoptResumableTaskGraph(
                    graph, intoSessionID: "other_root", workingDirectory: workingDirectory
                )
            }
            await #expect(throws: Self.delegatedMutationDenied) {
                _ = try await orchestrator.adoptResumableTaskGraph(
                    Self.resumable(sessionID: "root", graphID: "graph"),
                    intoSessionID: delegated,
                    workingDirectory: workingDirectory
                )
            }
        }

        #expect(try await orchestrator.graphSnapshot(sessionID: "root") == before)
        #expect(await orchestrator.registeredSessionIDs() == ["root"])
    }

    @Test
    func adoptingAGraphOfTheSameSessionResumesItInPlace() async throws {
        let orchestrator = SessionTaskOrchestrator()
        let workingDirectory = Self.unusedWorkingDirectory()
        _ = try await orchestrator.createGraph(
            sessionID: "root", id: "first", source: .manual, state: .draft,
            tasks: [TaskDefinition(id: "a", title: "A")]
        )
        _ = try await orchestrator.createGraph(
            sessionID: "root", id: "second", source: .manual, state: .draft,
            tasks: [TaskDefinition(id: "b", title: "B")],
            makeCurrent: false
        )

        let resumed = try await orchestrator.resumeTaskGraph(
            Self.resumable(sessionID: "root", graphID: "first"),
            workingDirectory: workingDirectory
        )
        #expect(resumed.state == .active)
        #expect(try await orchestrator.graphSnapshot(sessionID: "root")?.id == "first")

        let adopted = try await orchestrator.adoptResumableTaskGraph(
            Self.resumable(sessionID: "root", graphID: "second"),
            intoSessionID: "root",
            workingDirectory: workingDirectory
        )
        #expect(adopted.id == "second")
        #expect(adopted.state == .active)
        #expect(try await orchestrator.graphSnapshot(sessionID: "root")?.id == "second")
        #expect(try await orchestrator.graphSnapshot(sessionID: "root", graphID: "first")?.state == .archived)
    }

    // MARK: Support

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
}
