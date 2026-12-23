//
//  AnthropicRequestFixtures.swift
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

        /// The request the builder encodes from these parts.
        var encoded: AnthropicSubscriptionRequestBuilder.EncodedMessagesRequest {
            AnthropicSubscriptionRequestBuilder.encodedMessagesRequest(
                body: base, system: system, messages: messages, tools: tools
            )
        }

        /// The bytes sent for `encoded` with `screenAttachment`.
        func sent(
            _ encoded: AnthropicSubscriptionRequestBuilder.EncodedMessagesRequest,
            screenAttachment: RemoteScreenAttachment?
        ) throws -> Data {
            try AnthropicSubscriptionGenerationClient.outgoingRequestBody(
                encoded, body: base, system: system, cacheMarkedMessages: messages, tools: tools,
                screenAttachment: screenAttachment
            )
        }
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
