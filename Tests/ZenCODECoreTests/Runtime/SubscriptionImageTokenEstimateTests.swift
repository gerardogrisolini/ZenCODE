//
//  SubscriptionImageTokenEstimateTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 18/12/26.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODERuntime

struct SubscriptionImageTokenEstimateTests {
    private typealias Support = SubscriptionCompactionSupport

    @Test func screenshotDoesNotTriggerPreflightCompaction() {
        // About 1 MB of base64, including slashes.
        let url = "data:image/png;base64," + Data(repeating: 0xff, count: 750_000).base64EncodedString()
        let history: [[String: Any]] = [
            ["role": "system", "content": "You are a coding assistant."],
            ["role": "user", "content": [
                ["type": "text", "text": "What is wrong?"],
                ["type": "image_url", "image_url": ["url": url]]
            ] as [[String: Any]]],
            ["role": "assistant", "content": "The button is off center."],
            ["role": "user", "content": "How do I fix it?"],
            ["role": "assistant", "content": "Center it with a constraint."],
            ["role": "user", "content": "And the color?"]
        ]
        let descriptors = AnthropicRequestFixtures.descriptors
        let catalog = RemoteToolWireCatalog.cached(descriptors: descriptors)
        let parts = AnthropicRequestFixtures.requestParts(history: history)
        let encoded = AnthropicSubscriptionRequestBuilder.encodedMessagesRequest(
            body: parts.base, system: parts.system, messages: parts.messages, tools: parts.tools
        )
        let anthropic = AnthropicSubscriptionGenerationClient.requestEstimate(
            estimatedContextTokens: encoded.estimatedContextTokens,
            toolSet: AnthropicSubscriptionGenerationClient.toolSet(for: descriptors, catalog: catalog)
        )
        let payload = ChatGPTSubscriptionRequestBuilder.requestInputPayload(
            from: catalog.wireMessages(from: history), continuation: nil
        )
        let chatGPT = ChatGPTSubscriptionGenerationClient.requestEstimate(
            instructions: payload.instructions ?? "", fullHistoryInput: payload.input,
            toolPayloads: catalog.responsesToolPayloads
        )
        for (provider, estimate) in [("Anthropic", anthropic), ("ChatGPT", chatGPT)] {
            #expect((4_800..<10_000).contains(estimate.conversationTokens), "\(provider)")
            let overhead = Support.requestOverhead(estimate: estimate, messages: history)
            #expect(overhead.conversationInflationFactor < 1.5, "\(provider)")
            let outcome = Support.preflightCompaction(
                history, estimate: estimate, maxTokens: 200_000, maxOutputTokens: 32_000, reserveTokenCount: 0
            )
            guard case .notNeeded = outcome else {
                Issue.record("Unexpected preflight for \(provider)")
                continue
            }
        }
    }

    @Test func onlyImageContentCountsAsMedia() throws {
        let data = "//8="
        let image: [String: Any] = ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": data]]
        let call: [String: Any] = ["type": "tool_use", "id": "1", "name": "demo", "input": ["example": image]]
        let result: [String: Any] = ["type": "tool_result", "tool_use_id": "1", "content": [image]]
        let messages: [[String: Any]] = [
            ["role": "user", "content": [image]],
            ["role": "assistant", "content": [call]],
            ["role": "user", "content": [result]]
        ]
        let encoded = AnthropicSubscriptionRequestBuilder.encodedMessagesRequest(
            body: [:], system: [], messages: messages, tools: [["input_schema": ["example": image]]]
        )
        let bytes = try #require(encoded.estimatedContextByteCount)
        let textBytes = bytes - 2 * (data.utf8.count + 2)
        #expect(encoded.estimatedContextTokens == (textBytes + 3) / 4 + 2 * 4_800)

        let url = "data:image/png;base64," + data
        let item = ["type": "input_image", "image_url": url]
        let input: [[String: Any]] = [["type": "message", "role": "user", "content": [item]]]
        let tools: [[String: Any]] = [["parameters": ["example": item]]]
        let size = try JSONValue(jsonObject: ["input": input, "tools": tools])
            .jsonData(outputFormatting: [.withoutEscapingSlashes]).count
        let estimate = ChatGPTSubscriptionRequestBuilder.estimatedContextTokenCount(
            instructions: nil, input: input, toolPayloads: tools
        )
        #expect(estimate == (size - url.utf8.count - 2 + 3) / 4 + 4_800)
    }

    @Test func conversationsWithoutImagesKeepTheLegacyEstimates() {
        let history = Self.removingImages(from: AnthropicRequestFixtures.remoteHistory(turns: 12))
        let parts = AnthropicRequestFixtures.requestParts(history: history)
        let encoded = AnthropicSubscriptionRequestBuilder.encodedMessagesRequest(
            body: parts.base, system: parts.system, messages: parts.messages, tools: parts.tools
        )
        let legacy = LegacyAnthropicRequestPipeline.estimatedContextTokenCount(
            system: parts.system, messages: parts.messages, tools: parts.tools
        )
        #expect(encoded.estimatedContextTokens == legacy)
        let catalog = RemoteToolWireCatalog.cached(descriptors: AnthropicRequestFixtures.descriptors)
        let input = ChatGPTSubscriptionRequestBuilder.requestInputPayload(
            from: catalog.wireMessages(from: history), continuation: nil
        ).input
        let tools = catalog.responsesToolPayloads
        let expected = LegacyAnthropicRequestPipeline.serializedPayloadTokenEstimate(
            ["instructions": "Instructions", "input": input, "tools": tools]
        )
        #expect(ChatGPTSubscriptionRequestBuilder.estimatedContextTokenCount(
            instructions: "Instructions", input: input, toolPayloads: tools
        ) == expected)
    }

    @Test func sharedEstimatorChargesTheFixedImageCost() {
        func cost(_ attachments: [AgentRuntimeAttachment]) -> Int {
            AgentConversationCompactionSupport.estimatedCharacterCount(for: [
                AgentRuntimeMessage(role: .user, content: "Look at this.", attachments: attachments)
            ])
        }
        let text = cost([])
        #expect(text == "user".count + 12 + "Look at this.".count)
        for size in [3, 750_000] {
            let image = AgentRuntimeAttachment(kind: .image, data: Data(repeating: 0xab, count: size),
                                               contentType: "image/png", originalFilename: "screenshot.png")
            #expect(cost([image]) - text == 4_800 * 4 + "screenshot.png".count)
        }
        let video = AgentRuntimeAttachment(kind: .video, data: Data([1]), contentType: "video/mp4", originalFilename: "clip.mp4")
        #expect(cost([video]) - text == 1_024 + "clip.mp4".count)
    }

    static func removingImages(from messages: [[String: Any]]) -> [[String: Any]] {
        messages.map { message in
            guard let items = message["content"] as? [[String: Any]] else { return message }
            var stripped = message
            stripped["content"] = items.filter { ($0["type"] as? String) != "image_url" }
            return stripped
        }
    }
}
