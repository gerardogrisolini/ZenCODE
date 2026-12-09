//
//  ChatGPTUsageStatisticsRoundTests.swift
//  ZenCODECoreTests
//
//  Which rounds of `ChatGPTSubscriptionGenerationClient.sendPrompt` count in
//  the usage statistics, over the WebSocket doubles of the other ChatGPT tests:
//  every response that completed, even when the round is then retried or
//  cancelled; never one that failed before completing.
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

extension RemoteSessionSnapshotTests {
    private typealias ChatGPTUsageFrames = [Result<ChatGPTSubscriptionWebSocketMessage, Error>]

    private static let chatGPTUsageGroup = "chatgpt|ChatGPT Subscription|gpt-5"
    private static let chatGPTUsageAnswer = #"{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Recovered"}]}"#
    private static let chatGPTUsageInvalidCall = #"{"type":"function_call","id":"fc_1","call_id":"call_1","name":"zencode_test_missing_tool","arguments":"{\"path\":"}"#

    /// One response that completed with `output`, then nothing more.
    private func chatGPTUsageCompleted(_ output: String, input: Int, completion: Int) -> ChatGPTUsageFrames {
        let usage = #""input_tokens":\#(input),"output_tokens":\#(completion),"total_tokens":\#(input + completion)"#
        return [.success(.text(#"{"type":"response.completed","response":{"id":"r","status":"completed","usage":{\#(usage)},"output":[\#(output)]}}"#))]
    }

    /// One scripted connection per entry; the connections beyond them fail at once.
    private func chatGPTUsageTurn(
        _ connections: [ChatGPTUsageFrames],
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void = { _ in }
    ) async -> (usage: RecordedUsage, outcome: String) {
        let pending = Mutex(connections)
        let pool = ChatGPTSubscriptionWebSocketPool(
            heartbeatIntervalNanoseconds: UInt64.max,
            webSocketTaskFactory: { _ in
                ChatGPTSubscriptionTestWebSocketTask(receiveOutcomes: pending.withLock {
                    $0.isEmpty ? [.failure(RemoteTransportError.closed)] : $0.removeFirst()
                })
            }
        )
        let client = ChatGPTSubscriptionGenerationClient(
            configuration: AgentRuntimeConfiguration(
                modelID: "chatgpt:gpt-5",
                workingDirectory: FileManager.default.temporaryDirectory,
                maxToolRounds: 4,
                toolAuthorizationHandler: nil
            ),
            webSocketPool: pool
        )
        let credentials = chatGPTSubscriptionTestCredentials()
        let turn = await runUsageTurn {
            try await client.sendPrompt(
                sessionID: "usage",
                prompt: "hi",
                attachments: [],
                loadCredentials: { credentials },
                onEvent: onEvent
            )
        }
        await pool.shutdown()
        return turn
    }

    @Test
    func aCompletedChatGPTRoundIsRecordedUnderTheSubscriptionProviderAndTheBareModelID() async {
        let turn = await chatGPTUsageTurn([chatGPTUsageCompleted(Self.chatGPTUsageAnswer, input: 30, completion: 7)])

        #expect(turn.outcome == "Recovered")
        #expect(turn.usage == RecordedUsage(groups: [Self.chatGPTUsageGroup], requests: 1, input: 30, output: 7))
    }

    @Test
    func aChatGPTRoundDiscardedForInvalidToolArgumentsIsCountedAndSoIsItsRetry() async {
        let events = CapturedDirectAgentEvents()
        let turn = await chatGPTUsageTurn([
            chatGPTUsageCompleted(Self.chatGPTUsageInvalidCall, input: 10, completion: 4),
            chatGPTUsageCompleted(Self.chatGPTUsageAnswer, input: 20, completion: 6)
        ]) { events.append($0) }

        #expect(events.diagnostics().contains { $0.contains("Invalid tool arguments received") })
        #expect(turn.outcome == "Recovered")
        #expect(turn.usage == RecordedUsage(groups: [Self.chatGPTUsageGroup], requests: 2, input: 30, output: 10))
    }

    @Test(.timeLimit(.minutes(1)))
    func aChatGPTRoundCancelledAfterItsResponseCompletedIsCounted() async {
        // The completed response is the last frame, so the cancellation lands
        // while it is processed and the stream still ends normally.
        let turn = await chatGPTUsageTurn([chatGPTUsageCompleted(Self.chatGPTUsageAnswer, input: 15, completion: 3)]) { event in
            if case .content = event { withUnsafeCurrentTask { $0?.cancel() } }
        }

        #expect(turn.outcome == "CancellationError")
        #expect(turn.usage == RecordedUsage(groups: [Self.chatGPTUsageGroup], requests: 1, input: 15, output: 3))
    }

    @Test
    func aChatGPTStreamThatFailedBeforeCompletingIsNotCounted() async {
        // Every connection delivers a partial answer and drops, whatever the retries.
        let partial: ChatGPTUsageFrames = [
            .success(.text(#"{"type":"response.output_text.delta","delta":"partial"}"#)),
            .failure(RemoteTransportError.closed)
        ]

        let turn = await chatGPTUsageTurn(Array(repeating: partial, count: 8))

        #expect(turn.outcome == "ReplayUnsafeStreamFailure")
        #expect(turn.usage == RecordedUsage())
    }
}
