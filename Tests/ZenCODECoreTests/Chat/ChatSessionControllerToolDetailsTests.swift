//
//  ChatSessionControllerToolDetailsTests.swift
//  ZenCODE
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

/// `ChatSessionController.toolCallDetail(callID:agentID:)`: the read of one
/// tool call's result a surface makes when the operator asks for that call,
/// from the history the session already holds.
@ChatSessionActor
@Suite("Chat session tool call details")
struct ChatSessionControllerToolDetailsTests {
    private static func toolMessage(
        callID: String,
        output: String,
        isError: Bool = false
    ) -> AgentRuntimeMessage {
        AgentRuntimeMessage(
            role: .tool,
            content: output,
            toolCallID: callID,
            toolName: "local.read",
            toolResultIsError: isError ? true : nil
        )
    }

    private static func agentTranscript(
        _ agentID: String,
        _ calls: [(id: String, output: String)]
    ) -> ChatSubAgentTranscript {
        var kinds: [ChatTurnEntry.Kind] = []
        for call in calls {
            let toolCall = DirectAgentToolCall(id: call.id, name: "local.read", argumentsObject: [:], argumentsJSON: "{}")
            kinds.append(.toolCallStarted(toolCall))
            kinds.append(.toolCallCompleted(
                toolCall,
                result: DirectAgentToolResult(output: call.output, summary: "ok")
            ))
        }
        return ChatSubAgentTranscript(agentID: agentID, kinds: kinds)
    }

    @Test
    func aCallOfAFinishedTurnIsReadFromTheRetainedTranscript() async throws {
        try await withChatHarness { harness in
            harness.controller.transcript = [
                AgentRuntimeMessage(role: .user, content: "read it"),
                Self.toolMessage(callID: "call_1", output: "file contents"),
                Self.toolMessage(callID: "call_2", output: "failed", isError: true)
            ]

            let found = await harness.controller.toolCallDetail(callID: "call_1")
            let failed = await harness.controller.toolCallDetail(callID: "call_2")
            let missing = await harness.controller.toolCallDetail(callID: "call_9")

            #expect(found?.output == "file contents")
            #expect(found?.status == .completed)
            #expect(failed?.status == .failed)
            #expect(missing == nil)
        }
    }

    @Test
    func aCallOfTheRunningTurnIsReadFromTheLiveHistory() async throws {
        // The controller adds a turn's messages to its transcript when the turn
        // ends: the backend history answers while it runs.
        try await withChatHarness { harness in
            await harness.runtime.startLiveSession(
                harness.controller.sessionID,
                history: [Self.toolMessage(callID: "call_live", output: "running output")]
            )

            let result = await harness.controller.toolCallDetail(callID: "call_live")

            #expect(result?.output == "running output")
        }
    }

    @Test
    func anIDThatIsNotUniqueInTheHistoryIsNotGuessed() async throws {
        // A local server may reuse `call_0` in every turn.
        try await withChatHarness { harness in
            harness.controller.transcript = [
                Self.toolMessage(callID: "call_0", output: "first turn"),
                Self.toolMessage(callID: "call_0", output: "second turn"),
                Self.toolMessage(callID: "call_1", output: "other")
            ]

            #expect(await harness.controller.toolCallDetail(callID: "call_0") == nil)
            #expect(await harness.controller.toolCallDetail(callID: "call_1")?.output == "other")
        }
    }

    @Test
    func onlyToolMessagesWithTheIDAreRead() async throws {
        try await withChatHarness { harness in
            harness.controller.transcript = [
                AgentRuntimeMessage(role: .assistant, content: "mentions call_1", toolCallID: "call_1"),
                AgentRuntimeMessage(role: .user, content: "call_1"),
                AgentRuntimeMessage(role: .tool, content: "no id")
            ]

            #expect(await harness.controller.toolCallDetail(callID: "call_1") == nil)
        }
    }

    @Test
    func anEmptyIDReadsNothing() async throws {
        try await withChatHarness { harness in
            harness.controller.transcript = [Self.toolMessage(callID: "call_1", output: "output")]

            for callID in ["", "   ", "\n"] {
                #expect(await harness.controller.toolCallDetail(callID: callID) == nil)
            }
        }
    }

    @Test
    func aCallOfADelegatedAgentIsReadFromItsTranscriptUntilTheAgentEnds() async throws {
        try await withChatHarness { harness in
            await harness.runtime.setSubAgentTranscript(
                Self.agentTranscript("agent_a", [("call_1", "from the agent")])
            )

            let found = await harness.controller.toolCallDetail(callID: "call_1", agentID: "agent_a")

            #expect(found?.output == "from the agent")

            await harness.runtime.removeSubAgentTranscript(agentID: "agent_a")
            #expect(await harness.controller.toolCallDetail(callID: "call_1", agentID: "agent_a") == nil)
            #expect(await harness.controller.toolCallDetail(callID: "call_1", agentID: "agent_unknown") == nil)
        }
    }

    @Test
    func aDelegatedAgentsAmbiguousIDIsNotGuessed() async throws {
        try await withChatHarness { harness in
            await harness.runtime.setSubAgentTranscript(
                Self.agentTranscript("agent_a", [("call_1", "one"), ("call_1", "two")])
            )

            #expect(await harness.controller.toolCallDetail(callID: "call_1", agentID: "agent_a") == nil)
        }
    }

    @Test
    func aBlankAgentIsTheCoordinator() async throws {
        try await withChatHarness { harness in
            harness.controller.transcript = [Self.toolMessage(callID: "call_1", output: "coordinator output")]

            #expect(await harness.controller.toolCallDetail(callID: "call_1", agentID: " ")?.output
                == "coordinator output")
        }
    }

    @Test
    func onlyCompletedCallsCount() {
        let call = DirectAgentToolCall(id: "call_1", name: "local.read", argumentsObject: [:], argumentsJSON: "{}")
        let kinds: [ChatTurnEntry.Kind] = [
            .userPrompt(text: "go", attachments: [], origin: .unknown),
            .toolCallStarted(call)
        ]

        #expect(ChatSessionController.uniqueToolResult(callID: "call_1", in: kinds) == nil)
        #expect(ChatSessionController.uniqueToolResult(callID: "call_1", in: [ChatTurnEntry.Kind]()) == nil)
    }
}
