//
//  ACPV1InterruptedToolCallTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/12/26.
//
//  How the history replay of an ACP v1 session/load tells a tool call that has
//  no result: `failed` when it was interrupted, as announced while it may still
//  end.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct ACPV1InterruptedToolCallTests {
    /// The messages a round that called a tool leaves in the conversation.
    private static func round(_ id: String, result: String? = nil) -> [AgentRuntimeMessage] {
        let call = AgentRuntimeToolCall(id: id, name: "local.read", argumentsJSON: #"{"path":"App.swift"}"#)
        return [AgentRuntimeMessage(role: .assistant, content: "", toolCalls: [call])] + (result.map { output in
            [AgentRuntimeMessage(role: .tool, content: output, toolCallID: id, toolName: "local.read")]
        } ?? [])
    }

    /// The statuses of the calls the client reads from the message at `index`
    /// on, in the order of the wire.
    private static func statuses(_ client: ACPV2SetupConnection, from index: Int) -> [String] {
        client.transport.sessionUpdates(from: index).compactMap { update in
            guard let id = update["toolCallId"] as? String else { return nil }
            return "\(id) \(update["status"] as? String ?? "-")"
        }
    }

    /// Runs `body` with a client that can load the session `saved`, whose
    /// conversation is `history`.
    private static func run(
        _ history: [AgentRuntimeMessage],
        _ body: (_ client: ACPV2SetupConnection) async throws -> Void
    ) async throws {
        try await ACPV2SetupConnection.withWorkspace { workspace in
            let now = Date()
            _ = try TerminalSessionStore.save(TerminalSavedSession(
                name: "Saved", sessionID: "saved", cacheKey: nil, workingDirectoryPath: workspace.path,
                createdAt: now, savedAt: now, modelID: "plain", agentID: nil, agentName: nil,
                selectedTools: [], selectedSkillNames: [], thinkingSelection: nil, systemPrompt: nil, history: history,
                checkpointTree: SessionCheckpointTree.fromLinearHistory(history, sessionID: "saved"),
                autosaveChannel: TerminalSavedSession.acpAutosaveChannel
            ))
            let client = try await ACPV2SetupConnection(workspace: workspace, version: .v1)
            try await body(client)
            await client.bridge.shutdown()
        }
    }

    /// Loads the session and returns what the client reads of its calls.
    private static func load(_ client: ACPV2SetupConnection) async throws -> [String] {
        let index = client.transport.messageCount
        _ = try client.result(await client.request("session/load", client.setup("saved")))
        return statuses(client, from: index)
    }

    @Test
    func aCallOfASavedSessionThatNeverEndedIsFailed() async throws {
        let history = [AgentRuntimeMessage(role: .user, content: "Read")]
            + Self.round("done", result: "let a = 1") + Self.round("lost")
        try await Self.run(history) { client in
            let calls = try await Self.load(client)
            #expect(calls == ["done pending", "done completed", "lost failed"])
        }
    }

    /// The call of the turn that runs may still end: only an older one failed.
    @Test
    func aCallOfTheRunningTurnStaysAsAnnounced() async throws {
        let history = [AgentRuntimeMessage(role: .user, content: "One")] + Self.round("lost")
        try await Self.run(history) { client in
            #expect(try await Self.load(client) == ["lost failed"])
            let prompt = client.start("session/prompt", [
                "sessionId": "saved", "prompt": [["type": "text", "text": "Two"]],
            ])
            let turn = try await client.backend.nextTurn()
            // The model can run before the prompt registers its task.
            while await client.bridge.activePromptTaskIDForTesting("saved") == nil { await Task.yield() }
            await client.backend.record(Self.round("running"), sessionID: "saved")
            #expect(try await Self.load(client) == ["lost failed", "running pending"])

            turn.finish("Done")
            await prompt.handler.value
            #expect(try await Self.load(client) == ["lost failed", "running failed"])
        }
    }
}

private extension ZenCODEACPBridge {
    func activePromptTaskIDForTesting(_ sessionID: String) -> UUID? {
        sessions[sessionID]?.activePromptTaskID
    }
}
