//
//  ChatPlanProgressTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Testing
@testable import ZenCODERuntime

@Suite
struct ChatPlanProgressTests {
    private static let openPlan = plan(.pending, .inProgress)

    @Test("The dynamic context carries no progress, and a status change keeps the session identity")
    func theProgressStaysOutOfTheConfiguration() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            controller.setActivePlan(Self.plan(.pending, .pending))
            let before = await controller.turnSessionConfiguration(for: .normal, responseLanguageSection: nil)
            controller.setActivePlan(Self.plan(.inProgress, .pending))
            let after = await controller.turnSessionConfiguration(for: .normal, responseLanguageSection: nil)

            #expect(before.dynamicContext?.contains("Active approved plan progress:") != true)
            #expect(after.dynamicContext?.contains("Active approved plan progress:") != true)
            #expect(before.matchesSessionIdentity(after))
        }
    }

    @Test("The section lists the goal, one line per point, and the task graph paragraph")
    func theSectionHasTheExactText() {
        #expect(ChatSessionController.activePlanProgressSection(for: Self.plan(.pending, .inProgress, .completed)) == """
            Active approved plan progress:
            Goal: Ship it
            - p1 [pending]: Step 1
            - p2 [in_progress]: Step 2
            - p3 [completed]: Step 3

            The task graph is the authoritative control plane for this approved plan. Use this
            progress snapshot to choose and report the current plan work; the common task workflow
            policy in the session context governs graph operations and delegation.
            """)
    }

    @Test(
        "Normal and /goal turns send the progress; /plan, /review, and channels that do not ask do not",
        arguments: [
            (ChatTurnPurpose.normal, true, true),
            (ChatTurnPurpose.workflow(originalGoal: "Ship it", graphID: "graph-1"), true, true),
            (ChatTurnPurpose.plan(originalGoal: "Ship it"), true, false),
            (ChatTurnPurpose.review, true, false),
            (ChatTurnPurpose.normal, false, false),
        ]
    )
    func theProgressIsSentOnlyWhereItBelongs(purpose: ChatTurnPurpose, asks: Bool, sends: Bool) async throws {
        try await ChatFixture.run { fixture in
            let backend = RecordingBackend()
            let controller = try fixture.makeController(backendFactory: { _, _ in backend })
            controller.setActivePlan(Self.openPlan)

            // A /plan turn without a Planner ends in an error: the request it sent is what counts.
            _ = try? await Self.runTurn(controller, purpose: purpose, asks: asks)

            let section = ChatSessionController.activePlanProgressSection(for: Self.openPlan)
            #expect(await backend.instructions(in: controller.sessionID).first == .some(sends ? section : nil))
        }
    }

    @Test("The progress is sent again only when it changed or left the history, never marked by a failure")
    func theProgressIsSentOnlyWhenNeeded() async throws {
        try await ChatFixture.run { fixture in
            let backend = RecordingBackend()
            let controller = try fixture.makeController(backendFactory: { _, _ in backend })
            let pending = Self.plan(.pending), started = Self.plan(.inProgress)
            controller.setActivePlan(pending)

            await backend.failNextPrompt()
            await #expect(throws: ChatTurnFailure.self) { try await Self.runTurn(controller) }
            #expect(await controller.sentActivePlanProgress == nil)
            try await Self.runTurn(controller)
            try await Self.runTurn(controller)
            controller.setActivePlan(started)
            try await Self.runTurn(controller)
            // A compaction leaves a history without the prompt that carried it.
            await controller.replaceHistory([AgentRuntimeMessage(role: .user, content: "Summary.")])
            try await Self.runTurn(controller)

            let first = ChatSessionController.activePlanProgressSection(for: pending)
            let second = ChatSessionController.activePlanProgressSection(for: started)
            #expect(await backend.instructions(in: controller.sessionID) == [first, first, nil, second, second])
        }
    }

    @Test("Loading a saved session forgets the progress sent")
    func loadingASessionForgetsTheProgress() async throws {
        try await ChatFixture.run { fixture in
            let backend = RecordingBackend()
            let controller = try fixture.makeController(backendFactory: { _, _ in backend })
            controller.setActivePlan(Self.openPlan)
            try await Self.runTurn(controller)

            // Same plan, and a history whose last prompt carries the same progress.
            let section = ChatSessionController.activePlanProgressSection(for: Self.openPlan)
            let history = [
                AgentRuntimeMessage(role: .user, content: "Go", turnAddition: section),
                AgentRuntimeMessage(role: .assistant, content: "Done."),
            ]
            let sessionID = "saved-\(UUID().uuidString.lowercased())"
            _ = try await controller.loadSavedSession(TerminalSavedSession(
                name: "saved", sessionID: sessionID, cacheKey: nil, workingDirectoryPath: fixture.workspace.path,
                createdAt: Date(), savedAt: Date(), modelID: nil, agentID: nil, agentName: nil,
                selectedTools: [], selectedSkillNames: [], thinkingSelection: nil, systemPrompt: nil,
                history: history, activePlan: Self.openPlan,
                checkpointTree: SessionCheckpointTree.fromLinearHistory(history, sessionID: sessionID)
            ))
            try await Self.runTurn(controller)

            #expect(await backend.instructions(in: sessionID) == [section])
        }
    }

    /// An approved plan with one point per status.
    private static func plan(_ statuses: TerminalSessionPlanPointStatus...) -> TerminalSessionPlan {
        let points = statuses.enumerated().map { index, status in
            TerminalSessionPlanPoint(id: "p\(index + 1)", text: "Step \(index + 1)", status: status)
        }
        return TerminalSessionPlan(id: "plan-progress", originalGoal: "Ship it", consolidatedText: "Ship it in steps.", isApproved: true, points: points)
    }

    @discardableResult
    private static func runTurn(
        _ controller: ChatSessionController,
        purpose: ChatTurnPurpose = .normal,
        asks: Bool = true
    ) async throws -> ChatTurnResult {
        let configuration = await controller.turnSessionConfiguration(for: purpose, responseLanguageSection: nil)
        return try await controller.runTurn(ChatTurnRequest(
            prompt: "Go",
            purpose: purpose,
            sessionConfiguration: configuration,
            includesActivePlanProgress: asks
        ))
    }
}

private let memoryBlock = "<project-memory>\nnote\n</project-memory>"

@Suite
struct ChatTurnAdditionTests {
    @Test(
        "The addition is the memory block, a blank line, and the instruction; empty values are dropped",
        arguments: [
            (memoryBlock, "Follow the plan.", memoryBlock + "\n\nFollow the plan."),
            (nil, "Follow the plan.", "Follow the plan."),
            (memoryBlock, "  \n", memoryBlock),
            ("", " ", nil),
        ] as [(String?, String?, String?)]
    )
    func theAdditionJoinsBlockAndInstruction(block: String?, instruction: String?, expected: String?) {
        #expect(AgentRuntimeMessage.turnAddition(memoryBlock: block, instruction: instruction) == expected)
    }

    @Test("The outgoing copy carries the addition after the prompt and leaves the session as it is")
    func theOutgoingCopyPutsTheAdditionAfterThePrompt() {
        let message = RemoteGenerationClient.remoteMessage(role: "user", content: "Go", attachments: [])
        let prompt = RemoteGenerationClient.recordingTurnAddition(on: message, block: memoryBlock, instruction: "Follow the plan.")

        let outgoing = RemoteGenerationClient.applyingCurrentTurnMemory(to: [prompt], block: memoryBlock, instruction: "Follow the plan.")

        #expect(outgoing[0]["content"] as? String == "Go\n\n" + memoryBlock + "\n\nFollow the plan.")
        #expect(prompt["content"] as? String == "Go")
    }
}

extension ChatSessionController {
    fileprivate nonisolated func setActivePlan(_ plan: TerminalSessionPlan?) {
        stateStore.withLock { $0.commandState.activePlan = plan }
    }

    /// Replaces the history as a compaction does.
    fileprivate func replaceHistory(_ messages: [AgentRuntimeMessage]) {
        history = messages
    }
}

/// Answers every prompt, records the turn instruction it was bound with, and fails when told to.
private actor RecordingBackend: AgentRuntimeBackend {
    struct Failure: Error {}

    private var requests: [(session: String, instruction: String?)] = []
    private var failuresLeft = 0

    func instructions(in sessionID: String) -> [String?] { requests.filter { $0.session == sessionID }.map(\.instruction) }
    func failNextPrompt() { failuresLeft += 1 }

    func createSession(
        id _: String, cwd _: String, systemPrompt _: String?, history _: [AgentRuntimeMessage],
        cacheKey _: String?, allowedToolNames _: Set<String>?,
        thinkingSelection _: AgentThinkingSelection?, preserveThinking _: Bool
    ) {}
    func createSessionIfNeeded(
        id _: String, cwd _: String, systemPrompt _: String?, history _: [AgentRuntimeMessage],
        cacheKey _: String?, allowedToolNames _: Set<String>?,
        thinkingSelection _: AgentThinkingSelection?, preserveThinking _: Bool
    ) {}
    func updateSessionOptions(
        id _: String, systemPrompt _: String?, allowedToolNames _: Set<String>?,
        thinkingSelection _: AgentThinkingSelection?, preserveThinking _: Bool
    ) {}
    func closeSession(id _: String) {}
    func shutdown() async {}
    func preloadModel(onEvent _: @escaping @Sendable (DirectAgentEvent) async -> Void) async throws -> String { "test-model" }
    func activeToolDescriptors() async -> [DirectToolDescriptor] { [] }

    func sendPrompt(
        sessionID: String,
        prompt _: String,
        attachments _: [AgentRuntimeAttachment],
        onEvent _: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> DirectAgentResponse {
        requests.append((sessionID, AgentTurnInstructionContext.currentTurnInstruction))
        if failuresLeft > 0 {
            failuresLeft -= 1
            throw Failure()
        }
        return DirectAgentResponse(text: "Done.", stopReason: "end_turn", modelID: "test-model")
    }
}
