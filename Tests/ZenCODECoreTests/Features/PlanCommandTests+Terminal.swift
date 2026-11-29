//
//  PlanCommandTests+Terminal.swift
//  ZenCODE
//
//  Plan command tests driven through the terminal chat: saving and loading
//  plans, replacing and clearing discussions, todo synchronization, approval,
//  and the helpers they share.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

extension PlanCommandTests {
    @Test
    func planSavePersistsTodoDerivedDraftAndLoadRehydratesANewSession() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlanSaveTests-\(UUID().uuidString)", isDirectory: true)
        let support = root.appendingPathComponent("support", isDirectory: true)
        let workingDirectory = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workingDirectory,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let store = SessionTaskGraphStore(supportDirectoryURL: support)
        let configuration = try AgentConfiguration(
            hostedModelID: "remote-community/test",
            availableAgents: AgentProfileStore.defaultProfiles(),
            workingDirectory: workingDirectory
        )
        let source = TerminalChat(
            configuration: configuration,
            stdinIsTerminal: false,
            sessionRunner: AgentCoreSessionRunner(taskGraphStore: store),
            telegramTransportFactory: nil
        )
        try await source.sessionRunner.taskOrchestrator.registerSession(
            id: source.sessionID,
            workingDirectory: workingDirectory
        )
        let createdAt = Date(timeIntervalSince1970: 100)
        source.chatSession.activePlan = TerminalSessionPlan(
            id: "plan-handoff",
            originalGoal: "Carry the plan into another session",
            consolidatedText: "1. Inspect\n2. Implement",
            createdAt: createdAt,
            isApproved: true,
            points: [
                TerminalSessionPlanPoint(
                    id: "plan-handoff-1",
                    text: "Inspect",
                    status: .completed,
                    hasExplicitDependencies: true
                ),
                TerminalSessionPlanPoint(
                    id: "plan-handoff-2",
                    text: "Implement",
                    status: .inProgress,
                    dependsOn: ["plan-handoff-1"],
                    hasExplicitDependencies: true
                ),
            ]
        )

        #expect(isContinueChat(await source.terminalAction(presenting: source.chatSession.runPlanCommand(line: "/plan save"))))

        let storedPlans = await source.sessionRunner.savedTaskPlans(
            workingDirectory: workingDirectory
        )
        let stored = try #require(storedPlans.first)
        #expect(stored.librarySessionID == SessionTaskOrchestrator.savedPlanLibrarySessionID(
            for: workingDirectory
        ))
        #expect(stored.graph.state == .draft)
        #expect(stored.graph.tasks.map(\.title) == ["Inspect", "Implement"])
        #expect(stored.graph.tasks[1].dependsOn == ["plan-handoff-1"])
        #expect(stored.snapshot.plan.id == source.chatSession.activePlan?.id)
        #expect(stored.snapshot.plan.consolidatedText == source.chatSession.activePlan?.consolidatedText)
        #expect(stored.snapshot.plan.isApproved == false)
        #expect(stored.snapshot.plan.points.map(\.status) == [.pending, .pending])
        #expect(await source.sessionRunner.resumableTaskGraphCheckpoints(
            workingDirectory: workingDirectory
        ).isEmpty)

        let sourceSessionID = source.sessionID
        await source.writeSessionNotices(source.chatSession.newSessionCommand().notices)
        #expect(source.sessionID != sourceSessionID)
        #expect(source.chatSession.activePlan == nil)
        #expect(isContinueChat(await source.terminalAction(presenting: source.chatSession.runPlanCommand(line: "/plan load"))))

        let loaded = try #require(source.chatSession.activePlan)
        #expect(loaded.id == "plan-handoff")
        #expect(loaded.originalGoal == "Carry the plan into another session")
        #expect(loaded.consolidatedText == "1. Inspect\n2. Implement")
        #expect(loaded.createdAt == createdAt)
        #expect(loaded.isApproved == false)
        #expect(loaded.points.map(\.status) == [.pending, .pending])
        #expect(loaded.points[1].dependsOn == ["plan-handoff-1"])
        #expect(source.chatSession.history.last?.role == .user)
        #expect(source.chatSession.history.last?.content.contains("[Saved plan handoff]") == true)
        #expect(source.chatSession.history.last?.content.contains("1. Inspect") == true)
    }

    @Test
    func validPlanIsRecordedWithoutGraphAndApprovalCreatesActiveGraph() async throws {
        let terminal = try makeTerminal()
        let points = [
            TerminalSessionPlanPoint(
                id: "plan-graph-1",
                text: "Implement model",
                dependsOn: [],
                hasExplicitDependencies: true
            ),
            TerminalSessionPlanPoint(
                id: "plan-graph-2",
                text: "Run validation",
                dependsOn: ["plan-graph-1"],
                hasExplicitDependencies: true
            ),
        ]

        let plan = try #require(try ChatSessionController.structuredPlan(
            responseText: "1. Implement model\n2. Run validation",
            originalGoal: "Ship graph",
            points: points
        ))
        terminal.chatSession.stateStore.withLock { $0.commandState.activePlan = plan }
        // The task graph is NOT created during plan definition, only at approval.
        #expect(try await terminal.sessionRunner.taskGraphSnapshot(
            sessionID: terminal.sessionID,
            graphID: "plan-graph"
        ) == nil)
        #expect(terminal.chatSession.activePlan?.id == "plan-graph")

        #expect(isContinueChat(await terminal.terminalAction(presenting: terminal.chatSession.runPlanCommand(line: "/plan approve"))))
        let approval = await terminal.submittedLineAction("Ship graph execution")
        guard case .runHiddenPrompt = approval else {
            Issue.record("Approval should create and activate the task graph")
            return
        }
        let active = try #require(try await terminal.sessionRunner.taskGraphSnapshot(
            sessionID: terminal.sessionID,
            graphID: "plan-graph"
        ))
        #expect(active.state == .active)
        #expect(active.source == .plan(planID: "plan-graph"))
        #expect(active.tasks.map(\.dependsOn) == [[], ["plan-graph-1"]])

        let receipt = try #require(try await terminal.sessionRunner.taskOrchestrator.claimTasks(
            sessionID: terminal.sessionID,
            claims: [TaskClaim(taskID: "plan-graph-1", agentID: "worker")]
        ).first)
        _ = try await terminal.sessionRunner.taskOrchestrator.completeAttempt(
            sessionID: terminal.sessionID,
            taskID: "plan-graph-1",
            attemptID: receipt.attemptID,
            output: "done",
            requiresValidation: false
        )
        _ = await terminal.terminalAction(presenting: terminal.chatSession.runPlanCommand(line: "/plan status"))
        #expect(terminal.chatSession.activePlan?.points.map(\.status) == [.completed, .pending])
        #expect(try await terminal.sessionRunner.taskOrchestrator.task(
            sessionID: terminal.sessionID,
            taskID: "plan-graph-2"
        ).isRunnable)
    }

    private func makeTerminal() throws -> TerminalChat {
        let configuration = try AgentConfiguration(
            hostedModelID: "remote-community/test",
            availableAgents: AgentProfileStore.defaultProfiles(),
            workingDirectory: URL(
                fileURLWithPath: "/tmp/ZenCODE-plan-command",
                isDirectory: true
            )
        )
        let terminal = TerminalChat(configuration: configuration, stdinIsTerminal: false, telegramTransportFactory: nil)
        terminal.selectedToolKeys.insert("sub-agents")
        return terminal
    }

    private func isContinueChat(_ action: TerminalSubmittedLineAction) -> Bool {
        if case .continueChat = action {
            return true
        }
        return false
    }
}
