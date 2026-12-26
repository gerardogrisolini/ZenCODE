//
//  AnthropicMessagesCacheBreakpointTests.swift
//  ZenCODE
//

import Testing
import ToolCore
@testable import ZenCODERuntime

/// The cache breakpoints of a request to the Anthropic API with a key.
struct AnthropicMessagesCacheBreakpointTests {
    /// The API looks for an earlier cache entry at most 20 blocks back, so the
    /// second request marks the end of the first one too: its round adds 24.
    @Test
    func aRoundOfManyToolCallsStillReadsThePreviousRequest() throws {
        let opening: [[String: Any]] = [
            ["role": "system", "content": "You are a coding agent."],
            ["role": "user", "content": "Read the files."]
        ]
        let callIDs = (0..<12).map { "toolu_\($0)" }
        let calls: [[String: Any]] = callIDs.map {
            ["id": $0, "type": "function", "function": ["name": "read", "arguments": #"{"path":"a","limit":1}"#]]
        }
        let results: [[String: Any]] = callIDs.map {
            ["role": "tool", "tool_call_id": $0, "content": "content"]
        }
        let round: [[String: Any]] = [["role": "assistant", "content": "", "tool_calls": calls]] + results

        let first = try request(opening)
        let second = try request(opening + round, screenAttachment: .notice("The screen is shared."))

        for body in [first, second] {
            let system = try #require(body["system"]?.arrayValue)
            #expect(system == [.object([
                "type": .string("text"),
                "text": .string("You are a coding agent."),
                "cache_control": .object(["type": .string("ephemeral")])
            ])])
        }
        #expect(try breakpoints(of: first) == [[0, 0]])
        // The end of the first request and the last result, not the screen note after it.
        #expect(try breakpoints(of: second) == [[0, 0], [2, 11]])
        #expect(try blocks(of: second)[2].count == 13)
        // An entry is read only when everything before it is the same.
        #expect(first["tools"] == second["tools"])
        #expect(try blocks(of: second)[0] == blocks(of: first)[0])
    }

    private func request(
        _ messages: [[String: Any]],
        screenAttachment: RemoteScreenAttachment? = nil
    ) throws -> [String: JSONValue] {
        let body = try RemoteGenerationClient.anthropicMessagesRequestBody(
            modelID: "claude-opus-5-6",
            messages: messages,
            toolCatalog: .cached(descriptors: DirectToolCatalog.baseDescriptors),
            maxTokens: 1_024,
            thinkingSelection: nil,
            screenAttachment: screenAttachment
        )
        return try #require(JSONValue(jsonObject: body).objectValue)
    }

    private func blocks(of body: [String: JSONValue]) throws -> [[JSONValue]] {
        try #require(body["messages"]?.arrayValue).map {
            try #require($0.objectValue?["content"]?.arrayValue)
        }
    }

    /// `[message, block]` of every marked block of the conversation.
    private func breakpoints(of body: [String: JSONValue]) throws -> [[Int]] {
        try blocks(of: body).enumerated().flatMap { message, blocks in
            blocks.indices
                .filter { blocks[$0].objectValue?["cache_control"] != nil }
                .map { [message, $0] }
        }
    }
}
