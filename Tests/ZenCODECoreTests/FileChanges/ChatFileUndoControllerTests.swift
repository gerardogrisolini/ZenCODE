//
//  ChatFileUndoControllerTests.swift
//  ZenCODECoreTests
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODERuntime

// MARK: - Controller

/// Selective undo through the chat controller: the recording of a real turn
/// with a delegated task, the bare `/undo`, and the selective forms.
@Suite
struct ChatFileUndoControllerTests {
    @Test("A delegated task's real write is attributed to its task and undone alone, and /changes keeps the rest")
    func aDelegatedTaskWriteIsUndoneThroughTheRecordedTurn() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            let workspace = fixture.workspace
            try "one\n".write(to: workspace.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
            try "base\n".write(to: workspace.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)

            let summary = try await Self.recordTurn(on: controller, in: workspace) { turn in
                // The delegated agent of task-1 writes a.txt with the real tool.
                try await turn.delegatedWrite("a.txt", "two\n", agentID: "agent-1", taskID: "task-1", graphID: "graph-1")
                // The session's own agent writes b.txt.
                try await turn.ownWrite("b.txt", "mine\n")
            }
            #expect(summary?.entries.map(\.path) == ["a.txt", "b.txt"])

            #expect(try String(contentsOf: workspace.appendingPathComponent("a.txt"), encoding: .utf8) == "two\n")

            #expect(await controller.runUndoCommand(line: "/undo task task-1").notices == [.fileChangesReverted])
            #expect(try String(contentsOf: workspace.appendingPathComponent("a.txt"), encoding: .utf8) == "one\n")
            #expect(try String(contentsOf: workspace.appendingPathComponent("b.txt"), encoding: .utf8) == "mine\n")
            #expect(await controller.lastFileChangeSummary?.entries.map(\.path) == ["b.txt"])
            let changes = await controller.runChangesCommand(line: "/changes")
            guard case let .fileChangeSummary(remaining, _)? = changes.notices.first else {
                Issue.record("Expected the remaining summary, got \(changes.notices)")
                return
            }
            #expect(remaining.entries.map(\.path) == ["b.txt"])
            #expect(await controller.undoFileChanges(.task("task-1")).refusal?.reason == .noTaskChanges("task-1"))
            // The coordinator's own change is no task's, and the turn still holds it.
            #expect(await controller.runUndoCommand(line: "/undo turn 1").notices == [.fileChangesReverted])
            #expect(try String(contentsOf: workspace.appendingPathComponent("b.txt"), encoding: .utf8) == "base\n")
            #expect(await controller.lastFileChangeSummary == nil)
        }
    }

    @Test("A file the delegated task shares with the session's agent refuses the task undo")
    func aSharedFileRefusesTheTaskUndo() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            let workspace = fixture.workspace
            try "one\n".write(to: workspace.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)

            _ = try await Self.recordTurn(on: controller, in: workspace) { turn in
                try await turn.delegatedWrite("a.txt", "two\n", agentID: "agent-1", taskID: "task-1", graphID: "graph-1")
                try await turn.ownWrite("a.txt", "three\n")
            }

            let refusal = try #require(await controller.undoFileChanges(.task("task-1")).refusal)
            #expect(refusal.reason == .uncertainTaskAttribution("task-1"))
            #expect(try String(contentsOf: workspace.appendingPathComponent("a.txt"), encoding: .utf8) == "three\n")
        }
    }

    @Test("A bare /undo checks every file before writing and keeps the summary until it applies")
    func theBareUndoChecksEveryFileFirst() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            let workspace = fixture.workspace
            let a = workspace.appendingPathComponent("a.txt")
            let b = workspace.appendingPathComponent("b.txt")
            try "a0".write(to: a, atomically: true, encoding: .utf8)

            _ = try await Self.recordTurn(on: controller, in: workspace) { turn in
                try await turn.ownWrite("a.txt", "a1")
                try await turn.ownWrite("b.txt", "b1")
            }
            try "b1 edited".write(to: b, atomically: true, encoding: .utf8)

            let refused = await controller.runUndoCommand(line: "/undo")
            guard case let .fileChangesNotUndone(description)? = refused.notices.first else {
                Issue.record("Expected a refusal, got \(refused.notices)")
                return
            }
            #expect(description.contains("b.txt: its content changed after the tracked change"))
            #expect(try String(contentsOf: a, encoding: .utf8) == "a1")
            #expect(await controller.lastFileChangeSummary?.fileCount == 2)

            try "b1".write(to: b, atomically: true, encoding: .utf8)
            #expect(await controller.runUndoCommand(line: "/undo").notices == [.fileChangesReverted])
            #expect(try String(contentsOf: a, encoding: .utf8) == "a0")
            #expect(!FileManager.default.fileExists(atPath: b.path))
            #expect(await controller.lastFileChangeSummary == nil)
            #expect(await controller.runUndoCommand(line: "/undo").notices == [
                .fileChangesNotUndone(description: "No tracked file changes to undo."),
            ])
        }
    }

    @Test("A session change drops the tracked changes undo can revert")
    func aSessionChangeDropsTheUndoHistory() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            let workspace = fixture.workspace
            let a = workspace.appendingPathComponent("a.txt")
            try "a0".write(to: a, atomically: true, encoding: .utf8)
            _ = try await Self.recordTurn(on: controller, in: workspace) { turn in
                try await turn.ownWrite("a.txt", "a1")
            }

            await controller.resetFileArtifactState()

            #expect(await controller.undoFileChanges(.turn(1)).refusal?.reason == .unknownTurn(1))
            #expect(await controller.runUndoCommand(line: "/undo").notices == [
                .fileChangesNotUndone(description: "No tracked file changes to undo."),
            ])
            #expect(try String(contentsOf: a, encoding: .utf8) == "a1")
        }
    }

    @Test("Undo neither plans nor writes while a turn records file changes")
    func undoWaitsForTheRunningTurn() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            let workspace = fixture.workspace
            try "a0".write(to: workspace.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
            _ = try await Self.recordTurn(on: controller, in: workspace) { turn in
                try await turn.ownWrite("a.txt", "a1")
            }
            let coordinator = TurnFileChangeCoordinator(baseDirectoryURL: workspace)
            let running = await controller.beginFileArtifactTurn(coordinator: coordinator)
            #expect(await controller.undoFileChanges(.turn(1)).refusal?.reason == .turnInProgress)
            #expect(await controller.runUndoCommand(line: "/undo").notices == [
                .fileChangesNotUndone(description: "A turn is running: undo once it ends."),
            ])
            #expect(try String(contentsOf: workspace.appendingPathComponent("a.txt"), encoding: .utf8) == "a1")
            _ = await controller.collectFileChangeSummaryIfNeeded(from: coordinator, turnID: running?.id)
            #expect(await controller.undoFileChanges(.turn(1)).isReverted)
            #expect(try String(contentsOf: workspace.appendingPathComponent("a.txt"), encoding: .utf8) == "a0")
        }
    }

    // MARK: - Recording

    /// One recording turn of `controller`, as `runTurn` records it: the
    /// worktree baseline, the artifact turn, the calls of `body`, then the
    /// sealed summary.
    static func recordTurn(
        on controller: ChatSessionController,
        in workspace: URL,
        _ body: (RecordingTurn) async throws -> Void
    ) async throws -> TurnFileChangeSummary? {
        let coordinator = TurnFileChangeCoordinator(baseDirectoryURL: workspace)
        await coordinator.prepareForTurn()
        let artifactTurn = await controller.beginFileArtifactTurn(coordinator: coordinator)
        try await body(RecordingTurn(
            controller: controller, coordinator: coordinator, artifactTurn: artifactTurn, workspace: workspace
        ))
        return await controller.collectFileChangeSummaryIfNeeded(from: coordinator, turnID: artifactTurn?.id)
    }

    /// The calls of a recording turn, executed by the real tool executor.
    struct RecordingTurn {
        let controller: ChatSessionController
        let coordinator: TurnFileChangeCoordinator
        let artifactTurn: ChatFileArtifactTurn?
        let workspace: URL
        let executor = DirectToolExecutor(
            subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
        )

        private func writeCall(_ path: String, _ content: String) -> DirectAgentToolCall {
            DirectAgentToolCall(
                id: "call-\(UUID().uuidString)", name: "local.write",
                argumentsObject: ["path": path, "content": content], argumentsJSON: ""
            )
        }

        /// A call of a delegated agent bound to `taskID`, as its tool events reach the controller.
        func delegatedWrite(_ path: String, _ content: String, agentID: String, taskID: String, graphID: String) async throws {
            let call = writeCall(path, content)
            await controller.presentSubAgentToolEvent(DirectSubAgentToolEvent(
                agentID: agentID, agentName: agentID, toolCall: call, lifecycle: .started,
                taskID: taskID, taskGraphID: graphID
            ))
            let result = await executor.execute(sessionID: nil, toolCall: call, workingDirectory: workspace)
            try #require(result.status == .completed && !result.fileChanges.isEmpty)
            await controller.presentSubAgentToolEvent(DirectSubAgentToolEvent(
                agentID: agentID, agentName: agentID, toolCall: call, lifecycle: .completed(result),
                taskID: taskID, taskGraphID: graphID
            ))
        }

        /// A call of the session's own agent, as `runTurn` handles it.
        func ownWrite(_ path: String, _ content: String) async throws {
            let call = writeCall(path, content)
            await coordinator.captureBaselineIfNeeded(forAgentToolCall: call)
            let result = await executor.execute(sessionID: nil, toolCall: call, workingDirectory: workspace)
            try #require(result.status == .completed && !result.fileChanges.isEmpty)
            await controller.publishLiveFileArtifacts(
                result, callID: call.id, toolName: call.name, context: artifactTurn
            )
        }
    }
}
