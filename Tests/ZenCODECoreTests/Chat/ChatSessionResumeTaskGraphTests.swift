//
//  ChatSessionResumeTaskGraphTests.swift
//  ZenCODE
//
//  The startup offer of the task graphs earlier sessions left incomplete,
//  shared by every channel (`ChatSessionController.offerResumableTaskGraphs`),
//  against a scripted runtime over a real task orchestrator and a scripted
//  interaction host. The checkpoints live in a support directory and a working
//  directory named by UUIDs, never in the real application state.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite("Chat session task-graph resumption")
struct ChatSessionResumeTaskGraphTests {
    // MARK: - Helpers

    private static let mainMenuTitle = "Open tasks from previous sessions"

    /// A graph with `pending` open tasks out of `total`.
    private static func graph(
        _ id: String,
        source: TaskGraphSource = .manual,
        total: Int = 1,
        pending: Int = 1,
        updatedAt: Date = Date(timeIntervalSince1970: 1_000)
    ) -> TaskGraphSnapshot {
        let tasks = (0 ..< total).map { index in
            TaskRecord(
                id: "\(id)-task-\(index)",
                title: "Task \(index)",
                order: index + 1,
                status: index < total - pending ? .completed : .pending,
                execution: TaskExecutionSpec(executor: source.isWorkflow ? .subAgent : .coordinator)
            )
        }
        return TaskGraphSnapshot(
            id: id,
            source: source,
            state: .active,
            tasks: tasks,
            createdAt: updatedAt,
            updatedAt: updatedAt
        )
    }

    /// Writes the checkpoint an earlier session `sessionID` left, as that
    /// process would have persisted it.
    @ChatSessionActor
    private static func seedCheckpoint(
        _ graphs: [TaskGraphSnapshot],
        sessionID: String,
        in harness: ChatManagementHarness
    ) throws {
        try SessionTaskGraphStore(supportDirectoryURL: harness.support).compareAndSwap(
            SessionTaskGraphCheckpoint(
                sessionID: sessionID,
                currentGraphID: graphs.first?.id,
                graphs: graphs
            ),
            replacing: nil,
            workingDirectory: harness.workspace
        )
    }

    @ChatSessionActor
    private static func checkpoint(
        _ sessionID: String,
        in harness: ChatManagementHarness
    ) throws -> SessionTaskGraphCheckpoint? {
        try SessionTaskGraphStore(supportDirectoryURL: harness.support).load(
            sessionID: sessionID,
            workingDirectory: harness.workspace
        )
    }

    /// The items of every main menu the host presented, in order.
    private static func mainMenus(
        _ interactions: [ScriptedChatInteractionHost.Interaction]
    ) -> [[ChatChoiceItem]] {
        interactions.compactMap { interaction in
            if case let .chooseOne(title, items, _) = interaction, title == mainMenuTitle {
                return items
            }
            return nil
        }
    }

    private static func resumeID(_ sessionID: String, _ graphID: String) -> String {
        "resume:\(sessionID)/\(graphID)"
    }

    @Test
    func resumingAWorkflowArmsItsContinuationOnTheSameGraph() async throws {
        try await withChatHarness(
            hostCapabilities: [.singleChoice, .multipleChoice],
            persistsTaskGraphs: true
        ) { harness in
            let controller = harness.controller
            try Self.seedCheckpoint(
                [Self.graph("workflow_old", source: .workflow)],
                sessionID: "old-session",
                in: harness
            )
            await harness.host.answerChooseOne(Self.resumeID("old-session", "workflow_old"))

            let outcome = await controller.offerResumableTaskGraphs()

            #expect(outcome.notices == [
                .taskGraphResumed(graphID: "workflow_old", pendingTaskCount: 1, isWorkflow: true),
            ])
            #expect(outcome.notices.map(ChatSessionNoticeText.text(for:)) == [
                "Resumed workflow \"workflow_old\" from a previous session (1 task pending). "
                    + "Your next message continues it on the same task graph; "
                    + "use /tasks to review or /tasks clear to stop it.\n",
            ])
            #expect(controller.activeWorkflow?.graphID == "workflow_old")
            #expect(controller.activeWorkflow?.isAwaitingReply == true)
            #expect(controller.activeWorkflow?.pendingSignal == .resumedGraph)
        }
    }

    @Test
    func theSessionsOfTheHostsOtherSlotsAreNeverOffered() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-chat-resume-\(UUID().uuidString)", isDirectory: true)
        let support = root.appendingPathComponent("support", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try await AppStorageDirectory.withSupportDirectoryURL(support) { @Sendable @ChatSessionActor in
            let store = SessionTaskGraphStore(supportDirectoryURL: support)
            let configuration = try AgentConfiguration(
                hostedModelID: "test-model",
                availableAgents: [ChatTestFixtures.developer],
                availableModels: [
                    AgentSettingsModelManifest(id: "test-model", kind: .remoteAPI, modelID: "local/test-model"),
                ],
                workingDirectory: workspace
            )
            // No session is ever created, so the runner needs no backend.
            let host = ChatSessionHost(
                runner: AgentCoreSessionRunner(backendFactory: nil, taskGraphStore: store),
                environment: ChatSessionEnvironment(configuration: configuration, featureRuntime: nil),
                sleepAssertionReason: "ZenCODE resume test"
            )
            func descriptor(_ name: String, host interactionHost: ScriptedChatInteractionHost) -> ChatSlotDescriptor {
                ChatSlotDescriptor(
                    identity: .window(name),
                    workingDirectory: configuration.workingDirectory,
                    presenter: RecordingChatPresenter(),
                    interaction: .host(interactionHost),
                    authorizer: ChatToolConsentAuthorizer(host: interactionHost),
                    publishesState: false
                )
            }
            let firstHost = ScriptedChatInteractionHost(capabilities: [.singleChoice])
            let secondHost = ScriptedChatInteractionHost(capabilities: [.singleChoice])
            _ = try host.openSlot(descriptor("first", host: firstHost), sessionID: "first-window")
            let second = try host.openSlot(descriptor("second", host: secondHost), sessionID: "second-window")
            #expect(host.liveSessionIDs() == ["first-window", "second-window"])

            for (sessionID, graphID) in [("first-window", "running-elsewhere"), ("old-session", "old-work")] {
                try store.compareAndSwap(
                    SessionTaskGraphCheckpoint(
                        sessionID: sessionID,
                        currentGraphID: graphID,
                        graphs: [Self.graph(graphID)]
                    ),
                    replacing: nil,
                    workingDirectory: configuration.workingDirectory
                )
            }

            let outcome = await second.controller.offerResumableTaskGraphs()

            #expect(outcome == .none)
            #expect(await firstHost.interactions.isEmpty)
            #expect(Self.mainMenus(await secondHost.interactions).map { $0.map(\.id) } == [
                [Self.resumeID("old-session", "old-work"), "delete", "fresh"],
            ])
            await host.shutdown()
        }
    }

    // MARK: - Failures and hosts that cannot ask

    @Test
    func aFailedResumptionIsReportedAndTheMenuOfferedAgain() async throws {
        try await withChatHarness(
            hostCapabilities: [.singleChoice, .multipleChoice],
            persistsTaskGraphs: true
        ) { harness in
            try Self.seedCheckpoint([Self.graph("old-work")], sessionID: "old-session", in: harness)
            await harness.runtime.failNextAdoptResumableTaskGraph(
                ScriptedChatRuntime.ScriptedFailure(message: "disk full")
            )
            await harness.host.answerChooseOne(Self.resumeID("old-session", "old-work"))
            await harness.host.answerChooseOne(ChatSessionController.resumableTaskGraphStartFreshChoiceID)

            let outcome = await harness.controller.offerResumableTaskGraphs()

            #expect(outcome.resumedGraph == nil)
            #expect(outcome.notices == [.taskGraphResumeFailed(graphID: "old-work", description: "disk full")])
            #expect(outcome.notices.map(ChatSessionNoticeText.text(for:)) == ["Could not resume old-work: disk full\n"])
            #expect(Self.mainMenus(await harness.host.interactions).count == 2)
            #expect(try Self.checkpoint("old-session", in: harness)?.graphs.map(\.id) == ["old-work"])
            #expect(try await harness.runtime.taskOrchestrator.graphSnapshot(
                sessionID: harness.controller.sessionID
            ) == nil)
        }
    }
}
