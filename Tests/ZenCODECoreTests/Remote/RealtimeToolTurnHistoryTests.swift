//
//  RealtimeToolTurnHistoryTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 27/12/26.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODERuntime

struct RealtimeToolTurnHistoryTests {
    @Test("A written turn with a tool on a live model keeps its tool messages in the history and its voice open")
    func aWrittenToolTurnKeepsItsMessagesAndTheVoice() async throws {
        let match = try #require(RealtimeModelRegistry.match(
            provider: AgentRemoteProvider(
                name: "Local", baseURL: "http://127.0.0.1:9/v1", modelID: "realtime-test",
                providerProfileID: .custom, authPolicy: .noAuthentication
            ),
            modelID: nil, apiKey: nil
        ))
        let responses = [
            [
                #"{"type":"response.output_audio_transcript.delta","delta":"Let me look."}"#,
                #"{"type":"response.function_call_arguments.done","call_id":"call-1","name":"tool_test_look","arguments":"{}"}"#
            ],
            [#"{"type":"response.output_audio_transcript.delta","delta":"All good."}"#]
        ]
        let runner = AgentCoreSessionRunner(
            backendFactory: { configuration, mcpRuntime in
                RealtimeGenerationClient(
                    configuration: configuration, match: match, mcpRuntime: mcpRuntime,
                    socketFactory: { ScriptedRealtimeSocket(responses: responses) }
                )
            },
            taskGraphStore: nil,
            sessionTurnLease: AgentSessionTurnLease(),
            memoryGraphStoreRegistry: MemoryGraphStoreRegistry()
        )
        let configuration = AgentCoreSessionConfiguration(
            sessionID: "live-tool-turn-\(UUID().uuidString)",
            modelID: "realtime-test",
            workingDirectory: FileManager.default.temporaryDirectory,
            systemPrompt: "Test",
            cacheKey: nil,
            history: [],
            allowedToolNames: ["test.look"]
        )
        try await withIsolatedSupportDirectory {
            let link = try #require(try await runner.attachRealtimeVoice(configuration: configuration, authorizeTool: nil))
            let reported = Mutex<[AgentRuntimeMessage]>([])

            _ = try await runner.sendPrompt(
                configuration: configuration,
                prompt: "Look",
                attachments: [],
                toolProviders: [AgentToolProvider(
                    tools: [ToolDescriptor(name: "test.look", description: "Looks.", inputSchema: "{}")],
                    executor: { _ in "seen" }
                )],
                onEvent: { event in
                    if case let .sessionSnapshot(snapshot) = event { reported.withLock { $0 = snapshot.history } }
                }
            )

            #expect(reported.withLock { $0 } == [
                AgentRuntimeMessage(role: .user, content: "Look"),
                AgentRuntimeMessage(
                    role: .assistant, content: "Let me look.",
                    toolCalls: [AgentRuntimeToolCall(id: "call-1", name: "test.look", argumentsJSON: "{}")]
                ),
                AgentRuntimeMessage(role: .tool, content: "seen", toolCallID: "call-1", toolName: "test.look"),
                AgentRuntimeMessage(role: .assistant, content: "All good.")
            ])
            #expect(link.isOpen)
            await runner.shutdown()
        }
    }
}

/// The server side of an OpenAI Realtime socket: each `response.create` gets
/// the next of `responses`.
private actor ScriptedRealtimeSocket: RealtimeSocket {
    private var responses: [[String]]
    private var incoming = [#"{"type":"session.created"}"#]
    private var isClosed = false

    init(responses: [[String]]) {
        self.responses = responses
    }

    func send(_ text: String) {
        if text.contains(#""type":"session.update""#) {
            incoming.append(#"{"type":"session.updated"}"#)
        } else if text.contains(#""type":"response.create""#), !responses.isEmpty {
            incoming.append(#"{"type":"response.created"}"#)
            incoming += responses.removeFirst()
            incoming.append(#"{"type":"response.done","response":{"status":"completed"}}"#)
        }
    }

    func receive() async throws -> String? {
        while incoming.isEmpty {
            guard !isClosed else { return nil }
            try await Task.sleep(for: .milliseconds(2))
        }
        return incoming.removeFirst()
    }

    func close() {
        isClosed = true
    }
}
