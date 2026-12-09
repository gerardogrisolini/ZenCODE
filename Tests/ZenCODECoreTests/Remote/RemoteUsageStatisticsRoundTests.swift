//
//  RemoteUsageStatisticsRoundTests.swift
//  ZenCODECoreTests
//
//  Which rounds of `RemoteGenerationClient.sendPrompt` count in the usage
//  statistics: every stream that ended with its usage, even when the round is
//  then retried or cancelled; never an interrupted one.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

/// What a recorder holds, summed over its groups (a run across midnight splits
/// them by day). A group is "providerID|providerName|modelID".
struct RecordedUsage: Equatable {
    var groups: Set<String> = []
    var requests = 0, input = 0, output = 0
}

/// Runs one turn with a recorder of its own as `UsageStatisticsRecorder.current`
/// and returns what it recorded, with the reply text or the type of the error
/// that ended the turn.
func runUsageTurn(
    _ turn: @escaping @Sendable () async throws -> DirectAgentResponse
) async -> (usage: RecordedUsage, outcome: String) {
    let recorder = UsageStatisticsRecorder(
        directory: { FileManager.default.temporaryDirectory.appendingPathComponent("zencode-usage-\(UUID().uuidString)") },
        isEnabled: true
    )
    let result = await UsageStatisticsRecorder.$current.withValue(recorder) { await Task { try await turn() }.result }
    var usage = RecordedUsage()
    for (key, entry) in recorder.pendingSnapshot() {
        usage.groups.insert("\(key.providerID)|\(entry.providerName)|\(key.modelID)")
        usage.requests += entry.totals.requests
        usage.input += entry.totals.inputTokens
        usage.output += entry.totals.outputTokens
    }
    switch result {
    case let .success(response): return (usage, response.text)
    case let .failure(error): return (usage, "\(type(of: error))")
    }
}

/// The three API formats of `RemoteGenerationClient`, with the streams each one
/// ends: a tool call (`Arguments`) or the final answer "Recovered".
enum UsageRoundWire: String, CaseIterable, CustomTestStringConvertible {
    case chatCompletions, responses, anthropicMessages

    enum Arguments: String { case valid = #"{\"path\":\"/tmp/none\"}"#, invalid = #"{\"path\":"# }

    var testDescription: String { rawValue }

    var provider: AgentRemoteProvider {
        guard self == .anthropicMessages else {
            return AgentRemoteProvider(
                name: "Unit Test",
                baseURL: "https://unit.test/v1",
                modelID: "unit-model",
                chatEndpoint: self == .responses ? .responses : .chatCompletions
            )
        }
        return AgentRemoteProvider(
            name: "Anthropic API",
            baseURL: "https://api.anthropic.com/v1",
            modelID: "unit-model",
            chatEndpoint: .chatCompletions,
            providerProfileID: .anthropic,
            protocolProfileID: .anthropicMessages,
            authPolicy: .apiKeyRequired
        )
    }

    var group: String { "\(provider.id)|\(provider.displayTitle)|\(provider.modelID)" }

    func round(_ arguments: Arguments?, input: Int, output: Int) -> Data {
        let tool = "zencode_test_missing_tool"
        let events: [String]
        switch (self, arguments?.rawValue) {
        case let (.chatCompletions, call):
            let delta = call.map {
                #"{"tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"\#(tool)","arguments":"\#($0)"}}]}"#
            } ?? #"{"content":"Recovered"}"#
            events = [
                #"{"choices":[{"delta":\#(delta),"finish_reason":"\#(call == nil ? "stop" : "tool_calls")"}],"usage":{"prompt_tokens":\#(input),"completion_tokens":\#(output),"total_tokens":\#(input + output)}}"#,
                "[DONE]"
            ]
        case let (.responses, call):
            events = [
                call.map { #"{"type":"response.output_item.added","output_index":0,"item":{"id":"fc_1","type":"function_call","call_id":"call_1","name":"\#(tool)","arguments":"\#($0)"}}"# }
                    ?? #"{"type":"response.output_text.delta","delta":"Recovered"}"#,
                #"{"type":"response.completed","response":{"usage":{"input_tokens":\#(input),"output_tokens":\#(output)},"output":[]}}"#
            ]
        case let (.anthropicMessages, call):
            events = [#"{"type":"message_start","message":{"usage":{"input_tokens":\#(input),"output_tokens":0}}}"#]
                + (call.map {
                    [
                        #"{"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"toolu_1","name":"\#(tool)","input":{}}}"#,
                        #"{"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"\#($0)"}}"#
                    ]
                } ?? [#"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":"Recovered"}}"#])
                + [
                    #"{"type":"content_block_stop","index":0}"#,
                    #"{"type":"message_delta","delta":{"stop_reason":"\#(call == nil ? "end_turn" : "tool_use")"},"usage":{"output_tokens":\#(output)}}"#,
                    #"{"type":"message_stop"}"#
                ]
        }
        return Data(events.map { "data: \($0)\n\n" }.joined().utf8)
    }
}

extension RemoteSessionSnapshotTests {
    private func usageRoundsTurn(
        _ fixture: RemoteNIOStreamingFixture,
        wire: UsageRoundWire = .chatCompletions,
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void = { _ in }
    ) async -> (usage: RecordedUsage, outcome: String) {
        let client = RemoteGenerationClient(
            configuration: remoteStreamingConfiguration(),
            provider: wire.provider,
            apiKey: "test-key",
            transport: fixture.transport,
            streamEndpointBaseURLOverride: fixture.baseURL
        )
        return await runUsageTurn {
            try await client.sendPrompt(sessionID: "usage", prompt: "hi", attachments: [], onEvent: onEvent)
        }
    }

    @Test(arguments: UsageRoundWire.allCases)
    func aRoundDiscardedForInvalidToolArgumentsIsCountedAndSoIsItsRetry(wire: UsageRoundWire) async throws {
        let answer = wire.round(nil, input: 20, output: 6)
        let fixture = try await RemoteNIOStreamingFixture.start(
            responseBody: answer,
            responseSequence: [wire.round(.invalid, input: 10, output: 4), answer]
        )
        defer { fixture.beginShutdown() }
        let events = CapturedDirectAgentEvents()

        let turn = await usageRoundsTurn(fixture, wire: wire) { events.append($0) }

        #expect(events.diagnostics().contains { $0.contains("Invalid tool arguments received") })
        #expect(turn.outcome == "Recovered")
        #expect(turn.usage == RecordedUsage(groups: [wire.group], requests: 2, input: 30, output: 10))
    }

    @Test
    func aTurnWithToolRoundsRecordsEveryRoundOnceWithItsProviderModelAndTokens() async throws {
        let wire = UsageRoundWire.chatCompletions
        let rounds = [
            wire.round(.valid, input: 10, output: 2),
            wire.round(.valid, input: 12, output: 2),
            wire.round(nil, input: 30, output: 5)
        ]
        let fixture = try await RemoteNIOStreamingFixture.start(responseBody: rounds[2], responseSequence: rounds)
        defer { fixture.beginShutdown() }

        let turn = await usageRoundsTurn(fixture, wire: wire)

        #expect(turn.outcome == "Recovered")
        #expect(turn.usage == RecordedUsage(groups: [wire.group], requests: 3, input: 52, output: 9))
    }

    @Test(.timeLimit(.minutes(1)))
    func aRoundCancelledAfterItsStreamEndedIsCounted() async throws {
        // The "<" may open a closing marker, so the parser holds it back until
        // the stream has ended: cancelling on it lands after the whole response.
        let body = #"data: {"choices":[{"delta":{"content":"Final <"},"finish_reason":"stop"}],"usage":{"prompt_tokens":15,"completion_tokens":3,"total_tokens":18}}"#
        let fixture = try await RemoteNIOStreamingFixture.start(responseBody: Data("\(body)\n\ndata: [DONE]\n\n".utf8))
        defer { fixture.beginShutdown() }

        let turn = await usageRoundsTurn(fixture) { event in
            if case .content("<") = event { withUnsafeCurrentTask { $0?.cancel() } }
        }

        #expect(turn.outcome == "CancellationError")
        #expect(turn.usage == RecordedUsage(groups: [UsageRoundWire.chatCompletions.group], requests: 1, input: 15, output: 3))
    }

    @Test(.timeLimit(.minutes(1)))
    func aStreamInterruptedMidwayIsNotCounted() async throws {
        let body = #"data: {"choices":[{"delta":{"content":"partial"},"finish_reason":null}],"usage":{"prompt_tokens":9,"completion_tokens":1,"total_tokens":10}}"#
        let fixture = try await RemoteNIOStreamingFixture.start(
            responseBody: Data("\(body)\n\n".utf8),
            holdTruncatedResponseOpen: true
        )
        defer { fixture.beginShutdown() }

        let turn = await usageRoundsTurn(fixture) { event in
            if case .content = event { fixture.closeStreamingConnections() }
        }

        #expect(turn.outcome == "RemoteTransportError")
        #expect(turn.usage == RecordedUsage())
    }
}
