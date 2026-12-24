//
//  AnthropicProgressUpdateTests.swift
//  ZenCODECoreTests
//
//  The notes Claude writes between tool calls come back as `thinking` blocks:
//  they are assistant text, live and in the transcript of a sub-agent, while
//  the history keeps the signed blocks as they came.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODERuntime

@Suite
struct AnthropicProgressUpdateTests {
    private static let update = "Ho ricevuto le decisioni; ora scrivo il lettore."

    // MARK: - Whole turn

    private static func sse(_ events: [String]) -> RecordingHTTPServer.Response {
        .sse(events.map { "data: \($0)\n\n" }.joined())
    }

    private static func thinkingBlock(_ index: Int, _ deltas: [String]) -> [String] {
        [#"{"type":"content_block_start","index":\#(index),"content_block":{"type":"thinking","thinking":"","signature":""}}"#]
            + deltas.map {
                #"{"type":"content_block_delta","index":\#(index),"delta":{"type":"thinking_delta","thinking":"\#($0)"}}"#
            }
            + [
                #"{"type":"content_block_delta","index":\#(index),"delta":{"type":"signature_delta","signature":"sig-\#(index)"}}"#,
                #"{"type":"content_block_stop","index":\#(index)}"#,
            ]
    }

    /// Reasoning, an update, and a tool call; then the final answer.
    private static func respond(_ request: Int) -> RecordingHTTPServer.Response {
        let start = #"{"type":"message_start","message":{"usage":{"input_tokens":3}}}"#
        let stop = #"{"type":"message_stop"}"#
        guard request == 0 else {
            return sse([
                start,
                #"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#,
                #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Fatto."}}"#,
                #"{"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":2}}"#,
                stop,
            ])
        }
        return sse(
            [start]
                + thinkingBlock(0, ["Now I'm writing ", #"the code.\n\n"#])
                + thinkingBlock(1, ["Ho ricevuto le decisioni; ", #"ora scrivo il lettore.\n\n"#])
                + [
                    #"{"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"toolu_1","name":"missing_tool","input":{}}}"#,
                    #"{"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":9}}"#,
                    stop,
                ]
        )
    }

    @Test("An update is assistant text live and in the sub-agent transcript; the history keeps its signed block", arguments: [true, false])
    func updateOfATurn(subscription: Bool) async throws {
        try await withRemoteClients(kind: .anthropicMessages) { _, index in
            Self.respond(index)
        } _: { fixture in
            let client: any ScreenShareBackend = subscription
                ? try await fixture.makeAnthropicSubscriptionClient()
                : fixture.makeClient()
            let events = EventLog()
            let response = try await fixture.turn(client, sessionID: "s", prompt: "Procedi", events: events)
            #expect(response.text == "Fatto.")

            let streamed = events.recorded.compactMap { event -> String? in
                switch event {
                case let .thought(text): "thought: \(text)"
                case let .content(text): "content: \(text)"
                case .toolCallStarted: "tool"
                default: nil
                }
            }
            #expect(streamed == [
                "thought: Now I'm writing ", "thought: the code.\n\n",
                "content: \(Self.update)", "tool", "content: Fatto.",
            ])

            let snapshot = if let client = client as? AnthropicSubscriptionGenerationClient {
                await client.snapshotSession(id: "s")
            } else {
                await (client as? RemoteGenerationClient)?.snapshotSession(id: "s")
            }
            let message = try #require(snapshot?.history.first { !$0.toolCalls.isEmpty })
            #expect(message.content.isEmpty)
            let blocks = try JSONDecoder().decode(
                JSONValue.self,
                from: Data(try #require(message.thinkingBlocksJSON).utf8)
            )
            guard case let .array(recorded) = blocks else {
                Issue.record("The thinking blocks are not an array")
                return
            }
            #expect(recorded.map { $0.objectValue?["signature"] } == [.string("sig-0"), .string("sig-1")])

            let presented = DirectSubAgentRuntime.transcriptMessageWithThinkingBlockText(message)
            #expect(presented.reasoningContent == "Now I'm writing the code.")
            #expect(presented.content == Self.update)
        }
    }

    // MARK: - Rule

    private static func message(
        _ blocks: [(type: String, text: String)],
        content: String = "",
        hasToolCall: Bool = true
    ) throws -> AgentRuntimeMessage {
        let json = JSONValue.array(blocks.map {
            .object(["type": .string($0.type), "thinking": .string($0.text), "signature": .string("s")])
        })
        return AgentRuntimeMessage(
            role: .assistant,
            content: content,
            thinkingBlocksJSON: String(decoding: try JSONEncoder().encode(json), as: UTF8.self),
            toolCalls: hasToolCall
                ? [AgentRuntimeToolCall(id: "c", name: "local.read", argumentsJSON: "{}")]
                : []
        )
    }

    @Test("Blocks that are not in the place of an update stay reasoning in the transcript")
    func transcriptReasoning() throws {
        func presented(_ message: AgentRuntimeMessage) -> [String?] {
            let message = DirectSubAgentRuntime.transcriptMessageWithThinkingBlockText(message)
            return [message.reasoningContent, message.content]
        }
        let two = [(type: "thinking", text: "A"), (type: "thinking", text: "B")]
        #expect(presented(try Self.message(two)) == ["A", "B"])
        #expect(presented(try Self.message(two, hasToolCall: false)) == ["A\n\nB", ""])
        #expect(presented(try Self.message(two, content: "Testo")) == ["A\n\nB", "Testo"])
        #expect(presented(try Self.message([two[0]])) == ["A", ""])
        #expect(presented(try Self.message([two[0], (type: "thinking", text: " \n")])) == ["A", ""])
        #expect(presented(try Self.message([(type: "redacted_thinking", text: ""), two[1]])) == ["B", ""])
        // The reasoning can be empty: the update is still an update.
        #expect(presented(try Self.message([(type: "thinking", text: ""), two[1]])) == [nil, "B"])
    }

    @Test("A held block that no tool call follows is released as reasoning, once")
    func relayReleasesReasoning() {
        func text(_ event: DirectAgentEvent?) -> String? {
            switch event {
            case let .thought(text)?: "thought: \(text)"
            case let .content(text)?: "content: \(text)"
            default: nil
            }
        }
        var relay = AnthropicProgressUpdate.Relay()
        #expect(relay.blockStarted(type: "thinking") == nil)
        #expect(text(relay.thinking("A")) == "thought: A")
        #expect(relay.blockStarted(type: "thinking") == nil)
        #expect(relay.thinking("B ") == nil)
        #expect(relay.thinking("b") == nil)
        #expect(text(relay.blockStarted(type: "thinking")) == "thought: B b")
        #expect(relay.thinking("C\n\n") == nil)
        #expect(text(relay.blockStarted(type: "tool_use")) == "content: C")
        #expect(relay.blockStarted(type: "thinking") == nil)
        #expect(text(relay.thinking("D")) == "thought: D")
        #expect(relay.blockStarted(type: "thinking") == nil)
        #expect(relay.thinking("E") == nil)
        #expect(text(relay.finish()) == "thought: E")
        #expect(relay.finish() == nil)
    }
}
