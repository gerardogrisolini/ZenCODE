//
//  SubscriptionImageTokenEstimateTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 18/12/26.
//
//  An inline image costs the provider a bounded number of tokens, whatever
//  the size of its base64. The serialized-payload estimates of the
//  subscription clients used to charge the base64 at four bytes per token, so
//  one screenshot made a short conversation look hundreds of times larger
//  than the shared estimator said, and the preflight compacted it.
//

import Foundation
import Testing
@testable import ZenCODERuntime

enum InlineImageFixtures {
    static let contextWindowTokens = 200_000
    static let maxOutputTokens = 32_000

    /// `byteCount` bytes of a deterministic pseudo-random pattern as a PNG
    /// data URL: the base64 holds `/` and `+`, which the JSON encoder could
    /// escape.
    static func pngDataURL(byteCount: Int, seed: UInt64 = 0x9E37_79B9_7F4A_7C15) -> String {
        var state = seed
        let bytes = (0..<byteCount).map { _ -> UInt8 in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return UInt8(truncatingIfNeeded: state >> 56)
        }
        return "data:image/png;base64," + Data(bytes).base64EncodedString()
    }

    /// About 1 MB of base64: a full-screen screenshot.
    static let screenshotDataURL = pngDataURL(byteCount: 750_000)

    /// A short conversation (five messages after the system prompt) whose
    /// first prompt carries `imageDataURL`, or no image at all.
    static func shortConversation(imageDataURL: String?) -> [[String: Any]] {
        var firstPrompt: [[String: Any]] = [
            ["type": "text", "text": "What is wrong in this screenshot?"]
        ]
        if let imageDataURL {
            firstPrompt.append(["type": "image_url", "image_url": ["url": imageDataURL]])
        }
        return [
            ["role": "system", "content": "You are a coding assistant."],
            ["role": "user", "content": firstPrompt],
            ["role": "assistant", "content": "The button is a few pixels off its column."],
            ["role": "user", "content": "How do I fix it?"],
            ["role": "assistant", "content": "Center it with an alignment constraint."],
            ["role": "user", "content": "Thanks. And the color?"]
        ]
    }

    /// The Anthropic subscription request estimate of `history`, as the
    /// client computes it before sending the request.
    static func anthropicEstimate(
        history: [[String: Any]]
    ) -> SubscriptionCompactionSupport.RequestEstimate {
        let parts = AnthropicRequestFixtures.requestParts(history: history)
        let encoded = AnthropicSubscriptionRequestBuilder.encodedMessagesRequest(
            body: parts.base,
            system: parts.system,
            messages: parts.messages,
            tools: parts.tools
        )
        let toolSet = AnthropicSubscriptionGenerationClient.toolSet(
            for: AnthropicRequestFixtures.descriptors,
            catalog: RemoteToolWireCatalog.cached(descriptors: AnthropicRequestFixtures.descriptors)
        )
        return AnthropicSubscriptionGenerationClient.requestEstimate(
            estimatedContextTokens: encoded.estimatedContextTokens,
            toolSet: toolSet
        )
    }

    /// The ChatGPT subscription request estimate of `history`, as the client
    /// computes it before sending the request.
    static func chatGPTEstimate(
        history: [[String: Any]]
    ) -> SubscriptionCompactionSupport.RequestEstimate {
        let catalog = RemoteToolWireCatalog.cached(descriptors: AnthropicRequestFixtures.descriptors)
        let payload = ChatGPTSubscriptionRequestBuilder.requestInputPayload(
            from: catalog.wireMessages(from: history),
            continuation: nil
        )
        return ChatGPTSubscriptionGenerationClient.requestEstimate(
            instructions: payload.instructions ?? "You are a helpful coding assistant.",
            fullHistoryInput: payload.input,
            toolPayloads: catalog.responsesToolPayloads
        )
    }

    static func isNotNeeded(_ outcome: SubscriptionCompactionSupport.PreflightOutcome) -> Bool {
        if case .notNeeded = outcome {
            return true
        }
        return false
    }

    static func describe(_ outcome: SubscriptionCompactionSupport.PreflightOutcome) -> String {
        switch outcome {
        case .notNeeded:
            return "notNeeded"
        case let .unsatisfiableBudget(window, output, overhead):
            return "unsatisfiableBudget(\(window), \(output), \(overhead))"
        case let .compacted(result):
            return "compacted(\(result.originalEstimatedTokenCount) -> \(result.estimatedTokenCount) tokens)"
        }
    }
}

struct SubscriptionImageTokenEstimateTests {
    typealias Fixtures = InlineImageFixtures

    enum Provider: String, CaseIterable, Sendable {
        case anthropic
        case chatGPT

        func estimate(history: [[String: Any]]) -> SubscriptionCompactionSupport.RequestEstimate {
            switch self {
            case .anthropic: Fixtures.anthropicEstimate(history: history)
            case .chatGPT: Fixtures.chatGPTEstimate(history: history)
            }
        }
    }

    /// A screenshot attached to a short conversation must not make the
    /// preflight compact it, and the provider estimate must stay close to the
    /// shared one.
    @Test(arguments: Provider.allCases)
    func screenshotDoesNotTriggerPreflightCompaction(_ provider: Provider) {
        let history = Fixtures.shortConversation(imageDataURL: Fixtures.screenshotDataURL)
        let estimate = provider.estimate(history: history)
        let overhead = SubscriptionCompactionSupport.requestOverhead(
            estimate: estimate,
            messages: history
        )
        let outcome = SubscriptionCompactionSupport.preflightCompaction(
            history,
            estimate: estimate,
            maxTokens: Fixtures.contextWindowTokens,
            maxOutputTokens: Fixtures.maxOutputTokens,
            reserveTokenCount: 0
        )
        let summary = "\(provider.rawValue): estimate \(estimate.totalTokens) tokens "
            + "(static \(estimate.staticOverheadTokens)), inflation factor "
            + "\(overhead.conversationInflationFactor), preflight \(Fixtures.describe(outcome))"

        #expect(Fixtures.isNotNeeded(outcome), Comment(rawValue: summary))
        #expect(overhead.conversationInflationFactor < 1.5, Comment(rawValue: summary))
        #expect(estimate.conversationTokens < 10_000, Comment(rawValue: summary))
    }

    /// Without images both estimates are exactly the legacy ones.
    @Test func conversationsWithoutImagesKeepTheLegacyEstimates() {
        let histories: [[[String: Any]]] = [
            Fixtures.shortConversation(imageDataURL: nil),
            Self.removingImages(from: AnthropicRequestFixtures.remoteHistory(turns: 12))
        ]
        for history in histories {
            let parts = AnthropicRequestFixtures.requestParts(history: history)
            let encoded = AnthropicSubscriptionRequestBuilder.encodedMessagesRequest(
                body: parts.base,
                system: parts.system,
                messages: parts.messages,
                tools: parts.tools
            )
            #expect(
                encoded.estimatedContextTokens == LegacyAnthropicRequestPipeline.estimatedContextTokenCount(
                    system: parts.system,
                    messages: parts.messages,
                    tools: parts.tools
                )
            )

            let catalog = RemoteToolWireCatalog.cached(descriptors: AnthropicRequestFixtures.descriptors)
            let input = ChatGPTSubscriptionRequestBuilder.requestInputPayload(
                from: catalog.wireMessages(from: history),
                continuation: nil
            ).input
            let tools = catalog.responsesToolPayloads
            #expect(
                ChatGPTSubscriptionRequestBuilder.estimatedContextTokenCount(
                    instructions: "Instructions",
                    input: input,
                    toolPayloads: tools
                ) == LegacyAnthropicRequestPipeline.serializedPayloadTokenEstimate(
                    ["instructions": "Instructions", "input": input, "tools": tools]
                )
            )
        }
    }

    /// The shared estimator charges an image `estimatedImageTokenCount` tokens
    /// (four characters each) plus its file name, whatever its data.
    @Test func sharedEstimatorChargesTheFixedImageCost() {
        func message(attachments: [AgentRuntimeAttachment]) -> AgentRuntimeMessage {
            AgentRuntimeMessage(role: .user, content: "Look at this.", attachments: attachments)
        }
        func image(byteCount: Int) -> AgentRuntimeAttachment {
            AgentRuntimeAttachment(
                kind: .image,
                data: Data(repeating: 0xAB, count: byteCount),
                contentType: "image/png",
                originalFilename: "screenshot.png"
            )
        }
        let text = AgentConversationCompactionSupport.estimatedCharacterCount(for: [message(attachments: [])])
        let small = AgentConversationCompactionSupport.estimatedCharacterCount(
            for: [message(attachments: [image(byteCount: 3)])]
        )
        let large = AgentConversationCompactionSupport.estimatedCharacterCount(
            for: [message(attachments: [image(byteCount: 750_000)])]
        )
        #expect(small == large)
        #expect(
            small - text
                == AgentConversationCompactionSupport.estimatedImageTokenCount * 4 + "screenshot.png".count
        )
        // A text message is unchanged: role, framing, and content.
        #expect(text == "user".count + 12 + "Look at this.".count)
        // Videos, which no remote wire inlines, keep their cost.
        let video = AgentConversationCompactionSupport.estimatedCharacterCount(
            for: [
                message(attachments: [
                    AgentRuntimeAttachment(
                        kind: .video,
                        data: Data([1, 2, 3]),
                        contentType: "video/mp4",
                        originalFilename: "clip.mp4"
                    )
                ])
            ]
        )
        #expect(video - text == 1_024 + "clip.mp4".count)
    }

    /// `messages` with every image content item removed.
    static func removingImages(from messages: [[String: Any]]) -> [[String: Any]] {
        messages.map { message in
            guard let items = message["content"] as? [[String: Any]] else {
                return message
            }
            var stripped = message
            stripped["content"] = items.filter { ($0["type"] as? String) != "image_url" }
            return stripped
        }
    }
}
