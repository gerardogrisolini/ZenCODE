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
}
