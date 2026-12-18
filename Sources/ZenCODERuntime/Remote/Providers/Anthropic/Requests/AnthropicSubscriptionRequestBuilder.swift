//
//  AnthropicSubscriptionRequestBuilder.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 10/06/26.
//

import Foundation
import ToolCore

public enum AnthropicSubscriptionRequestBuilder {
    public static func estimatedContextTokenCount(
        system: [[String: Any]],
        messages: [[String: Any]],
        tools: [[String: Any]]
    ) -> Int? {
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

        return SubscriptionCompactionSupport.serializedPayloadTokenEstimate(
            sanitizedPayload(payload) as? [String: Any] ?? [:]
        )
    }

    /// The body of one Messages request, serialized once, with the context
    /// estimate measured on the same bytes.
    struct EncodedMessagesRequest {
        /// The bytes sent, or the encoding error that sending them raises.
        let body: Result<Data, any Error>
        /// The length of `{system?, messages?, tools?}` serialized as
        /// ``estimatedContextTokenCount(system:messages:tools:)`` does, `nil`
        /// when the payload is empty or was measured apart. Inline image data
        /// included: the estimate charges it a fixed cost instead.
        let estimatedContextByteCount: Int?
        /// Exactly ``estimatedContextTokenCount(system:messages:tools:)`` of
        /// the same system blocks, messages, and tools.
        let estimatedContextTokens: Int?
    }

    /// The output formatting of the request body; `JSONValue.jsonData` adds
    /// `.sortedKeys`, as it does for the estimate.
    static let requestOutputFormatting: JSONEncoder.OutputFormatting = [.withoutEscapingSlashes]

    /// Builds `body` with `messages`, `system`, and the non-empty `tools`, then
    /// sanitizes, converts, and encodes it once.
    ///
    /// The estimate serializes `{system?, messages?, tools?}`, each present
    /// only when not empty, with the same sanitizer and formatting. Without
    /// pretty printing a value is encoded the same whatever its siblings, so
    /// an object of `k` pairs is `{`, the pairs, `k - 1` commas, and `}`. With
    /// `m` estimated pairs of `P` bytes in all and `u` other pairs of `Q`
    /// bytes in all (`m, u >= 1`):
    ///
    ///     body     = 2 + P + Q + (m + u - 1)
    ///     others   = 2 + Q + (u - 1)            (the other pairs alone)
    ///     estimate = 2 + P + (m - 1)  = body - others + 1
    ///
    /// The other pairs (model, limits, thinking options, an empty system or
    /// message list) are small, so the history is serialized once, not twice.
    /// The inline images of the estimated pairs are found by walking the same
    /// converted value, so their base64 is not serialized again either.
    static func encodedMessagesRequest(
        body base: [String: Any],
        system: [[String: Any]],
        messages: [[String: Any]],
        tools: [[String: Any]]
    ) -> EncodedMessagesRequest {
        var body = base
        body["messages"] = messages
        body["system"] = system
        if !tools.isEmpty {
            body["tools"] = tools
        }
        let bodyValue = JSONValue(jsonObject: sanitizedPayload(body))
        let encodedBody = Result {
            try bodyValue.jsonData(outputFormatting: requestOutputFormatting)
        }

        var estimatedKeys: Set<String> = []
        if !system.isEmpty {
            estimatedKeys.insert("system")
        }
        if !messages.isEmpty {
            estimatedKeys.insert("messages")
        }
        if !tools.isEmpty {
            estimatedKeys.insert("tools")
        }
        let estimatedContextByteCount: Int?
        let estimatedContextTokens: Int?
        if estimatedKeys.isEmpty {
            // The estimate of an empty payload.
            estimatedContextByteCount = nil
            estimatedContextTokens = nil
        } else if case let .success(data) = encodedBody,
                  case let .object(fields) = bodyValue,
                  let byteCount = estimatedByteCount(
                      bodyByteCount: data.count,
                      unestimatedFields: fields.filter { !estimatedKeys.contains($0.key) }
                  ) {
            estimatedContextByteCount = byteCount
            estimatedContextTokens = SubscriptionCompactionSupport.tokenEstimate(
                serializedByteCount: byteCount,
                inlineImages: SubscriptionCompactionSupport.InlineImages(
                    in: .object(fields.filter { estimatedKeys.contains($0.key) }),
                    outputFormatting: requestOutputFormatting
                )
            )
        } else {
            // Not reached in practice (a converted JSON value always encodes);
            // measured apart so the estimate stays the same even then.
            estimatedContextByteCount = nil
            estimatedContextTokens = estimatedContextTokenCount(
                system: system,
                messages: messages,
                tools: tools
            )
        }
        return EncodedMessagesRequest(
            body: encodedBody,
            estimatedContextByteCount: estimatedContextByteCount,
            estimatedContextTokens: estimatedContextTokens
        )
    }

    /// The length of the body serialized without `unestimatedFields`, from
    /// the length of the whole body: see
    /// ``encodedMessagesRequest(body:system:messages:tools:)``.
    private static func estimatedByteCount(
        bodyByteCount: Int,
        unestimatedFields: [String: JSONValue]
    ) -> Int? {
        guard !unestimatedFields.isEmpty else {
            return bodyByteCount
        }
        guard let unestimated = try? JSONValue.object(unestimatedFields).jsonData(
            outputFormatting: requestOutputFormatting
        ) else {
            return nil
        }
        return bodyByteCount - unestimated.count + 1
    }

    public static func sanitizedPayload(_ value: Any?) -> Any {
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

    public static func sanitizedString(_ string: String) -> String {
        if hasValidatedUTF8Storage(string) {
            return string
        }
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

    /// Whether `string` is stored as UTF-8, which a String only holds once it
    /// is validated: valid UTF-8 cannot encode a surrogate, so such a string
    /// has no unpaired surrogate to replace and sanitizes to itself. Native
    /// Swift strings always are; only a bridged NSString kept as UTF-16 (on
    /// Darwin) is not, and it takes the code-unit path.
    static func hasValidatedUTF8Storage(_ string: String) -> Bool {
        string.utf8.withContiguousStorageIfAvailable { _ in true } ?? false
    }

    public static func usage(
        from value: Any?,
        previous: RemoteGenerationUsage? = nil
    ) -> RemoteGenerationUsage? {
        guard let object = value as? [String: Any],
              let parsed = RemoteGenerationClient.parsedUsage(from: object) else {
            return previous
        }
        return mergedUsage(parsed, previous: previous)
    }

    private static func mergedUsage(
        _ usage: RemoteGenerationUsage,
        previous: RemoteGenerationUsage?
    ) -> RemoteGenerationUsage {
        let promptTokens = usage.promptTokens ?? previous?.promptTokens
        let completionTokens = usage.completionTokens ?? previous?.completionTokens
        let computedTotalTokens = sum(promptTokens, completionTokens)

        return RemoteGenerationUsage(
            promptTokens: promptTokens,
            completionTokens: completionTokens,
            totalTokens: usage.totalTokens
                ?? computedTotalTokens
                ?? previous?.totalTokens,
            contextTokens: usage.contextTokens
                ?? computedTotalTokens
                ?? previous?.contextTokens,
            processedPromptTokens: usage.processedPromptTokens
                ?? previous?.processedPromptTokens,
            cachedPromptTokens: usage.cachedPromptTokens
                ?? previous?.cachedPromptTokens,
            responseDurationSeconds: usage.responseDurationSeconds
                ?? previous?.responseDurationSeconds
        )
    }

    private static func sum(_ lhs: Int?, _ rhs: Int?) -> Int? {
        switch (lhs, rhs) {
        case let (lhs?, rhs?):
            return lhs + rhs
        case let (lhs?, nil):
            return lhs
        case let (nil, rhs?):
            return rhs
        default:
            return nil
        }
    }
}
