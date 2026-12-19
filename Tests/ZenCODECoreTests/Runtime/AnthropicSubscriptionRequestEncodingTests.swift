//
//  AnthropicSubscriptionRequestEncodingTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 14/12/26.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODERuntime

/// The request pipeline of the Anthropic subscription client before the body
/// was encoded once, copied verbatim as the golden reference: the estimate
/// sanitized, converted, and serialized `{system?, messages?, tools?}` on its
/// own, and the body was sanitized, converted, and serialized again.
enum LegacyAnthropicRequestPipeline {
    static func sanitizedString(_ string: String) -> String {
        var units: [UInt16] = []
        units.reserveCapacity(string.utf16.count)

        var iterator = string.utf16.makeIterator()
        while let unit = iterator.next() {
            if (0xD800...0xDBFF).contains(unit) {
                guard let next = iterator.next() else {
                    units.append(0xFFFD)
                    break
                }
                if (0xDC00...0xDFFF).contains(next) {
                    units.append(unit)
                    units.append(next)
                } else {
                    units.append(0xFFFD)
                    if (0xD800...0xDFFF).contains(next) {
                        units.append(0xFFFD)
                    } else {
                        units.append(next)
                    }
                }
            } else if (0xDC00...0xDFFF).contains(unit) {
                units.append(0xFFFD)
            } else {
                units.append(unit)
            }
        }

        return String(decoding: units, as: UTF16.self)
    }

    static func sanitizedPayload(_ value: Any?) -> Any {
        guard let value else {
            return JSONValue.null
        }
        if let string = value as? String {
            return sanitizedString(string)
        }
        if let object = value as? [String: Any] {
            var sanitizedObject: [String: Any] = [:]
            for (key, childValue) in object {
                sanitizedObject[sanitizedString(key)] = sanitizedPayload(childValue)
            }
            return sanitizedObject
        }
        if let array = value as? [Any] {
            return array.map { sanitizedPayload($0) }
        }
        if let jsonValue = value as? JSONValue {
            return sanitizedPayload(jsonValue.jsonObject)
        }
        return value
    }

    static func serializedPayloadTokenEstimate(_ payload: [String: Any]) -> Int? {
        guard !payload.isEmpty,
              let data = try? JSONValue(jsonObject: payload).jsonData(
                  outputFormatting: [.withoutEscapingSlashes]
              ),
              !data.isEmpty else {
            return nil
        }
        return max(Int((Double(data.count) / 4.0).rounded(.up)), 1)
    }

    static func estimatedContextPayload(
        system: [[String: Any]],
        messages: [[String: Any]],
        tools: [[String: Any]]
    ) -> [String: Any] {
        var payload: [String: Any] = [:]
        if !system.isEmpty {
            payload["system"] = system
        }
        if !messages.isEmpty {
            payload["messages"] = messages
        }
        if !tools.isEmpty {
            payload["tools"] = tools
        }
        return sanitizedPayload(payload) as? [String: Any] ?? [:]
    }

    static func estimatedContextTokenCount(
        system: [[String: Any]],
        messages: [[String: Any]],
        tools: [[String: Any]]
    ) -> Int? {
        serializedPayloadTokenEstimate(
            estimatedContextPayload(system: system, messages: messages, tools: tools)
        )
    }

    /// The length of the serialization the estimate divides by four.
    static func estimatedContextByteCount(
        system: [[String: Any]],
        messages: [[String: Any]],
        tools: [[String: Any]]
    ) -> Int? {
        let payload = estimatedContextPayload(system: system, messages: messages, tools: tools)
        guard !payload.isEmpty else {
            return nil
        }
        return try? JSONValue(jsonObject: payload)
            .jsonData(outputFormatting: [.withoutEscapingSlashes])
            .count
    }

    static func requestBody(
        base: [String: Any],
        system: [[String: Any]],
        messages: [[String: Any]],
        tools: [[String: Any]]
    ) throws -> Data {
        var body = base
        body["messages"] = messages
        body["system"] = system
        if !tools.isEmpty {
            body["tools"] = tools
        }
        return try JSONValue(jsonObject: sanitizedPayload(body)).jsonData(
            outputFormatting: [.withoutEscapingSlashes]
        )
    }
}

/// Remote-format histories and Anthropic request parts built through the
/// client's own payload pipeline.
enum AnthropicRequestFixtures {
    static let descriptors = DirectToolCatalog.baseDescriptors

    static let unicodeText = "Ünïcødé — “virgolette” \"escaped\" \\ back/slash </script> "
        + "\u{0001}\u{001F} tab\t a capo\nriga e\u{301} 👩🏽‍💻🇮🇹 世界 مرحبا \u{200D}\u{FEFF} ﷽"

    static let pngDataURL = "data:image/png;base64,"
        + Data((0..<900).map { UInt8($0 % 251) }).base64EncodedString()

    static var baseBody: [String: Any] {
        [
            "model": "claude-opus-4-1",
            "max_tokens": 32_000,
            "stream": true
        ]
    }

    static var thinkingBody: [String: Any] {
        baseBody.merging([
            "thinking": ["type": "enabled", "budget_tokens": 16_000] as [String: Any]
        ]) { _, new in new }
    }

    static var adaptiveBody: [String: Any] {
        baseBody.merging([
            "thinking": ["type": "adaptive"],
            "output_config": ["effort": "high"],
            "temperature": 0.7
        ]) { _, new in new }
    }

    static func thinkingBlocksJSON(_ text: String, signature: String) -> String {
        JSONValue.array([
            .object([
                "type": .string("thinking"),
                "thinking": .string(text),
                "signature": .string(signature)
            ]),
            .object([
                "type": .string("redacted_thinking"),
                "data": .string("cmVkYWN0ZWQ=\(signature)")
            ])
        ]).compactString(sortedKeys: true)
    }

    /// A chat-completions history with a system prompt, plain and multimodal
    /// prompts, signed thinking, tool calls, and tool results.
    static func remoteHistory(turns: Int, fillerRepeats: Int = 8) -> [[String: Any]] {
        var messages: [[String: Any]] = [
            ["role": "system", "content": "Prompt di sistema. \(unicodeText)"]
        ]
        for turn in 0..<turns {
            let filler = String(repeating: "riga \(turn) – dati ", count: fillerRepeats)
            if turn % 4 == 1 {
                messages.append([
                    "role": "user",
                    "content": [
                        ["type": "text", "text": "Guarda l'immagine \(turn) 🖼️ \(filler)"],
                        ["type": "image_url", "image_url": ["url": pngDataURL]]
                    ] as [[String: Any]]
                ])
            } else {
                messages.append([
                    "role": "user",
                    "content": "Domanda \(turn): \(unicodeText) \(filler)"
                ])
            }
            messages.append([
                "role": "assistant",
                "content": "Risposta \(turn) 😀 \(filler)",
                "thinking_blocks": thinkingBlocksJSON(
                    "Ragionamento \(turn) 🤔 \(filler)",
                    signature: "sig-\(turn)"
                ),
                "tool_calls": [
                    [
                        "id": "call_\(turn)",
                        "type": "function",
                        "function": [
                            "name": "local.read",
                            "arguments": "{\"path\":\"/tmp/file-\(turn) è.txt\",\"limit\":\(turn + 1)}"
                        ] as [String: Any]
                    ] as [String: Any]
                ]
            ])
            var toolResult: [String: Any] = [
                "role": "tool",
                "tool_call_id": "call_\(turn)",
                "name": "local.read",
                "content": "Contenuto \(turn): \(unicodeText) \(filler)"
            ]
            if turn % 3 == 2 {
                toolResult["is_error"] = true
            }
            messages.append(toolResult)
        }
        messages.append(["role": "user", "content": "Ultima domanda: \(unicodeText)"])
        return messages
    }

    struct RequestParts {
        let base: [String: Any]
        let system: [[String: Any]]
        let messages: [[String: Any]]
        let tools: [[String: Any]]
    }

    /// The parts `streamAnthropicMessages` builds from `history`.
    static func requestParts(
        history: [[String: Any]],
        base: [String: Any] = baseBody,
        includeTools: Bool = true,
        includeThinkingBlocks: Bool = true
    ) -> RequestParts {
        let catalog = RemoteToolWireCatalog.cached(descriptors: descriptors)
        let payload = AnthropicSubscriptionGenerationClient.anthropicMessagesPayload(
            from: catalog.wireMessages(from: history),
            includeThinkingBlocks: includeThinkingBlocks
        )
        return RequestParts(
            base: base,
            system: AnthropicSubscriptionGenerationClient.subscriptionSystemBlocks(
                userSystemPrompt: payload.system
            ),
            messages: AnthropicSubscriptionGenerationClient.addingCacheControlBreakpoints(
                payload.messages
            ),
            tools: includeTools
                ? AnthropicSubscriptionGenerationClient.toolSet(for: descriptors, catalog: catalog).tools
                : []
        )
    }

    /// Anthropic-format messages written by hand, with values the bridge
    /// meets in practice: nested JSON values, nulls, and every number kind.
    static var handWrittenMessages: [[String: Any]] { [
        [
            "role": "user",
            "content": [
                ["type": "text", "text": "Ciao 👋 \(unicodeText)"],
                [
                    "type": "image",
                    "source": [
                        "type": "base64",
                        "media_type": "image/png",
                        "data": String(pngDataURL.dropFirst("data:image/png;base64,".count))
                    ]
                ] as [String: Any]
            ] as [[String: Any]]
        ],
        [
            "role": "assistant",
            "content": [
                ["type": "thinking", "thinking": "Penso… 🤔", "signature": "abc/def+=="],
                ["type": "redacted_thinking", "data": "ZW5jcnlwdGVk"],
                [
                    "type": "tool_use",
                    "id": "toolu_01",
                    "name": "local_read",
                    "input": JSONValue.object([
                        "path": .string("/tmp/ü.txt"),
                        "limit": .number(20),
                        "ratio": .number(0.125),
                        "flags": .array([.bool(true), .bool(false), .null])
                    ])
                ] as [String: Any]
            ] as [[String: Any]]
        ],
        [
            "role": "user",
            "content": [
                [
                    "type": "tool_result",
                    "tool_use_id": "toolu_01",
                    "is_error": false,
                    "content": [
                        ["type": "text", "text": "riga 1\nriga 2\t\"x\" \\ / 世界"]
                    ],
                    "cache_control": ["type": "ephemeral", "ttl": "1h"]
                ] as [String: Any]
            ] as [[String: Any]]
        ],
        [
            "role": "assistant",
            "content": [
                [
                    "type": "text",
                    "text": "Numeri",
                    "extra": [
                        "int": 42,
                        "int64": Int64(9_007_199_254_740_993),
                        "double": 1e-7,
                        "float": Float(0.1),
                        "negative": -3,
                        "null": NSNull(),
                        "empty_object": [String: Any](),
                        "empty_array": [Any]()
                    ] as [String: Any]
                ] as [String: Any]
            ] as [[String: Any]]
        ]
    ] }

    static var handWrittenTools: [[String: Any]] { [
        [
            "name": "local_read",
            "description": "Legge un file — \(unicodeText)",
            "input_schema": [
                "type": "object",
                "properties": ["path": ["type": "string"]],
                "required": ["path"]
            ] as [String: Any]
        ]
    ] }
}

struct AnthropicSubscriptionRequestEncodingTests {
    enum GoldenCase: String, CaseIterable, Sendable {
        case emptySystemAndTools
        case emptyTools
        case emptyMessages
        case onlyTools
        case allEmpty
        case thinkingImagesAndTools
        case withoutThinkingReplay
        case unicodeAdaptiveThinking
        case handWrittenBlocks
        case largeHistory
        /// An empty base: the body is exactly `{messages, system, tools}`, so no
        /// field lies outside the estimate (`unestimatedFields.isEmpty`).
        case bareBody
        /// A base that already carries `tools` while the tool list is empty: the
        /// body keeps the base's tools, which the estimate leaves out.
        case baseCarryingTools

        var parts: AnthropicRequestFixtures.RequestParts {
            typealias Fixtures = AnthropicRequestFixtures
            switch self {
            case .emptySystemAndTools:
                let parts = Fixtures.requestParts(history: Fixtures.remoteHistory(turns: 3))
                return .init(base: parts.base, system: [], messages: parts.messages, tools: [])
            case .emptyTools:
                return Fixtures.requestParts(
                    history: Fixtures.remoteHistory(turns: 3),
                    base: Fixtures.thinkingBody,
                    includeTools: false
                )
            case .emptyMessages:
                return Fixtures.requestParts(history: [])
            case .onlyTools:
                let parts = Fixtures.requestParts(history: [])
                return .init(base: parts.base, system: [], messages: [], tools: parts.tools)
            case .allEmpty:
                return .init(base: Fixtures.baseBody, system: [], messages: [], tools: [])
            case .thinkingImagesAndTools:
                return Fixtures.requestParts(
                    history: Fixtures.remoteHistory(turns: 9),
                    base: Fixtures.thinkingBody
                )
            case .withoutThinkingReplay:
                return Fixtures.requestParts(
                    history: Fixtures.remoteHistory(turns: 5),
                    includeThinkingBlocks: false
                )
            case .unicodeAdaptiveThinking:
                return Fixtures.requestParts(
                    history: Fixtures.remoteHistory(turns: 4, fillerRepeats: 40),
                    base: Fixtures.adaptiveBody
                )
            case .handWrittenBlocks:
                return .init(
                    base: Fixtures.adaptiveBody,
                    system: AnthropicSubscriptionGenerationClient.subscriptionSystemBlocks(
                        userSystemPrompt: Fixtures.unicodeText
                    ),
                    messages: Fixtures.handWrittenMessages,
                    tools: Fixtures.handWrittenTools
                )
            case .largeHistory:
                // About 1.3 MB of body.
                return Fixtures.requestParts(
                    history: Fixtures.remoteHistory(turns: 260, fillerRepeats: 60),
                    base: Fixtures.thinkingBody
                )
            case .bareBody:
                return Fixtures.requestParts(
                    history: Fixtures.remoteHistory(turns: 3),
                    base: [:]
                )
            case .baseCarryingTools:
                return Fixtures.requestParts(
                    history: Fixtures.remoteHistory(turns: 3),
                    base: Fixtures.baseBody.merging(["tools": Fixtures.handWrittenTools]) { _, new in new },
                    includeTools: false
                )
            }
        }
    }

    @Test(arguments: GoldenCase.allCases)
    func bodyAndEstimateMatchTheLegacyPipelineByteForByte(_ golden: GoldenCase) throws {
        let parts = golden.parts
        let encoded = AnthropicSubscriptionRequestBuilder.encodedMessagesRequest(
            body: parts.base,
            system: parts.system,
            messages: parts.messages,
            tools: parts.tools
        )
        let legacyBody = try LegacyAnthropicRequestPipeline.requestBody(
            base: parts.base,
            system: parts.system,
            messages: parts.messages,
            tools: parts.tools
        )
        let legacyByteCount = LegacyAnthropicRequestPipeline.estimatedContextByteCount(
            system: parts.system,
            messages: parts.messages,
            tools: parts.tools
        )
        let legacyEstimate = LegacyAnthropicRequestPipeline.estimatedContextTokenCount(
            system: parts.system,
            messages: parts.messages,
            tools: parts.tools
        )
        // An inline image is a base64 block in the serialized legacy body. The
        // estimate charges it its fixed cost instead of its base64, so it
        // equals the legacy one only for the goldens without inline images.
        let hasInlineImages = String(decoding: legacyBody, as: UTF8.self).contains("\"base64\"")

        #expect(try encoded.body.get() == legacyBody)
        #expect(encoded.estimatedContextByteCount == legacyByteCount)
        if !hasInlineImages {
            #expect(encoded.estimatedContextTokens == legacyEstimate)
        }
        // The public estimator, which now takes the sanitizer's identity path,
        // still gives that value too.
        #expect(
            AnthropicSubscriptionRequestBuilder.estimatedContextTokenCount(
                system: parts.system,
                messages: parts.messages,
                tools: parts.tools
            ) == encoded.estimatedContextTokens
        )

        // The request estimate built on it, with the static overhead of the
        // same tool set measured both ways.
        let newToolSet = AnthropicSubscriptionGenerationClient.ToolSet(
            tools: parts.tools,
            staticOverheadTokens: AnthropicSubscriptionRequestBuilder.estimatedContextTokenCount(
                system: AnthropicSubscriptionGenerationClient.subscriptionSystemBlocks(userSystemPrompt: nil),
                messages: [],
                tools: parts.tools
            )
        )
        let legacyToolSet = AnthropicSubscriptionGenerationClient.ToolSet(
            tools: parts.tools,
            staticOverheadTokens: LegacyAnthropicRequestPipeline.estimatedContextTokenCount(
                system: AnthropicSubscriptionGenerationClient.subscriptionSystemBlocks(userSystemPrompt: nil),
                messages: [],
                tools: parts.tools
            )
        )
        #expect(newToolSet.staticOverheadTokens == legacyToolSet.staticOverheadTokens)
        if !hasInlineImages {
            #expect(
                AnthropicSubscriptionGenerationClient.requestEstimate(
                    estimatedContextTokens: encoded.estimatedContextTokens,
                    toolSet: newToolSet
                ) == AnthropicSubscriptionGenerationClient.requestEstimate(
                    estimatedContextTokens: legacyEstimate,
                    toolSet: legacyToolSet
                )
            )
        }

        switch golden {
        case .allEmpty:
            #expect(encoded.estimatedContextTokens == nil)
        case .thinkingImagesAndTools, .handWrittenBlocks:
            // Histories with inline images, charged their fixed cost.
            #expect(hasInlineImages)
            #expect(encoded.estimatedContextTokens != nil)
        case .largeHistory:
            #expect(legacyBody.count > 1_000_000)
        case .bareBody:
            // Nothing lies outside the estimate: it measures the whole body.
            #expect(parts.base.isEmpty)
            #expect(encoded.estimatedContextByteCount == legacyBody.count)
            #expect(encoded.estimatedContextTokens != nil)
        case .baseCarryingTools:
            // The body keeps the base's tools; the estimate leaves them out.
            #expect(parts.tools.isEmpty)
            let object = try #require(JSONSerialization.jsonObject(with: legacyBody) as? [String: Any])
            #expect(object["tools"] != nil)
            let byteCount = try #require(encoded.estimatedContextByteCount)
            #expect(byteCount < legacyBody.count)
            #expect(encoded.estimatedContextTokens != nil)
        default:
            #expect(encoded.estimatedContextTokens != nil)
        }
    }

    // MARK: - Shared screen frame

    static let screenFrame = SwiftFeatureScreenShare.Frame(
        sequence: 12,
        jpeg: Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0xFF, 0xD9]),
        width: 768,
        height: 432,
        capturedAt: Date(timeIntervalSinceReferenceDate: 0)
    )

    /// Without an attachment the bytes sent are the encoded body, which is the
    /// legacy pipeline's, byte for byte.
    @Test(arguments: GoldenCase.allCases)
    func bodySentWithoutScreenAttachmentIsTheEncodedBody(_ golden: GoldenCase) throws {
        let parts = golden.parts
        let encoded = AnthropicSubscriptionRequestBuilder.encodedMessagesRequest(
            body: parts.base,
            system: parts.system,
            messages: parts.messages,
            tools: parts.tools
        )
        let sent = try AnthropicSubscriptionGenerationClient.outgoingRequestBody(
            encoded,
            body: parts.base,
            system: parts.system,
            cacheMarkedMessages: parts.messages,
            tools: parts.tools,
            screenAttachment: nil
        )
        #expect(sent == (try encoded.body.get()))
        #expect(sent == (try LegacyAnthropicRequestPipeline.requestBody(
            base: parts.base,
            system: parts.system,
            messages: parts.messages,
            tools: parts.tools
        )))
    }

    /// The frame goes after the message breakpoint, which stays on the last
    /// block of the conversation, and the estimate keeps describing the
    /// conversation alone.
    @Test(arguments: [
        GoldenCase.emptyTools, .thinkingImagesAndTools, .withoutThinkingReplay,
        .unicodeAdaptiveThinking, .bareBody
    ])
    func screenFrameFollowsTheCacheBreakpoint(_ golden: GoldenCase) throws {
        let parts = golden.parts
        let encoded = AnthropicSubscriptionRequestBuilder.encodedMessagesRequest(
            body: parts.base,
            system: parts.system,
            messages: parts.messages,
            tools: parts.tools
        )
        let attachment = RemoteScreenAttachment.frame(Self.screenFrame)
        let sent = try AnthropicSubscriptionGenerationClient.outgoingRequestBody(
            encoded,
            body: parts.base,
            system: parts.system,
            cacheMarkedMessages: parts.messages,
            tools: parts.tools,
            screenAttachment: attachment
        )
        let framedMessages = RemoteGenerationClient.anthropicMessages(
            parts.messages,
            appendingScreenAttachment: attachment
        )
        // The same pipeline, on the conversation followed by the frame.
        #expect(sent == (try LegacyAnthropicRequestPipeline.requestBody(
            base: parts.base,
            system: parts.system,
            messages: framedMessages,
            tools: parts.tools
        )))

        let object = try #require(JSONSerialization.jsonObject(with: sent) as? [String: Any])
        let messages = try #require(object["messages"] as? [[String: Any]])
        #expect(messages.count == parts.messages.count)
        let last = try #require(messages.last)
        #expect(last["role"] as? String == "user")
        let blocks = try #require(last["content"] as? [[String: Any]])
        let originalBlocks = try #require(parts.messages.last?["content"] as? [[String: Any]])
        #expect(blocks.count == originalBlocks.count + 2)
        // The breakpoint is still on the last block of the conversation...
        #expect(blocks[originalBlocks.count - 1]["cache_control"] != nil)
        // ...and the two frame blocks after it carry none.
        let frameBlocks = Array(blocks.suffix(2))
        #expect(frameBlocks.allSatisfy { $0["cache_control"] == nil })
        #expect(frameBlocks[0]["type"] as? String == "text")
        #expect(frameBlocks[0]["text"] as? String
            == RemoteGenerationClient.screenFrameLabel(for: Self.screenFrame))
        #expect(frameBlocks[1]["type"] as? String == "image")
        let source = try #require(frameBlocks[1]["source"] as? [String: Any])
        #expect(source["media_type"] as? String == "image/jpeg")
        #expect(source["data"] as? String == Self.screenFrame.jpeg.base64EncodedString())
        // As many breakpoints as without the frame.
        let sentText = String(decoding: sent, as: UTF8.self)
        let plainText = String(decoding: try encoded.body.get(), as: UTF8.self)
        #expect(sentText.components(separatedBy: "cache_control").count
            == plainText.components(separatedBy: "cache_control").count)
        // The request differs from the plain one only by the frame.
        var withoutFrame = object
        var plainMessages = messages
        plainMessages[plainMessages.count - 1]["content"] = Array(blocks.dropLast(2))
        withoutFrame["messages"] = plainMessages
        #expect(try JSONValue(jsonObject: withoutFrame).jsonData(outputFormatting: [.withoutEscapingSlashes])
            == JSONValue(jsonObject: try #require(
                JSONSerialization.jsonObject(with: try encoded.body.get()) as? [String: Any]
            )).jsonData(outputFormatting: [.withoutEscapingSlashes]))
    }

    /// The note of a model that refused images is text after the breakpoint.
    @Test func screenNoticeFollowsTheCacheBreakpoint() throws {
        let parts = GoldenCase.withoutThinkingReplay.parts
        let encoded = AnthropicSubscriptionRequestBuilder.encodedMessagesRequest(
            body: parts.base,
            system: parts.system,
            messages: parts.messages,
            tools: parts.tools
        )
        let sent = try AnthropicSubscriptionGenerationClient.outgoingRequestBody(
            encoded,
            body: parts.base,
            system: parts.system,
            cacheMarkedMessages: parts.messages,
            tools: parts.tools,
            screenAttachment: .notice(RemoteGenerationClient.screenFrameUnsupportedNotice)
        )
        let object = try #require(JSONSerialization.jsonObject(with: sent) as? [String: Any])
        let blocks = try #require((object["messages"] as? [[String: Any]])?.last?["content"] as? [[String: Any]])
        #expect(blocks.last?["text"] as? String == RemoteGenerationClient.screenFrameUnsupportedNotice)
        #expect(blocks.last?["cache_control"] == nil)
        #expect(blocks[blocks.count - 2]["cache_control"] != nil)
        #expect(!String(decoding: sent, as: UTF8.self).contains("image/jpeg"))
    }

    @Test func cachedToolSetOverheadMatchesTheLegacyEstimate() {
        let catalog = RemoteToolWireCatalog.cached(descriptors: AnthropicRequestFixtures.descriptors)
        let toolSet = AnthropicSubscriptionGenerationClient.toolSet(
            for: AnthropicRequestFixtures.descriptors,
            catalog: catalog
        )
        #expect(
            toolSet.staticOverheadTokens == LegacyAnthropicRequestPipeline.estimatedContextTokenCount(
                system: AnthropicSubscriptionGenerationClient.subscriptionSystemBlocks(userSystemPrompt: nil),
                messages: [],
                tools: toolSet.tools
            )
        )
    }

    @Test(arguments: [
        "",
        "a",
        "plain ascii text",
        "é",
        "e\u{301}",
        "\u{FFFD}",
        "👩🏽‍💻🇮🇹 世界 مرحبا",
        AnthropicRequestFixtures.unicodeText,
        String(repeating: "x😀ü", count: 5_000),
        // Invalid UTF-8, including an encoded surrogate: repaired when the
        // String is created, so it is native and valid.
        String(decoding: [0x61, 0xED, 0xA0, 0x80, 0x62, 0xFF] as [UInt8], as: UTF8.self)
    ])
    func nativeStringsSanitizeToThemselves(_ string: String) {
        #expect(AnthropicSubscriptionRequestBuilder.hasValidatedUTF8Storage(string))
        let sanitized = AnthropicSubscriptionRequestBuilder.sanitizedString(string)
        #expect(Array(sanitized.utf8) == Array(string.utf8))
        #expect(Array(sanitized.utf8) == Array(LegacyAnthropicRequestPipeline.sanitizedString(string).utf8))
    }

    #if canImport(Darwin)
    /// Only a bridged NSString kept as UTF-16 can hold an unpaired surrogate;
    /// it must keep taking the code-unit path.
    @Test func bridgedStringsWithUnpairedSurrogatesStaySanitized() {
        let prefix = Array("élan vital ".utf16)
        let cases: [[UInt16]] = [
            prefix + [0x61, 0xD800, 0x62],
            prefix + [0x61, 0xDC00],
            prefix + [0xD83D],
            prefix + [0xD83D, 0xD83D, 0xDE00],
            prefix + [0xDE00, 0xD83D, 0x20, 0xD83D, 0xDE00]
        ]
        for units in cases {
            let bridged = NSString(characters: units, length: units.count) as String
            #expect(!AnthropicSubscriptionRequestBuilder.hasValidatedUTF8Storage(bridged))
            let sanitized = AnthropicSubscriptionRequestBuilder.sanitizedString(bridged)
            #expect(
                Array(sanitized.utf16)
                    == Array(LegacyAnthropicRequestPipeline.sanitizedString(bridged).utf16)
            )
            #expect(!Self.containsUnpairedSurrogate(Array(sanitized.utf16)))
            #expect(AnthropicSubscriptionRequestBuilder.hasValidatedUTF8Storage(sanitized))
        }
        let bridged = NSString(characters: prefix + [0x61, 0xD800, 0x62], length: prefix.count + 3)
        #expect(
            AnthropicSubscriptionRequestBuilder.sanitizedString(bridged as String)
                == "élan vital a\u{FFFD}b"
        )
    }

    @Test func bodyWithBridgedStringsMatchesTheLegacyPipeline() throws {
        let prefix = Array("bridged ✓ ".utf16)
        let lone = NSString(characters: prefix + [0xD800, 0x41], length: prefix.count + 2) as String
        let ascii = NSString(string: "an ascii NSString long enough not to be a tagged pointer") as String
        let messages: [[String: Any]] = [
            ["role": "user", "content": [["type": "text", "text": lone]]],
            ["role": "assistant", "content": [["type": "text", "text": ascii, lone: "key"]]]
        ]
        let system = [["type": "text", "text": lone]]
        let tools: [[String: Any]] = [["name": "t", "description": lone, "input_schema": ["type": "object"]]]
        let encoded = AnthropicSubscriptionRequestBuilder.encodedMessagesRequest(
            body: AnthropicRequestFixtures.baseBody,
            system: system,
            messages: messages,
            tools: tools
        )
        #expect(
            try encoded.body.get() == LegacyAnthropicRequestPipeline.requestBody(
                base: AnthropicRequestFixtures.baseBody,
                system: system,
                messages: messages,
                tools: tools
            )
        )
        #expect(
            encoded.estimatedContextByteCount == LegacyAnthropicRequestPipeline.estimatedContextByteCount(
                system: system,
                messages: messages,
                tools: tools
            )
        )
    }

    private static func containsUnpairedSurrogate(_ units: [UInt16]) -> Bool {
        var index = 0
        while index < units.count {
            let unit = units[index]
            if (0xD800...0xDBFF).contains(unit) {
                guard index + 1 < units.count, (0xDC00...0xDFFF).contains(units[index + 1]) else {
                    return true
                }
                index += 2
                continue
            }
            if (0xDC00...0xDFFF).contains(unit) {
                return true
            }
            index += 1
        }
        return false
    }
    #endif
}
