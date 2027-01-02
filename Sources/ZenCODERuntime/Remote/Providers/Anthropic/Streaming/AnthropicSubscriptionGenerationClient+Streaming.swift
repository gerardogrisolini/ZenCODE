//
//  AnthropicSubscriptionGenerationClient+Streaming.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 10/06/26.
//

import Foundation
import ToolCore

extension AnthropicSubscriptionGenerationClient {
    /// Streams one Anthropic request for the session owned by `lease`.
    ///
    /// The session is addressed through the lease rather than an `inout` copy
    /// so that a preflight compaction is persisted into the actor-owned
    /// session the moment it happens. A local copy would have been discarded by
    /// the caller, which only writes the assistant reply back, so the very next
    /// round (and every snapshot) would have replayed the uncompacted history.
    ///
    /// `applyTurnMemory` decides whether the current turn's memory block may
    /// be merged into the outgoing copy of a last user message that carries
    /// no recorded addition; the caller enables it on every round of the tool
    /// loop. What a prompt recorded when it entered the session is merged
    /// either way, because that is how the prompt was first sent. This
    /// function materialises the message array itself from the lease instead
    /// of receiving it from the caller, so the caller cannot apply the memory
    /// block on its side; the decision has to be passed in and honoured here.
    /// It must be forwarded unchanged through the preflight-compaction
    /// recursion below: that recursion re-issues the *same* round, so
    /// dropping the flag there would silently lose the block whenever a round
    /// happens to compact.
    ///
    /// `roundConversation` is the measurement the round took of the history
    /// when it started; it is reused only while no session has changed since.
    ///
    /// `screenAttachment` goes into the bytes sent only, after the cache
    /// breakpoint (``RemoteGenerationClient/anthropicMessages(_:appendingScreenAttachment:)``):
    /// the estimate, the overhead record, and the preflight measure the request
    /// without it, so the frame never takes part in compaction and never moves
    /// the breakpoint. Like `applyTurnMemory`, the recursion below forwards it.
    func streamAnthropicMessages(
        lease: SessionLease,
        modelID: String,
        credentials: AnthropicSubscriptionCredentials,
        includeThinkingBlocks: Bool = true,
        applyTurnMemory: Bool,
        preflightCompactionAttempt: Int = 0,
        roundConversation: RevisionedConversationMeasurement? = nil,
        screenAttachment: RemoteScreenAttachment? = nil,
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> RemoteStreamResult {
        guard let initialSession = currentSession(for: lease) else {
            throw RemoteGenerationClientError.missingSession
        }
        let toolDescriptors = await toolExecutor.descriptors(
            allowedToolNames: initialSession.allowedToolNames,
            preferredWorkspaceRootURL: initialSession.cwd,
            sessionID: initialSession.id
        )
        // Re-read after the tool-descriptor suspension: the actor may have
        // accepted a compaction or a new turn in the meantime.
        guard let session = currentSession(for: lease) else {
            throw RemoteGenerationClientError.missingSession
        }
        let toolCatalog = RemoteToolWireCatalog.cached(descriptors: toolDescriptors)
        let maxOutputTokens = resolvedMaxOutputTokens()
        var body: [String: Any] = [
            "model": modelID,
            "max_tokens": maxOutputTokens,
            "stream": true
        ]
        applyThinkingSelection(session.thinkingSelection, to: &body)
        // Replay reasoning only when the effective request enables thinking.
        let thinkingType = (body["thinking"] as? [String: Any])?["type"] as? String
        let thinkingEnabled = thinkingType == "enabled" || thinkingType == "adaptive"
        let replayThinkingBlocks = thinkingEnabled && includeThinkingBlocks
        let expectsPromptCache = RemoteGenerationClient.messagesExpectPromptCache(
            session.messages
        )
        // The outgoing copy is the only thing that carries a memory block in
        // its content. The content of `session.messages` stays untouched, so
        // the text of the actor-owned history and of every snapshot taken
        // from it, and the cache key, are unaffected — and the prompt-cache
        // expectation above is measured against that unmodified array on
        // purpose.
        let outgoingMessages = applyTurnMemory
            ? RemoteGenerationClient.applyingCurrentTurnMemory(to: session.messages)
            : RemoteGenerationClient.applyingCurrentTurnMemory(
                to: session.messages,
                block: nil,
                instruction: nil
            )
        let anthropicPayload = Self.anthropicMessagesPayload(
            from: toolCatalog.wireMessages(from: outgoingMessages),
            includeThinkingBlocks: replayThinkingBlocks
        )
        let requestMessages = Self.addingCacheControlBreakpoints(
            anthropicPayload.messages
        )
        let systemBlocks = Self.subscriptionSystemBlocks(
            userSystemPrompt: anthropicPayload.system
        )
        let toolSet = Self.toolSet(for: toolDescriptors, catalog: toolCatalog)
        // The body is sanitized, converted, and encoded once, and the context
        // estimate is derived from the same bytes, with the value the
        // separate serialization of system, messages, and tools gives.
        let encodedRequest = AnthropicSubscriptionRequestBuilder.encodedMessagesRequest(
            body: body,
            system: systemBlocks,
            messages: requestMessages,
            tools: toolSet.tools
        )
        // Split with a single estimator: the tool catalogue and the provider's
        // own system blocks are static, while JSON wrappers and escaping stay
        // attached to the conversation as a scale-free rate.
        let requestEstimate = Self.requestEstimate(
            estimatedContextTokens: encodedRequest.estimatedContextTokens,
            toolSet: toolSet
        )
        // `session.messages` as read above, with no suspension since: the
        // overhead record and the preflight share one measurement of it, the
        // round's own while no session has changed.
        let conversation = Self.conversationMeasurement(
            of: session.messages,
            sessionID: session.id,
            atRevision: sessionsRevision,
            reusing: roundConversation
        )
        // Remember what this request costs beyond the conversation itself, so a
        // context-limit retry can subtract the real tool/system overhead. The
        // outgoing copy is used deliberately: the estimate above was measured
        // from that same array, so pairing it with the unmodified history would
        // charge the memory block to the static overhead and inflate the cached
        // reservation for every later round of the turn. The copy differs from
        // the history only where the turn memory rewrites it, so only those
        // messages are measured again.
        recordRequestOverhead(
            estimate: requestEstimate,
            runtimeConversationTokens: conversation.measurement.tokenCount(
                ofCopy: outgoingMessages,
                rewrittenIndices: RemoteGenerationClient.indicesRewrittenByTurnMemory(
                    in: session.messages
                )
            ),
            for: lease
        )
        // Bounded: each successful compaction is guaranteed to shrink the
        // prompt, and the attempt cap keeps a pathological overhead estimate
        // (huge tool catalogue, oversized output reservation) from recursing.
        if preflightCompactionAttempt
            < AgentConversationCompactionPolicy.maximumPreflightCompactionAttempts {
            switch compactSessionForEstimatedContextIfNeeded(
                lease: lease,
                estimate: requestEstimate,
                maxOutputTokens: maxOutputTokens,
                conversation: conversation
            ) {
            case let .compacted(result):
                await onEvent(SubscriptionCompactionSupport.compactionEvent(from: result))
                return try await streamAnthropicMessages(
                    lease: lease,
                    modelID: modelID,
                    credentials: credentials,
                    includeThinkingBlocks: includeThinkingBlocks,
                    applyTurnMemory: applyTurnMemory,
                    preflightCompactionAttempt: preflightCompactionAttempt + 1,
                    screenAttachment: screenAttachment,
                    onEvent: onEvent
                )
            case let .unsatisfiableBudget(
                contextWindowTokens,
                reservedOutputTokens,
                overheadTokens
            ):
                // No conversation fits next to this reservation, so compaction
                // is skipped explicitly and the provider outcome is surfaced
                // instead of recursing towards an unreachable target. The
                // subsequent context-limit retry rebuilds this stream, so only
                // the first preflight of the user turn may publish the reason.
                if claimUnsatisfiableBudgetDiagnostic(for: lease) {
                    await onEvent(
                        .diagnostic(
                            Self.unsatisfiableBudgetDiagnostic(
                                contextWindowTokens: contextWindowTokens,
                                maxOutputTokens: reservedOutputTokens,
                                overheadTokens: overheadTokens
                            )
                        )
                    )
                }
            case .notNeeded:
                break
            }
        }

        let requestBody = try Self.outgoingRequestBody(
            encodedRequest,
            body: body,
            system: systemBlocks,
            cacheMarkedMessages: requestMessages,
            tools: toolSet.tools,
            screenAttachment: screenAttachment
        )
        let request = RemoteHTTPStreamingRequest(
            url: messagesEndpointURLOverride
                ?? Self.apiBaseURL.appendingPathComponent("messages"),
            method: "POST",
            headers: [
                RemoteHTTPHeader(name: "Content-Type", value: "application/json"),
                RemoteHTTPHeader(name: "Accept", value: "application/json"),
                RemoteHTTPHeader(name: "anthropic-version", value: "2023-06-01"),
                RemoteHTTPHeader(
                    name: "anthropic-beta",
                    value: Self.oauthBetaHeader(
                        contextWindowTokenLimit: configuration.configuredContextWindowLimit,
                        thinkingMode: catalogThinkingMode
                    )
                ),
                RemoteHTTPHeader(
                    name: "anthropic-dangerous-direct-browser-access",
                    value: "true"
                ),
                RemoteHTTPHeader(
                    name: "Authorization",
                    value: "Bearer \(credentials.accessToken)"
                ),
                RemoteHTTPHeader(
                    name: "User-Agent",
                    value: "claude-cli/\(Self.claudeCodeVersion)"
                ),
                RemoteHTTPHeader(name: "x-app", value: "cli")
            ],
            body: requestBody,
            timeout: .seconds(900)
        )

        if !configuration.appMode {
            await onEvent(.diagnostic("Remote request: \(provider.displayTitle) \(modelID)."))
        }

        let requestStartedAt = Date()
        // Deliberately no retry here. Unlike the OpenAI-compatible path,
        // Anthropic subscription messages historically never replayed a
        // request. An OAuth POST can be accepted by the service even if a
        // response head is lost, so adding a pre-head replay would risk
        // duplicate generation/tool transactions without an idempotency key.
        let response = try await transport.openHTTPStream(request)
        try await Self.validateHTTPResponse(response)

        if let subscriptionUsage = Self.subscriptionUsage(fromHeaders: response.headers) {
            await onEvent(.subscriptionUsage(subscriptionUsage))
        }

        var accumulatedText = ""
        var stopReason = "end_turn"
        var stopDetail: String?
        var sawMessageStop = false
        var firstDeltaAt: Date?
        var usage: RemoteGenerationUsage?
        var contentNormalizer = ThinkingBoundarySpacingNormalizer()
        var toolAccumulator = AnthropicToolUseAccumulator()
        var thinkingAccumulator = AnthropicThinkingBlockAccumulator()
        var progressUpdates = AnthropicProgressUpdate.Relay()

        func markFirstDelta() {
            if firstDeltaAt == nil {
                firstDeltaAt = Date()
            }
        }

        for try await event in response.body.sseEvents() {
            try Task.checkCancellation()
            let payload = event.data.trimmingCharacters(in: .whitespacesAndNewlines)
            guard payload != "[DONE]",
                  let object = RemoteStreamTransport.jsonObject(from: payload) else {
                continue
            }

            let type = Self.stringValue(object["type"])?.lowercased() ?? ""
            switch type {
            case "message_start":
                if let message = object["message"] as? [String: Any],
                   let remoteUsage = Self.usage(from: message["usage"]) {
                    usage = remoteUsage
                }
            case "content_block_start":
                markFirstDelta()
                toolAccumulator.ingestContentBlockStart(object)
                thinkingAccumulator.ingestContentBlockStart(object)
                let contentBlock = object["content_block"] as? [String: Any]
                let blockType = Self.stringValue(contentBlock?["type"])?.lowercased()
                if let event = progressUpdates.blockStarted(type: blockType) {
                    await onEvent(event)
                }
                if blockType == "tool_use" {
                    // The text before the call is complete: what the
                    // normalizer holds back (a possible marker prefix) goes
                    // out before the call is announced.
                    let remainder = contentNormalizer.finish()
                    if !remainder.isEmpty {
                        accumulatedText.append(remainder)
                        await onEvent(.content(remainder))
                    }
                    await onEvent(.toolCallPreview(.callBegan))
                }
                if let text = Self.contentBlockText(from: object), !text.isEmpty {
                    let normalizedDelta = contentNormalizer.append(text)
                    if !normalizedDelta.isEmpty {
                        accumulatedText.append(normalizedDelta)
                        await onEvent(.content(normalizedDelta))
                    }
                }
            case "content_block_delta":
                markFirstDelta()
                if let index = JSONValue.intValue(fromJSONObject: object["index"]),
                   let delta = object["delta"] as? [String: Any] {
                    thinkingAccumulator.ingestDelta(index: index, delta: delta)
                    let deltaType = Self.stringValue(delta["type"])?.lowercased() ?? ""
                    switch deltaType {
                    case "text_delta":
                        let text = Self.stringValue(delta["text"]) ?? ""
                        let normalizedDelta = contentNormalizer.append(text)
                        if !normalizedDelta.isEmpty {
                            accumulatedText.append(normalizedDelta)
                            await onEvent(.content(normalizedDelta))
                        }
                    case "thinking_delta":
                        let thinking = Self.stringValue(delta["thinking"]) ?? ""
                        if let event = progressUpdates.thinking(thinking) {
                            await onEvent(event)
                        }
                    case "input_json_delta":
                        toolAccumulator.ingestInputJSONDelta(
                            index: index,
                            partialJSON: Self.stringValue(delta["partial_json"]) ?? ""
                        )
                    default:
                        break
                    }
                }
            case "message_delta":
                if let delta = object["delta"] as? [String: Any],
                   let reason = Self.stringValue(delta["stop_reason"])?.nilIfBlank {
                    stopReason = reason
                }
                if let detail = RemoteGenerationClient.stopDetail(inMessageDelta: object) {
                    stopDetail = detail
                }
                if let remoteUsage = Self.usage(from: object["usage"], previous: usage) {
                    usage = remoteUsage
                }
            case "message_stop":
                sawMessageStop = true
            case "error":
                throw RemoteGenerationClientError.remoteFailure(
                    Self.errorMessage(from: object) ?? "Anthropic Subscription request failed."
                )
            default:
                break
            }
        }

        guard sawMessageStop else {
            throw RemoteGenerationClientError.remoteFailure(
                "Anthropic streaming response ended before message_stop."
            )
        }

        if let event = progressUpdates.finish() {
            await onEvent(event)
        }
        let normalizedRemainder = contentNormalizer.finish()
        if !normalizedRemainder.isEmpty {
            markFirstDelta()
            accumulatedText.append(normalizedRemainder)
            await onEvent(.content(normalizedRemainder))
        }

        if let cacheWarning = RemoteGenerationClient.promptCacheWarning(
            provider: "Anthropic",
            usage: usage,
            expectsCacheRead: expectsPromptCache
        ) {
            await onEvent(.diagnostic(cacheWarning))
        }

        // A refused response's tool calls are not run: they are dropped, and
        // the stop reason stays `refusal`.
        let toolCalls = RemoteGenerationClient.isRefusal(stopReason)
            ? []
            : toolAccumulator.finalize().map(toolCatalog.localToolCall)
        let thinkingBlocks = thinkingAccumulator.finalize()
        let thinkingBlocksJSON: String?
        if thinkingBlocks.isEmpty {
            thinkingBlocksJSON = nil
        } else if let data = try? JSONValue(jsonObject: thinkingBlocks).jsonData(
            outputFormatting: [.withoutEscapingSlashes]
        ) {
            thinkingBlocksJSON = String(decoding: data, as: UTF8.self)
        } else {
            thinkingBlocksJSON = nil
        }
        return RemoteStreamResult(
            text: accumulatedText,
            stopReason: toolCalls.isEmpty ? stopReason : "tool_calls",
            toolCalls: toolCalls,
            stats: RemoteGenerationStats(
                usage: usage,
                requestStartedAt: requestStartedAt,
                firstDeltaAt: firstDeltaAt,
                finishedAt: Date(),
                generatedCharacterCount: accumulatedText.count
            ),
            assistantThinkingBlocksJSON: thinkingBlocksJSON,
            stopDetail: stopDetail
        )
    }
}
