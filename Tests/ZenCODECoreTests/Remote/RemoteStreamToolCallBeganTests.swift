//
//  RemoteStreamToolCallBeganTests.swift
//  ZenCODE
//
//  The `callBegan` preview of the remote stream accumulators: the signal that
//  the text before a tool call is complete while its arguments still stream.
//

import Synchronization
import Testing
@testable import ZenCODERuntime

struct RemoteStreamToolCallBeganTests {
    @Test func theCallIsAnnouncedOnceAfterTheTextAndBeforeItsArguments() async throws {
        // Anthropic Messages: the `tool_use` block starts the call.
        let anthropicEvents = EventLog()
        var anthropic = AnthropicMessagesStreamAccumulator()
        let start: [[String: Any]] = [
            ["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]],
            ["type": "content_block_delta", "index": 0,
             "delta": ["type": "text_delta", "text": "I read `foo.swift`."]],
            ["type": "content_block_stop", "index": 0],
            ["type": "content_block_start", "index": 1,
             "content_block": ["type": "tool_use", "id": "toolu_1", "name": "local.read"]]
        ]
        for object in start {
            try await anthropic.ingest(object, onEvent: anthropicEvents.record)
        }
        // Not a byte of the arguments has arrived yet.
        #expect(anthropicEvents.lines == ["content I read `foo.swift`.", "callBegan"])
        let end: [[String: Any]] = [
            ["type": "content_block_delta", "index": 1,
             "delta": ["type": "input_json_delta", "partial_json": #"{"path":"foo.swift"}"#]],
            ["type": "content_block_stop", "index": 1],
            ["type": "message_stop"]
        ]
        for object in end {
            try await anthropic.ingest(object, onEvent: anthropicEvents.record)
        }
        #expect(anthropicEvents.lines == ["content I read `foo.swift`.", "callBegan"])

        // OpenAI-compatible: the first delta of a call starts it; an empty
        // `tool_calls` array does not.
        let remoteEvents = EventLog()
        var remote = RemoteStreamAccumulator()
        try await remote.ingest(.content("I read "), onEvent: remoteEvents.record)
        try await remote.ingest(.toolCallDelta([]), onEvent: remoteEvents.record)
        try await remote.ingest(.content("`foo.swift`."), onEvent: remoteEvents.record)
        try await remote.ingest(
            .toolCallDelta([["index": 0, "id": "call_1", "function": ["name": "local.read"]]]),
            onEvent: remoteEvents.record
        )
        #expect(remoteEvents.lines == ["content I read ", "content `foo.swift`.", "callBegan"])
        try await remote.ingest(
            .toolCallDelta([["index": 0, "function": ["arguments": #"{"path":"foo.swift"}"#]]]),
            onEvent: remoteEvents.record
        )
        #expect(remoteEvents.lines == ["content I read ", "content `foo.swift`.", "callBegan"])
    }
}

private final class EventLog: Sendable {
    private let entries = Mutex<[String]>([])

    var lines: [String] {
        entries.withLock { $0 }
    }

    var record: @Sendable (DirectAgentEvent) async -> Void {
        { [self] event in
            let line = switch event {
            case let .content(text): "content \(text)"
            case .toolCallPreview(.callBegan): "callBegan"
            default: "unexpected \(event)"
            }
            entries.withLock { $0.append(line) }
        }
    }
}
