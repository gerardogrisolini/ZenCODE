//
//  SubscriptionCompactionSupport.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//
//  Shared compaction helpers for subscription-based remote generation
//  clients (ChatGPT, Anthropic). Keeps the token-budget math, message
//  counting, context-limit detection, and diagnostics in a single place so
//  the per-provider clients only differ where their behaviour genuinely
//  diverges.
//

import Foundation
import ToolCore

enum SubscriptionCompactionSupport {
    /// The output formatting of ``serializedPayloadTokenEstimate(_:)``;
    /// `JSONValue.jsonData` adds `.sortedKeys`.
    static let serializedPayloadOutputFormatting: JSONEncoder.OutputFormatting = [.withoutEscapingSlashes]

    /// Coarse request estimate used only to decide whether compaction is needed.
    ///
    /// Inline images are charged their fixed cost instead of their encoded
    /// bytes: see ``tokenEstimate(serializedByteCount:inlineImages:)``.
    static func serializedPayloadTokenEstimate(_ payload: [String: Any]) -> Int? {
        guard !payload.isEmpty else {
            return nil
        }
        let value = JSONValue(jsonObject: payload)
        guard let data = try? value.jsonData(outputFormatting: serializedPayloadOutputFormatting) else {
            return nil
        }
        return tokenEstimate(
            serializedByteCount: data.count,
            inlineImages: InlineImages(
                in: value,
                outputFormatting: serializedPayloadOutputFormatting
            )
        )
    }

    /// ``serializedPayloadTokenEstimate(_:)`` of a payload whose serialization
    /// is `serializedByteCount` bytes long and holds `inlineImages`: a quarter
    /// token per byte that is not image data, rounded up, plus
    /// `AgentConversationCompactionSupport.estimatedImageTokenCount` per
    /// image; at least 1, and `nil` without bytes.
    ///
    /// A provider charges an image by its pixels, not by its base64: counted
    /// as bytes, one screenshot of 1 MB weighed about 250,000 tokens, made the
    /// inflation factor over the shared estimator (which counts the same
    /// fixed cost) explode, and compacted a short conversation. Without
    /// images the value is the plain quarter token per byte.
    static func tokenEstimate(
        serializedByteCount: Int,
        inlineImages: InlineImages = .none
    ) -> Int? {
        guard serializedByteCount > 0 else {
            return nil
        }
        let textByteCount = max(serializedByteCount - inlineImages.serializedByteCount, 0)
        let imageTokens = inlineImages.count * AgentConversationCompactionSupport.estimatedImageTokenCount
        return max(Int((Double(textByteCount) / 4.0).rounded(.up)) + imageTokens, 1)
    }

    /// The images a payload inlines as data: Anthropic `image` blocks with a
    /// `base64` source, and `input_image` or `image_url` items whose URL is a
    /// `data:` URL. Measured by walking the payload, so the request body is
    /// not serialized a second time.
    ///
    /// Images by reference (an `http` URL, a file id) carry no data and are
    /// not counted: the shared estimator does not count them either, since
    /// only data URLs become runtime attachments.
    struct InlineImages: Sendable, Equatable {
        /// How many inline images the payload holds.
        private(set) var count = 0
        /// The bytes their data strings take in the serialization, quotes
        /// and escape sequences included.
        private(set) var serializedByteCount = 0

        static let none = InlineImages()

        private init() {}

        /// The inline images of `value` serialized with `outputFormatting`,
        /// which decides whether `/`, frequent in base64, is escaped.
        init(in value: JSONValue, outputFormatting: JSONEncoder.OutputFormatting) {
            self.init()
            add(value, escapesSlashes: !outputFormatting.contains(.withoutEscapingSlashes))
        }

        private mutating func add(_ value: JSONValue, escapesSlashes: Bool) {
            switch value {
            case let .object(fields):
                if let data = Self.inlineImageData(in: fields) {
                    count += 1
                    serializedByteCount += SubscriptionCompactionSupport.serializedJSONStringByteCount(
                        data,
                        escapesSlashes: escapesSlashes
                    )
                    return
                }
                for child in fields.values {
                    add(child, escapesSlashes: escapesSlashes)
                }
            case let .array(items):
                for item in items {
                    add(item, escapesSlashes: escapesSlashes)
                }
            case .string, .number, .bool, .null:
                return
            }
        }

        /// The data string of `fields` when they are an inline image.
        private static func inlineImageData(in fields: [String: JSONValue]) -> String? {
            guard case let .string(type)? = fields["type"] else {
                return nil
            }
            switch type {
            case "image":
                // Anthropic: {"type":"image","source":{"type":"base64","data":…}}
                guard case let .object(source)? = fields["source"],
                      case .string("base64")? = source["type"],
                      case let .string(data)? = source["data"] else {
                    return nil
                }
                return data
            case "input_image", "image_url":
                // Responses: {"type":"input_image","image_url":"data:…"};
                // Chat Completions: {"type":"image_url","image_url":{"url":"data:…"}}.
                let url: String
                switch fields["image_url"] {
                case let .string(string)?:
                    url = string
                case let .object(object)?:
                    guard case let .string(string)? = object["url"] else {
                        return nil
                    }
                    url = string
                default:
                    return nil
                }
                return url.hasPrefix("data:") ? url : nil
            default:
                return nil
            }
        }
    }

    /// The length of `string` serialized by `JSONEncoder` as a JSON string,
    /// quotes included: `"` and `\` take two bytes, `/` two when
    /// `escapesSlashes`, the control characters two (`\b \t \n \f \r`) or six
    /// (`\u00XX`), and every other UTF-8 byte one.
    static func serializedJSONStringByteCount(_ string: String, escapesSlashes: Bool) -> Int {
        func measure(_ bytes: some Sequence<UInt8>) -> Int {
            var count = 2
            for byte in bytes {
                switch byte {
                case UInt8(ascii: "\""), UInt8(ascii: "\\"):
                    count += 2
                case UInt8(ascii: "/"):
                    count += escapesSlashes ? 2 : 1
                case 0x08, 0x09, 0x0A, 0x0C, 0x0D:
                    count += 2
                case 0x00..<0x20:
                    count += 6
                default:
                    count += 1
                }
            }
            return count
        }
        return string.utf8.withContiguousStorageIfAvailable { measure($0) } ?? measure(string.utf8)
    }

    /// The shared-estimator view of one exact remote-format message array:
    /// its runtime messages and their character count.
    ///
    /// A round needs it several times for the same history (the compaction
    /// check, the request overhead, the preflight); measuring once and passing
    /// the measurement along saves walking the whole history again. It is only
    /// valid for the array it was taken from, so callers hand it on only while
    /// they can prove that array is unchanged.
    struct ConversationMeasurement: Sendable {
        let runtimeMessages: [AgentRuntimeMessage]
        /// `AgentConversationCompactionSupport.estimatedCharacterCount(for:)`
        /// of `runtimeMessages`.
        let characterCount: Int

        init(messages: [[String: Any]]) {
            runtimeMessages = RemoteGenerationClient.agentRuntimeMessages(from: messages)
            characterCount = AgentConversationCompactionSupport.estimatedCharacterCount(
                for: runtimeMessages
            )
        }

        /// `AgentConversationCompactionSupport.estimatedTokenCount(for:)` of
        /// the measured messages.
        var tokenCount: Int {
            AgentConversationCompactionSupport.estimatedTokenCount(
                forCharacterCount: characterCount
            )
        }

        /// The token count of `copy`, a copy of the measured array that may
        /// hold a different message only at `rewrittenIndices`.
        func tokenCount(
            ofCopy copy: [[String: Any]],
            rewrittenIndices: some Sequence<Int>
        ) -> Int {
            AgentConversationCompactionSupport.estimatedTokenCount(
                forCharacterCount: characterCount(
                    ofCopy: copy,
                    rewrittenIndices: rewrittenIndices
                )
            )
        }

        /// The character count of `copy`, a copy of the measured array that
        /// may hold a different message only at `rewrittenIndices`.
        ///
        /// The count is a sum of independent per-message counts, so replacing
        /// the count of those messages gives exactly the value of measuring
        /// `copy` from scratch. A copy of another length is measured from
        /// scratch.
        func characterCount(
            ofCopy copy: [[String: Any]],
            rewrittenIndices: some Sequence<Int>
        ) -> Int {
            guard copy.count == runtimeMessages.count else {
                return AgentConversationCompactionSupport.estimatedCharacterCount(
                    for: RemoteGenerationClient.agentRuntimeMessages(from: copy)
                )
            }
            var count = characterCount
            for index in Set(rewrittenIndices) where copy.indices.contains(index) {
                count -= AgentConversationCompactionSupport.estimatedCharacterCount(
                    for: [runtimeMessages[index]]
                )
                count += AgentConversationCompactionSupport.estimatedCharacterCount(
                    for: RemoteGenerationClient.agentRuntimeMessages(from: [copy[index]])
                )
            }
            return count
        }
    }

    /// Homogeneous split of a provider request estimate.
    ///
    /// `staticOverheadTokens` is produced by the *same* provider estimator run
    /// on a request whose conversation (system prompt included) has been
    /// removed, so it only contains the tool catalogue and the provider's own
    /// scaffolding and cannot grow with the conversation.
    ///
    /// Everything else — per-message JSON wrappers, escaped sequences,
    /// multi-byte UTF-8 — stays attached to the conversation, because it is
    /// removed together with the messages it belongs to. Subtracting the shared
    /// estimator from the provider estimate, as this used to do, folded all of
    /// that into "static overhead": a long, heavily escaped or non-ASCII
    /// history then looked like a request whose fixed cost alone overflowed the
    /// window, and the preflight declared an unsatisfiable budget that did not
    /// exist.
    struct RequestEstimate: Sendable, Equatable {
        /// Provider estimate for the request as it will be sent.
        let totalTokens: Int
        /// Provider estimate for the same request without any conversation.
        let staticOverheadTokens: Int

        init(totalTokens: Int?, staticOverheadTokens: Int?) {
            let total = max(totalTokens ?? 0, 0)
            self.totalTokens = total
            // The conversation-free request is a subset of the full one; a
            // larger value can only be a measurement artefact.
            self.staticOverheadTokens = min(max(staticOverheadTokens ?? 0, 0), total)
        }

        static let unmeasured = RequestEstimate(totalTokens: nil, staticOverheadTokens: nil)

        /// Provider tokens compaction can actually remove.
        var conversationTokens: Int {
            max(totalTokens - staticOverheadTokens, 0)
        }

        var isMeasured: Bool {
            totalTokens > 0
        }
    }

    /// What a provider request costs beyond the conversation, plus the rate at
    /// which the provider charges for the conversation itself. Both parts are
    /// derived from one estimator, so they can be cached per session and reused
    /// without mixing units.
    struct RequestOverhead: Sendable, Equatable {
        let staticOverheadTokens: Int
        let conversationInflationFactor: Double

        static let none = RequestOverhead(
            staticOverheadTokens: 0,
            conversationInflationFactor: 1.0
        )
    }

    /// Builds the end-to-end compaction budget for a subscription request.
    ///
    /// The conversation only owns what remains after the model's reserved
    /// output and the request overhead compaction cannot touch (tool catalogue,
    /// provider-injected system blocks). Feeding the raw context window to the
    /// shared policy would let the target aim at tokens that are already
    /// spoken for, which is exactly what made preflight compaction repeat.
    static func compactionBudget(
        contextWindowTokens: Int?,
        maxOutputTokens: Int?,
        reserveTokenCount: Int,
        overheadTokens: Int = 0,
        conversationInflationFactor: Double = 1.0
    ) -> AgentConversationCompactionBudget {
        AgentConversationCompactionBudget(
            contextWindowTokens: contextWindowTokens,
            maxOutputTokens: max(maxOutputTokens ?? 0, reserveTokenCount),
            reservedOverheadTokens: overheadTokens,
            conversationInflationFactor: conversationInflationFactor
        )
    }

    static func compactionBudget(
        contextWindowTokens: Int?,
        maxOutputTokens: Int?,
        reserveTokenCount: Int,
        overhead: RequestOverhead
    ) -> AgentConversationCompactionBudget {
        compactionBudget(
            contextWindowTokens: contextWindowTokens,
            maxOutputTokens: maxOutputTokens,
            reserveTokenCount: reserveTokenCount,
            overheadTokens: overhead.staticOverheadTokens,
            conversationInflationFactor: overhead.conversationInflationFactor
        )
    }

    /// Decomposes a provider estimate into a static reservation and a
    /// scale-free inflation factor over the shared estimator.
    static func requestOverhead(
        estimate: RequestEstimate,
        messages: [[String: Any]]
    ) -> RequestOverhead {
        requestOverhead(
            estimate: estimate,
            runtimeConversationTokens: AgentConversationCompactionSupport.estimatedTokenCount(
                for: RemoteGenerationClient.agentRuntimeMessages(from: messages)
            )
        )
    }

    static func requestOverhead(
        estimate: RequestEstimate,
        runtimeConversationTokens: Int
    ) -> RequestOverhead {
        guard estimate.isMeasured, runtimeConversationTokens > 0 else {
            return RequestOverhead(
                staticOverheadTokens: estimate.staticOverheadTokens,
                conversationInflationFactor: 1.0
            )
        }
        return RequestOverhead(
            staticOverheadTokens: estimate.staticOverheadTokens,
            // A ratio, not a difference: it stays constant when the same kind
            // of history grows, and the budget clamps it to a sane range.
            conversationInflationFactor: Double(estimate.conversationTokens)
                / Double(runtimeConversationTokens)
        )
    }

    /// Runs the shared compaction policy against remote-format messages,
    /// applying the provider's reserved-output and overhead budget.
    static func compactedMessagesIfNeeded(
        _ messages: [[String: Any]],
        maxTokens: Int?,
        maxOutputTokens: Int?,
        reserveTokenCount: Int,
        force: Bool,
        overhead: RequestOverhead = .none
    ) -> AgentConversationCompactionResult {
        AgentConversationCompactionSupport.compactedMessagesIfNeeded(
            RemoteGenerationClient.agentRuntimeMessages(from: messages),
            budget: compactionBudget(
                contextWindowTokens: maxTokens,
                maxOutputTokens: maxOutputTokens,
                reserveTokenCount: reserveTokenCount,
                overhead: overhead
            ),
            force: force
        )
    }

    /// ``compactedMessagesIfNeeded(_:maxTokens:maxOutputTokens:reserveTokenCount:force:overhead:)``
    /// for messages that were already measured.
    static func compactedMessagesIfNeeded(
        measurement: ConversationMeasurement,
        maxTokens: Int?,
        maxOutputTokens: Int?,
        reserveTokenCount: Int,
        force: Bool,
        overhead: RequestOverhead = .none
    ) -> AgentConversationCompactionResult {
        AgentConversationCompactionSupport.compactedMessagesIfNeeded(
            measurement.runtimeMessages,
            rawTokenCount: measurement.tokenCount,
            budget: compactionBudget(
                contextWindowTokens: maxTokens,
                maxOutputTokens: maxOutputTokens,
                reserveTokenCount: reserveTokenCount,
                overhead: overhead
            ),
            force: force
        )
    }

    /// Compacts for the single retry that follows a provider context-limit
    /// rejection, applying a substantial and overhead-aware reduction.
    ///
    /// `overhead` is normally derived from the estimate computed for the
    /// request that was just rejected, so the retry aims at a conversation that
    /// actually fits next to the tool catalogue and the reserved output.
    static func compactedMessagesForContextLimitRetry(
        _ messages: [[String: Any]],
        maxTokens: Int?,
        maxOutputTokens: Int?,
        reserveTokenCount: Int,
        overhead: RequestOverhead = .none
    ) -> AgentConversationCompactionResult {
        AgentConversationCompactionSupport.compactedMessagesForContextLimitRetry(
            RemoteGenerationClient.agentRuntimeMessages(from: messages),
            budget: compactionBudget(
                contextWindowTokens: maxTokens,
                maxOutputTokens: maxOutputTokens,
                reserveTokenCount: reserveTokenCount,
                overhead: overhead
            )
        )
    }

    /// Compacts for a provider preflight.
    ///
    /// Three guards make the preflight terminate: an unsatisfiable budget
    /// (reserved output plus *static* overhead already fills the window) is
    /// rejected up front instead of being floored into an unreachable target,
    /// the pass only runs while the conversation is above the overhead-aware
    /// target (so the pass right after a successful compaction is a no-op), and
    /// success is never reported unless the prompt strictly shrank.
    /// Outcome of one preflight compaction pass.
    ///
    /// The unsatisfiable case is reported explicitly instead of being silently
    /// turned into "nothing to do": the request cannot be made to fit by
    /// compaction at all, so the provider must stop retrying and surface the
    /// reason once.
    enum PreflightOutcome {
        case notNeeded
        case unsatisfiableBudget(
            contextWindowTokens: Int,
            maxOutputTokens: Int,
            overheadTokens: Int
        )
        case compacted(AgentConversationCompactionResult)
    }

    static func preflightCompaction(
        _ messages: [[String: Any]],
        estimate: RequestEstimate,
        maxTokens: Int?,
        maxOutputTokens: Int?,
        reserveTokenCount: Int
    ) -> PreflightOutcome {
        preflightCompaction(
            messages,
            measurement: ConversationMeasurement(messages: messages),
            estimate: estimate,
            maxTokens: maxTokens,
            maxOutputTokens: maxOutputTokens,
            reserveTokenCount: reserveTokenCount
        )
    }

    /// The preflight for messages that were already measured: `measurement`
    /// must have been taken from exactly `messages`.
    static func preflightCompaction(
        _ messages: [[String: Any]],
        measurement: ConversationMeasurement,
        estimate: RequestEstimate,
        maxTokens: Int?,
        maxOutputTokens: Int?,
        reserveTokenCount: Int
    ) -> PreflightOutcome {
        let runtimeMessages = measurement.runtimeMessages
        let messageTokens = measurement.tokenCount
        let budget = compactionBudget(
            contextWindowTokens: maxTokens,
            maxOutputTokens: maxOutputTokens,
            reserveTokenCount: reserveTokenCount,
            overhead: requestOverhead(
                estimate: estimate,
                runtimeConversationTokens: messageTokens
            )
        )

        // Unsatisfiability is a property of the reservation alone, so it is
        // decided before any trigger or message-count guard. Those guards
        // answer "not needed" for a request whose reserved output already fills
        // the window, or that holds four messages or fewer — exactly the cases
        // where no amount of compaction can help and the caller must be told
        // once instead of silently sending a request that cannot succeed.
        if budget.reservationExceedsContextWindow,
           let contextWindowTokens = budget.contextWindowTokens {
            return .unsatisfiableBudget(
                contextWindowTokens: contextWindowTokens,
                maxOutputTokens: budget.maxOutputTokens,
                overheadTokens: budget.reservedOverheadTokens
            )
        }

        guard estimate.isMeasured,
              let promptTokenBudget = budget.promptTokenBudget,
              // Both sides are shared-estimator tokens: the provider estimate
              // only contributes the static reservation and the inflation
              // factor already folded into `promptTokenBudget`.
              AgentConversationCompactionPolicy.shouldCompactHistory(
                  usedTokens: messageTokens,
                  maxTokens: promptTokenBudget,
                  messageCount: conversationMessageCount(in: messages)
              ) else {
            return .notNeeded
        }

        // Already at or below the coordinated target: compacting again would
        // shave a message at a time without ever resolving an overhead-driven
        // overflow, which is how the preflight used to spin.
        guard messageTokens
            > AgentConversationCompactionPolicy.targetTokenCount(for: promptTokenBudget) else {
            return .notNeeded
        }

        let result = AgentConversationCompactionSupport.compactedMessagesIfNeeded(
            runtimeMessages,
            rawTokenCount: messageTokens,
            budget: budget,
            force: true
        )
        guard result.wasCompacted,
              result.estimatedTokenCount < result.originalEstimatedTokenCount else {
            return .notNeeded
        }
        return .compacted(result)
    }

    static func conversationMessageCount(in messages: [[String: Any]]) -> Int {
        if let firstRole = messages.first?["role"] as? String,
           firstRole.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() == "system" {
            return max(messages.count - 1, 0)
        }
        return messages.count
    }

    /// The event that tells the chat the runtime compacted the conversation by
    /// itself, before a request or at the start of a prompt.
    static func compactionEvent(
        from result: AgentConversationCompactionResult
    ) -> DirectAgentEvent {
        .contextCompacted(DirectAgentContextCompaction(trigger: .automatic, result: result))
    }

    /// The event that tells the chat the provider refused the request for the
    /// context limit and it is sent once more with the compacted
    /// conversation.
    static func contextLimitRetryEvent(
        from result: AgentConversationCompactionResult
    ) -> DirectAgentEvent {
        .contextCompacted(DirectAgentContextCompaction(trigger: .contextLimitRetry, result: result))
    }

    static func contextLimitRetryUnavailableDiagnostic(provider: String) -> String {
        "\(provider) context limit reached, but conversation history could not be compacted for retry."
    }

    /// Emitted once when compaction cannot possibly help: the reserved output
    /// plus the *static* request overhead already fill the context window, so
    /// no conversation—however small—fits. The request is sent as-is and the
    /// provider error, if any, is surfaced instead of looping.
    static func unsatisfiableBudgetDiagnostic(
        provider: String,
        contextWindowTokens: Int,
        maxOutputTokens: Int,
        overheadTokens: Int
    ) -> String {
        "\(provider) request cannot fit the \(contextWindowTokens) token context window: reserved output (\(maxOutputTokens)) and request overhead (\(overheadTokens)) leave no room for the conversation. Skipping compaction."
    }

    static func messageIndicatesContextLimit(_ message: String) -> Bool {
        let normalizedMessage = message
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !normalizedMessage.isEmpty else {
            return false
        }

        let compactMessage = normalizedMessage
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        if compactMessage.contains("context_length_exceeded")
            || compactMessage.contains("context_window_exceeded")
            || compactMessage.contains("context_limit_exceeded")
            || compactMessage.contains("input_too_long")
            || compactMessage.contains("prompt_too_long")
            || compactMessage.contains("too_many_tokens") {
            return true
        }

        return normalizedMessage.contains("context length")
            || normalizedMessage.contains("context window")
            || normalizedMessage.contains("context limit")
            || normalizedMessage.contains("maximum context")
            || normalizedMessage.contains("max context")
            || normalizedMessage.contains("too many tokens")
            || normalizedMessage.contains("input is too long")
            || normalizedMessage.contains("prompt is too long")
            || normalizedMessage.contains("token limit")
            || normalizedMessage.contains("tokens exceed")
            || normalizedMessage.contains("exceeds the maximum")
            || normalizedMessage.contains("exceeded maximum")
    }
}
