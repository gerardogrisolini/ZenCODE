//
//  AnthropicEmptyResponseTests.swift
//  ZenCODE
//
//  The Claude Subscription prompt loop on a round with no visible output and on
//  a refusal, against a local server that scripts every response.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODERuntime

struct AnthropicEmptyResponseTests {
    private static let sessionID = "empty-response"

    private let workspace = FileManager.default.temporaryDirectory
        .appendingPathComponent("ZenCODE-empty-response-\(UUID().uuidString)", isDirectory: true)

    @Test func aThinkingOnlyRoundAfterAToolIsContinued() async throws {
        try await withClient(replies: [
            Self.reply([Self.toolUse("tool_local_pwd", input: "{}")], stopReason: "tool_use"),
            Self.reply([Self.thinking], stopReason: "end_turn"),
            Self.reply([Self.text("All done.")], stopReason: "end_turn")
        ]) { client, server in
            let response = try await client.sendPrompt(
                sessionID: Self.sessionID,
                prompt: "Do it.",
                attachments: [],
                onEvent: { _ in }
            )
            #expect(response.text == "All done.")
            #expect(response.stopReason == "end_turn")

            // The continuation follows the tool result of the third request.
            let requests = server.requests
            try #require(requests.count == 3)
            let body = try #require(
                try JSONSerialization.jsonObject(with: requests[2].body) as? [String: Any]
            )
            let messages = try #require(body["messages"] as? [[String: Any]])
            let blocks = try #require(messages.last?["content"] as? [[String: Any]])
            let types = blocks.compactMap { $0["type"] as? String }
            #expect(types == ["tool_result", "text"])
            #expect(blocks.last?["text"] as? String == RemoteGenerationClient.emptyResponseContinuationPrompt)

            // No user message was added, and the history keeps the continuation.
            let snapshot = await client.snapshotSession(id: Self.sessionID)
            let history = try #require(snapshot).history
            let roles = history.map(\.role)
            try #require(roles == [.user, .assistant, .tool, .assistant])
            #expect(history[2].turnAddition == RemoteGenerationClient.emptyResponseContinuationPrompt)
        }
    }

    @Test func aRefusalEndsTheTurnWithoutRunningItsToolCall() async throws {
        let file = workspace.appendingPathComponent("refused.txt")
        let input = JSONValue(jsonObject: ["path": file.path, "content": "refused"])
            .compactString(sortedKeys: true)
        try await withClient(replies: [
            Self.reply(
                [Self.toolUse("tool_local_write", input: input)],
                stopReason: "refusal",
                stopDetails: ["type": "refusal", "category": "cyber", "explanation": "Declined."]
            )
        ]) { client, server in
            let startedTools = ToolStarts()
            let response = try await client.sendPrompt(
                sessionID: Self.sessionID,
                prompt: "Do it.",
                attachments: [],
                onEvent: { event in
                    if case .toolCallStarted = event {
                        startedTools.count.withLock { $0 += 1 }
                    }
                }
            )
            #expect(response.stopReason == "refusal")
            #expect(response.stopDetail == "cyber: Declined.")
            #expect(server.requests.count == 1)
            let started = startedTools.count.withLock { $0 }
            #expect(started == 0)
            #expect(!FileManager.default.fileExists(atPath: file.path))

            // The refused round stays out of the history.
            let snapshot = await client.snapshotSession(id: Self.sessionID)
            let roles = try #require(snapshot).history.map(\.role)
            #expect(roles == [.user])
        }
    }

    @Test func emptyRoundsEndTheTurnAfterThreeContinuations() async throws {
        let empty = Self.reply([Self.thinking], stopReason: "end_turn")
        try await withClient(replies: Array(repeating: empty, count: 5)) { client, server in
            let response = try await client.sendPrompt(
                sessionID: Self.sessionID,
                prompt: "Do it.",
                attachments: [],
                onEvent: { _ in }
            )
            #expect(response.text.isEmpty)
            #expect(response.stopReason == "end_turn")
            #expect(server.requests.count == 4)
        }
    }

    // MARK: - Fixture

    private final class ToolStarts: Sendable {
        let count = Mutex(0)
    }

    /// A client with one session whose requests take `replies` in order.
    private func withClient(
        replies: [String],
        _ body: (AnthropicSubscriptionGenerationClient, LocalHTTPServer) async throws -> Void
    ) async throws {
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let server = try await LocalHTTPServer { request, channel in
            guard request.index < replies.count else {
                LocalHTTPServer.write("HTTP/1.1 500 Internal Server Error\r\nContent-Length: 0\r\n\r\n", to: channel)
                return
            }
            let events = replies[request.index]
            LocalHTTPServer.write(
                "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n"
                    + "Content-Length: \(events.utf8.count)\r\n\r\n\(events)",
                to: channel
            )
        }
        let client = AnthropicSubscriptionGenerationClient(
            configuration: AgentRuntimeConfiguration(
                modelID: nil,
                workingDirectory: workspace,
                maxToolRounds: 8,
                toolAuthorizationHandler: { _ in true }
            ),
            provider: AgentRemoteProvider(
                name: "Claude",
                baseURL: AgentRemoteProvider.anthropicSubscriptionBaseURL,
                modelID: "claude-loopback-test"
            ),
            messagesEndpointURLOverride: URL(string: "\(server.baseURL)/v1/messages"),
            swiftFeatureRuntime: SwiftFeatureRuntime(features: [])
        )
        let credentials = AnthropicSubscriptionCredentials(
            accessToken: "test-access",
            refreshToken: "test-refresh",
            expiresAt: .distantFuture
        )
        await client.setCredentialProviders(load: { credentials }, refresh: { $0 })
        await client.createSession(
            id: Self.sessionID,
            cwd: workspace.path,
            systemPrompt: "Test.",
            allowedToolNames: ["local.pwd", "local.write"]
        )
        do {
            try await body(client, server)
        } catch {
            await client.shutdown()
            await server.stop()
            throw error
        }
        await client.shutdown()
        await server.stop()
    }

    // MARK: - Scripted responses

    private typealias Block = (start: [String: Any], deltas: [[String: Any]])

    private static var thinking: Block {
        (
            ["type": "thinking", "thinking": "", "signature": ""],
            [
                ["type": "thinking_delta", "thinking": "Reasoning."],
                ["type": "signature_delta", "signature": "signature"]
            ]
        )
    }

    private static func text(_ value: String) -> Block {
        (["type": "text", "text": ""], [["type": "text_delta", "text": value]])
    }

    private static func toolUse(_ name: String, input: String) -> Block {
        (
            ["type": "tool_use", "id": "toolu_1", "name": name, "input": [String: Any]()],
            [["type": "input_json_delta", "partial_json": input]]
        )
    }

    /// The SSE body of one response: its content blocks, then its ending.
    private static func reply(
        _ blocks: [Block],
        stopReason: String,
        stopDetails: [String: String]? = nil
    ) -> String {
        var events: [[String: Any]] = [["type": "message_start", "message": ["usage": ["input_tokens": 10]]]]
        for (index, block) in blocks.enumerated() {
            events.append(["type": "content_block_start", "index": index, "content_block": block.start])
            events += block.deltas.map { ["type": "content_block_delta", "index": index, "delta": $0] }
            events.append(["type": "content_block_stop", "index": index])
        }
        var delta: [String: Any] = ["stop_reason": stopReason]
        if let stopDetails {
            delta["stop_details"] = stopDetails
        }
        events.append(["type": "message_delta", "delta": delta, "usage": ["output_tokens": 5]])
        events.append(["type": "message_stop"])
        return events
            .map { "data: \(JSONValue(jsonObject: $0).compactString(sortedKeys: true))\n\n" }
            .joined()
    }
}
