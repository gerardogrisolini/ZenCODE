//
//  LiveChatDeliveryTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  A live chat message that arrives while its recipient works reaches the model
//  as a user message after the results of the tool round, never inside a result:
//  there a model takes it for output of the tool and does not follow it.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODERuntime

@Suite
struct LiveChatDeliveryTests {
    private static let text = "Fermati e usa la v2"
    private static let delivery = DirectSubAgentRuntime.inlineSharedChatDeliveryBlock([
        AgentSharedChat.Message(
            roomID: "room",
            sender: AgentSharedChat.implicitOperator(roomID: "room"),
            recipientIDs: [],
            text: text
        )
    ])

    // MARK: - On the wire

    /// The first request is answered with two calls of the same round, every
    /// other one with text.
    private static let toolRoundResponder: @Sendable (RecordingHTTPServer.Request, Int) -> RecordingHTTPServer.Response = {
        request, index in
        guard index == 0 else { return RecordingHTTPServer.textResponder(request, index) }
        func frames(_ frames: [String]) -> RecordingHTTPServer.Response {
            .sse(frames.map { "data: \($0)\n\n" }.joined())
        }
        if request.path.hasSuffix("/responses") {
            return frames((0...1).map {
                #"{"type":"response.output_item.done","output_index":\#($0),"item":{"type":"function_call","id":"fc_\#($0)","#
                    + #""call_id":"call_\#($0)","name":"todo_read","arguments":"{}"}}"#
            } + [#"{"type":"response.completed","response":{}}"#])
        }
        if request.path.hasSuffix("/messages") {
            return frames(
                [#"{"type":"message_start","message":{"usage":{"input_tokens":3}}}"#]
                    + (0...1).flatMap {
                        [
                            #"{"type":"content_block_start","index":\#($0),"content_block":{"type":"tool_use","id":"call_\#($0)","#
                                + #""name":"todo_read","input":{}}}"#,
                            #"{"type":"content_block_delta","index":\#($0),"delta":{"type":"input_json_delta","partial_json":"{}"}}"#,
                            #"{"type":"content_block_stop","index":\#($0)}"#
                        ]
                    }
                    + [
                        #"{"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":2}}"#,
                        #"{"type":"message_stop"}"#
                    ]
            )
        }
        let calls = (0...1).map {
            #"{"index":\#($0),"id":"call_\#($0)","type":"function","function":{"name":"todo_read","arguments":"{}"}}"#
        }.joined(separator: ",")
        return frames([#"{"choices":[{"delta":{"tool_calls":[\#(calls)]},"finish_reason":"tool_calls"}]}"#, "[DONE]"])
    }

    /// What `body` holds after the assistant's last calls, one label per item,
    /// and the texts by label.
    private static func tail(of body: Data) throws -> (labels: [String], texts: [String]) {
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let items: [[String: Any]]
        if let input = object["input"] as? [[String: Any]] {
            items = Array(input[(input.lastIndex { $0["type"] as? String == "function_call" }! + 1)...])
        } else {
            let messages = try #require(object["messages"] as? [[String: Any]])
            let tail = messages[(messages.lastIndex { $0["role"] as? String == "assistant" }! + 1)...]
            items = tail.flatMap { message in
                (message["content"] as? [[String: Any]]) ?? [message]
            }
        }
        let labels = items.map { $0["type"] as? String ?? $0["role"] as? String ?? "?" }
        let texts = try items.map {
            String(decoding: try JSONSerialization.data(withJSONObject: $0, options: [.withoutEscapingSlashes]), as: UTF8.self)
        }
        return (labels, texts)
    }

    enum Client: String, CaseIterable, Sendable {
        case chatCompletions, responses, anthropicMessages, anthropicSubscription
    }

    @Test(arguments: Client.allCases)
    func theOperatorIsReadAsTheUserAfterTheWholeRound(_ kind: Client) async throws {
        try await withRemoteClients(
            kind: RemoteEndpointKind(rawValue: kind.rawValue) ?? .anthropicMessages,
            responder: Self.toolRoundResponder
        ) { fixture in
            let sessionID = "session-\(UUID().uuidString)"
            let cwd = fixture.workingDirectory.path
            let backend: any ScreenShareBackend
            if kind == .anthropicSubscription {
                let client = try await fixture.makeAnthropicSubscriptionClient()
                await client.createSession(id: sessionID, cwd: cwd, allowedToolNames: ["todo.read"])
                backend = client
            } else {
                let client = fixture.makeClient()
                await client.createSession(id: sessionID, cwd: cwd, allowedToolNames: ["todo.read"])
                backend = client
            }
            let chat = await backend.screenShareExecutor.sharedChat
            try await chat.registerCoordinator(roomID: sessionID)
            try await chat.sendFromOperator(roomID: sessionID, destination: .coordinator, text: Self.text)

            let events = EventLog()
            try await fixture.turn(backend, sessionID: sessionID, prompt: "Confronta v1 e v2", events: events)

            let requests = fixture.server.requests
            try #require(requests.count == 2)
            let (labels, texts) = try Self.tail(of: requests[1].body)
            switch kind {
            case .chatCompletions: #expect(labels == ["tool", "tool", "user"])
            case .responses: #expect(labels == ["function_call_output", "function_call_output", "message"])
            case .anthropicMessages, .anthropicSubscription: #expect(labels == ["tool_result", "tool_result", "text"])
            }
            #expect(texts.map { $0.contains(Self.text) } == [false, false, true])
            #expect(texts.last?.contains("from Operator (human") == true)
            if kind == .responses {
                #expect(texts.last?.contains(#""role":"user""#) == true)
            }

            // Neither the output a surface shows nor the one of the model holds it.
            for case let .toolCallCompleted(_, result) in events.recorded {
                #expect(!result.output.contains(Self.text) && !result.modelOutput.contains(Self.text))
            }

            // The next turn sends it again in the same place, and no request
            // carries the private key.
            try await fixture.turn(backend, sessionID: sessionID, prompt: "Continua")
            let next = try #require(fixture.server.requests.last?.body)
            #expect(String(decoding: next, as: UTF8.self).components(separatedBy: Self.text).count == 2)
            for request in fixture.server.requests {
                #expect(!String(decoding: request.body, as: UTF8.self).contains(RemoteGenerationClient.turnAdditionKey))
            }
        }
    }

    /// The history holds the message beside the result it came with: the only
    /// prompts are the user's, and a session rebuilt from it sends the same.
    @Test
    func theHistoryKeepsItBesideTheResult() async throws {
        try await withRemoteClients(responder: Self.toolRoundResponder) { fixture in
            let sessionID = "session-\(UUID().uuidString)"
            let client = fixture.makeClient()
            await client.createSession(id: sessionID, cwd: fixture.workingDirectory.path, allowedToolNames: ["todo.read"])
            let chat = await client.toolExecutor.sharedChat
            try await chat.registerCoordinator(roomID: sessionID)
            try await chat.sendFromOperator(roomID: sessionID, destination: .coordinator, text: Self.text)
            try await fixture.turn(client, sessionID: sessionID, prompt: "Confronta v1 e v2")

            let history = try #require(await client.snapshotSession(id: sessionID)).history
            #expect(history.map(\.role) == [.user, .assistant, .tool, .tool, .assistant])
            #expect(history.allSatisfy { !$0.content.contains(Self.text) })
            #expect(history.compactMap(\.turnAddition).count == 1)

            let saved = try JSONDecoder().decode([AgentRuntimeMessage].self, from: JSONEncoder().encode(history))
            #expect(saved == history)
            let wire = Self.chatCompletionsWire(saved.compactMap(RemoteGenerationClient.remoteMessage(from:)))
            #expect(wire.map { $0["role"] as? String } == ["user", "assistant", "tool", "tool", "user", "assistant"])
            #expect((wire[4]["content"] as? String)?.contains(Self.text) == true)
        }
    }

    // MARK: - Conversions

    private static func chatCompletionsWire(_ messages: [[String: Any]]) -> [[String: Any]] {
        RemoteGenerationClient.chatCompletionsMessagesExpandingToolImages(
            from: RemoteGenerationClient.chatCompletionsWireHistoryMessages(
                from: RemoteGenerationClient.applyingCurrentTurnMemory(
                    to: messages, block: "<memory>ricordo</memory>", instruction: nil
                ),
                replayPolicy: .currentToolRound(requiresPlaceholder: true)
            )
        )
    }

    private static func round(attachments: [AgentRuntimeAttachment] = []) -> [[String: Any]] {
        let calls = ["a", "b"].map { DirectAgentToolCall(id: $0, name: "todo.read", argumentsObject: [:], argumentsJSON: "{}") }
        let first = DirectAgentToolResult(output: "one", summary: "one", attachments: attachments)
            .delivering(liveChatPrompt: delivery)
            .withElapsed(.seconds(1))
        let second = DirectAgentToolResult(output: "two", summary: "two")
        return [
            ["role": "user", "content": "Vai"],
            [
                "role": "assistant", "content": "", "reasoning_content": "ragiono", "response_id": "resp_1",
                "tool_calls": calls.map(\.functionCallPayload)
            ],
            RemoteGenerationClient.toolResultMessage(toolCall: calls[0], result: first),
            RemoteGenerationClient.toolResultMessage(toolCall: calls[1], result: second)
        ]
    }

    /// The prompt stays the last one of the turn: it takes the memory block, and
    /// the reasoning of the round, which some providers require back, is kept.
    @Test
    func itIsNotTheStartOfATurn() {
        let wire = Self.chatCompletionsWire(Self.round())
        #expect(wire.map { $0["role"] as? String } == ["user", "assistant", "tool", "tool", "user"])
        #expect(wire[0]["content"] as? String == "Vai\n\n<memory>ricordo</memory>")
        #expect(wire[1]["reasoning_content"] as? String == "ragiono")
        #expect(wire[4]["content"] as? String == Self.delivery)
    }

    /// With an image returned by a tool, one user message holds both.
    @Test
    func itSharesTheMessageOfTheToolImages() throws {
        let image = AgentRuntimeAttachment(
            kind: .image, data: Data([1, 2, 3]), contentType: "image/png", originalFilename: "a.png"
        )
        let messages = Self.round(attachments: [image])

        let wire = Self.chatCompletionsWire(messages)
        #expect(wire.count == 5)
        let content = try #require(wire.last?["content"] as? [[String: Any]])
        #expect(content.map { $0["type"] as? String } == ["text", "image_url", "text"])
        #expect(content.last?["text"] as? String == Self.delivery)

        let input = try RemoteGenerationClient.validatedResponsesInputPayload(from: messages).input
        let items = try #require((input.last as? [String: Any])?["content"] as? [[String: Any]])
        #expect(items.map { $0["type"] as? String } == ["input_text", "input_image", "input_text"])
        #expect(items.last?["text"] as? String == Self.delivery)
    }

    /// A ChatGPT request that continues a response sends it with the results.
    @Test
    func theChatGPTContinuationCarriesIt() throws {
        let payload = ChatGPTSubscriptionRequestBuilder.requestInputPayload(
            from: Self.round(),
            continuation: ChatGPTSubscriptionContinuationState(responseID: "resp_1", messageCount: 2, instructions: "")
        )
        let delta = try #require(payload.cachedWebSocketInput as? [[String: Any]])
        #expect(delta.map { $0["type"] as? String } == ["function_call_output", "function_call_output", "message"])
        #expect(delta.last?["role"] as? String == "user")
    }

    @Test
    func ds4RendersItAfterTheObservation() {
        let rendered = DS4TranscriptRenderer.render(messages: Self.round(), context: DS4Mistral5Tests.context(tools: false))
        #expect(rendered.operations.suffix(3) == [
            .message(role: "tool", content: "Tool result 1 (todo.read):\none\nTool result 2 (todo.read):\ntwo\n"),
            .message(role: "user", content: Self.delivery),
            .assistantPrefix(mode: DS4EngineABI.ThinkMode.high)
        ])
    }

    // MARK: - Outside a request

    /// The turn recorded from its events holds what the backend holds.
    @Test
    func theRecordedTurnKeepsIt() async {
        let snapshot = AgentRuntimeSessionSnapshot(
            sessionID: "session", workingDirectoryPath: "/tmp", systemPrompt: nil, cacheKey: nil, history: [],
            allowedToolNames: nil, thinkingSelection: nil, preserveThinking: false
        )
        let recorder = AgentCorePromptTurnRecorder(initialSnapshot: snapshot, prompt: "Vai", attachments: [])
        let call = DirectAgentToolCall(id: "a", name: "todo.read", argumentsObject: [:], argumentsJSON: "{}")
        let result = DirectAgentToolResult(output: "one", summary: "one").delivering(liveChatPrompt: Self.delivery)
        await recorder.record(.toolCallCompleted(call, result))
        let last = await recorder.snapshot().history.last
        #expect(last?.content == "one")
        #expect(last?.turnAddition == Self.delivery)
    }

    /// A compaction keeps who wrote what, without the instructions on how to reply.
    @Test
    func theCompactionSummaryKeepsTheMessage() throws {
        let message = AgentRuntimeMessage(role: .tool, content: "one", toolCallID: "a", toolName: "todo.read", turnAddition: Self.delivery)
        let entries = AgentConversationCompactionSupport.summaryEntries(for: message)
        let entry = try #require(entries.first { $0.prefix.hasSuffix("Live chat: ") })
        let text = entry.compacted(limit: 10_000)
        #expect(text.contains(Self.text) && text.contains("from Operator (human"))
        #expect(!text.contains("Reply NOW"))
        // The memory block of a prompt stays out of the summary, as before.
        let prompt = AgentRuntimeMessage(role: .user, content: "Vai", turnAddition: "<memory>ricordo</memory>")
        #expect(AgentConversationCompactionSupport.summaryEntries(for: prompt).count == 1)
    }

    // MARK: - Live models

    private static func sendResult(_ client: isolated RealtimeGenerationClient, sessionID: String) async throws {
        let live = try #require(client.liveConnections[sessionID])
        let call = RealtimeToolCall(id: "call-1", wireName: "todo_read", argumentsJSON: "{}")
        let result = DirectAgentToolResult(output: "one", summary: "one").delivering(liveChatPrompt: delivery)
        try await client.sendExecutedToolResult(call, local: call.directToolCall, result: result, sessionID: sessionID, live: live)
    }

    @Test
    func openAILiveReadsItAsAUserItemWithoutANewAnswer() async throws {
        let harness = try await Harness(match: try openAIMatch(), kind: .openAI)
        harness.share.end(owner: harness.owner)
        _ = try await harness.prompt("Ciao")
        let before = harness.server.sent(on: 0).count
        try await Self.sendResult(harness.client, sessionID: harness.sessionID)
        try await waitUntil("the result and the message arrive") { harness.server.sent(on: 0).count >= before + 2 }

        let items = harness.server.sent(on: 0).dropFirst(before).compactMap { $0["item"] as? [String: Any] }
        #expect(items.map { $0["type"] as? String } == ["function_call_output", "message"])
        #expect(items.first?["output"] as? String == "one")
        #expect(items.last?["role"] as? String == "user")
        await harness.finish()
    }

    /// On Gemini Live a text input asks for an answer of its own, so the
    /// message stays with the result.
    @Test
    func geminiLiveReadsItWithTheResult() async throws {
        let harness = try await Harness(match: try geminiMatch(), kind: .gemini)
        harness.share.end(owner: harness.owner)
        _ = try await harness.prompt("Ciao")
        try await Self.sendResult(harness.client, sessionID: harness.sessionID)
        try await waitUntil("the result arrives") {
            harness.server.sent(on: 0).contains { $0["toolResponse"] != nil }
        }
        let socket = try #require(harness.server.sockets.first)
        let reply = try #require(socket.sent.first { $0.contains("toolResponse") })
        #expect(reply.contains("one") && reply.contains(Self.text))
        await harness.finish()
    }
}
