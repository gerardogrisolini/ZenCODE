//
//  ChatGPTSubscriptionGenerationClient+PromptRounds.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import ToolCore
#if canImport(os)
import os
#endif

extension ChatGPTSubscriptionGenerationClient {
    /// Retry bookkeeping of one prompt turn.
    ///
    /// The flags and the interruption counter span every tool round of the
    /// turn; `streamInterruptionRetries` restarts after each completed request.
    /// `lastRequestEstimate` restarts with each round and describes the request
    /// most recently sent, which a context-limit retry compacts against.
    struct TurnRetryState {
        var didRetryAfterContextLimit = false
        var didReportUnsatisfiableBudget = false
        var streamInterruptionRetries = 0
        var didRetryInvalidToolArguments = false
        var didRetryWithoutScreenFrame = false
        var lastRequestEstimate = SubscriptionCompactionSupport.RequestEstimate.unmeasured
    }

    /// One request of a round, built from the session as it was when the
    /// request was prepared.
    struct RoundRequest {
        let toolCatalog: RemoteToolWireCatalog
        let screenAttachment: RemoteScreenAttachment?
        /// The input to send, with the screen attachment when there is one.
        let outgoingInput: [Any]
        let cachedWebSocketInput: [Any]?
        let previousResponseID: String?
        let instructions: String
        let toolPayloads: [[String: Any]]
        let threadID: String
        let chatGPTSessionID: String?
        let usesHTTPFallback: Bool
        let allowsContinuationOnFreshTransport: Bool
        let expectsPromptCache: Bool

        var hasContinuationReplay: Bool {
            previousResponseID?.nilIfBlank != nil && cachedWebSocketInput != nil
        }

        var usesFreshContinuationReplay: Bool {
            !usesHTTPFallback && allowsContinuationOnFreshTransport && hasContinuationReplay
        }
    }

    /// One sending of a request and what it streams back.
    struct RoundAttempt {
        let request: RoundRequest
        /// Shared by the attempts of a round, so that a retry shows only what
        /// the earlier ones did not.
        let outputRelay: RemoteRoundOutputRelay
        let accumulator = StreamAccumulator()
        let startedAt = Date()
    }

    /// Compacts the session before a round when its conversation already
    /// exceeds the budget.
    func compactBeforeRound(_ turn: PromptTurn) async throws {
        guard var session = currentSession(for: turn.lease) else {
            throw ChatGPTSubscriptionGenerationError.missingSession
        }
        if let result = compactSessionIfNeeded(
            &session,
            maxTokens: turn.maxContextWindowTokens,
            maxOutputTokens: configuration.maxOutputTokens
        ) {
            guard mutateSession(for: turn.lease, { $0 = session }) else {
                throw ChatGPTSubscriptionGenerationError.missingSession
            }
            await turn.onEvent(SubscriptionCompactionSupport.compactionEvent(from: result))
        }
    }

    /// Builds the next request of the round from the current session.
    ///
    /// - Returns: `nil` when the preflight compacted the session, so the
    ///   request must be built again.
    func prepareRoundRequest(
        turn: PromptTurn,
        preflightCompactionAttempts: inout Int,
        retryState: inout TurnRetryState
    ) async throws -> RoundRequest? {
        try Task.checkCancellation()
        guard let turnSession = currentSession(for: turn.lease) else {
            throw ChatGPTSubscriptionGenerationError.missingSession
        }
        let toolCatalog = RemoteToolWireCatalog.cached(
            descriptors: await toolExecutor.descriptors(
                allowedToolNames: turnSession.allowedToolNames,
                preferredWorkspaceRootURL: URL(fileURLWithPath: turnSession.cwd),
                sessionID: turnSession.id
            )
        )
        // The latest frame of the share, read again for every request.
        // A request that carries it replays the whole conversation
        // and adds it to the input it sends only; `nil` without an
        // active share leaves the request, and its continuation,
        // unchanged. After a desktop action it may first wait briefly
        // for a newer frame, so the session is read after it.
        let screenAttachment = try await RemoteGenerationClient.settledScreenAttachment(
            toolExecutor: toolExecutor,
            sessionID: turn.lease.id
        )
        guard var session = currentSession(for: turn.lease) else {
            throw ChatGPTSubscriptionGenerationError.missingSession
        }
        // Applied to the outgoing copy alone on every tool round: each
        // round rebuilds from the fresh `session.messages` value, so
        // each prompt carries the block of its own turn exactly once
        // per request. The content of a session message never holds
        // the block, so it never reaches the conversation text or the
        // cache key.
        let outgoingMessages = RemoteGenerationClient.applyingCurrentTurnMemory(
            to: session.messages
        )
        let (payload, outgoingInput) = Self.screenAwareRequestPayload(
            from: toolCatalog.wireMessages(from: outgoingMessages),
            continuation: session.continuation,
            screenAttachment: screenAttachment
        )
        let request = RoundRequest(
            toolCatalog: toolCatalog,
            screenAttachment: screenAttachment,
            outgoingInput: outgoingInput,
            cachedWebSocketInput: payload.cachedWebSocketInput,
            previousResponseID: payload.previousResponseID,
            instructions: payload.instructions?.nilIfBlank ?? "You are a helpful coding assistant.",
            toolPayloads: toolCatalog.responsesToolPayloads,
            threadID: session.id,
            chatGPTSessionID: session.chatGPTSessionID,
            usesHTTPFallback: webSocketPool.usesHTTPFallback(scopeID: turn.httpFallbackScopeID),
            allowsContinuationOnFreshTransport: session.continuation?.allowsFreshTransport == true,
            expectsPromptCache: RemoteGenerationClient.messagesExpectPromptCache(session.messages)
        )
        // Always estimated against the full history, never against the
        // continuation delta: both the preflight and the context-limit
        // retry compact `session.messages`, and a delta-sized estimate
        // would describe a different request than the one being fixed.
        let estimate = Self.requestEstimate(
            instructions: request.instructions,
            fullHistoryInput: payload.input,
            toolPayloads: request.toolPayloads
        )
        if try await applyPreflightCompaction(
            to: &session,
            estimate: estimate,
            attempts: &preflightCompactionAttempts,
            retryState: &retryState,
            maxContextWindowTokens: turn.maxContextWindowTokens,
            lease: turn.lease,
            onEvent: turn.onEvent
        ) {
            return nil
        }
        retryState.lastRequestEstimate = estimate
        return request
    }

    /// Sends the request of `attempt` and streams its events until the
    /// response completes.
    func streamRound(
        _ attempt: RoundAttempt,
        turn: PromptTurn,
        client: ChatGPTSubscriptionResponsesClient
    ) async throws -> ChatGPTSubscriptionResponsesClient.StreamCompletion {
        let request = attempt.request
        let accumulator = attempt.accumulator
        let outputRelay = attempt.outputRelay
        let onEvent = turn.onEvent
        return try await client.streamEvents(
            input: JSONValue.acpValue(from: request.outgoingInput),
            model: turn.modelID,
            instructions: request.instructions,
            reasoningEffort: turn.reasoningEffort,
            preservesCatalogReasoningEffort: configuration.generationParameterOverrides.subscriptionReasoningLevels != nil,
            textVerbosity: "medium",
            sessionID: request.chatGPTSessionID ?? turn.chatGPTSessionID,
            threadID: request.threadID,
            fallbackScopeID: turn.httpFallbackScopeID,
            promptCacheKey: turn.promptCacheKey,
            cachedWebSocketInput: request.cachedWebSocketInput.map {
                JSONValue.acpValue(from: $0)
            },
            previousResponseID: request.previousResponseID,
            allowsFreshWebSocketContinuation: request.usesFreshContinuationReplay,
            toolPayloads: JSONValue.acpValue(from: request.toolPayloads),
            maxOutputTokens: configuration.maxOutputTokens
        ) { object in
            try Task.checkCancellation()
            let events = try await accumulator.ingest(StreamAccumulatorObject(object))
            for event in events {
                await outputRelay.forward(event, to: onEvent)
            }
        }
    }

    /// The result of a completed request, with its tool calls under their
    /// local names, counted in the usage statistics.
    ///
    /// - Returns: `nil` when the response carried invalid tool arguments and
    ///   the round must be generated again, once per turn.
    func roundResult(
        of attempt: RoundAttempt,
        completion: ChatGPTSubscriptionResponsesClient.StreamCompletion,
        turn: PromptTurn,
        state: inout PromptTurnState
    ) async throws -> StreamAccumulatorResult? {
        // A completed request establishes a fresh retry budget for the
        // next tool round; failures within one request remain bounded.
        state.retryState.streamInterruptionRetries = 0
        if completion.didActivateHTTPFallback {
            await turn.onEvent(.diagnostic(Self.httpFallbackDiagnostic()))
        }
        await attempt.accumulator.recordCompletionResponseID(completion.responseID)
        let rawResult: StreamAccumulatorResult
        do {
            rawResult = try await attempt.accumulator.result()
        } catch RemoteGenerationClientError.invalidToolArguments {
            // Completed and billed, but the round is discarded and retried: count it here.
            let discarded = await attempt.accumulator.requestStats(requestStartedAt: attempt.startedAt)
            Self.recordUsageStatistics(discarded, modelID: turn.modelID)
            // response.completed has already entered the pool's cache.
            // Discard that transport even when the turn's retry is spent;
            // only validated history may seed a subsequent request.
            try discardContinuation(for: turn.lease)
            try Task.checkCancellation()
            guard !state.retryState.didRetryInvalidToolArguments else {
                throw RemoteGenerationClientError.invalidToolArguments
            }
            state.retryState.didRetryInvalidToolArguments = true
            await attempt.outputRelay.beginRetry()
            await turn.onEvent(.diagnostic(
                "Invalid tool arguments received. Retrying this generation round once."
            ))
            return nil
        }
        // Counted also when the checks below discard the round (Stop): billed. A discarded
        // invalid-arguments round was counted above and does not reach this point.
        let stats = await attempt.accumulator.requestStats(requestStartedAt: attempt.startedAt)
        Self.recordUsageStatistics(stats, modelID: turn.modelID)
        state.generationStats.append(stats)
        // Cancellation must be observed before, never after, committing
        // an assistant tool-call batch that requires matching results.
        try Task.checkCancellation()
        return StreamAccumulatorResult(
            text: rawResult.text,
            reasoningText: rawResult.reasoningText,
            stopReason: rawResult.stopReason,
            toolCalls: rawResult.toolCalls.map {
                attempt.request.toolCatalog.localToolCall(from: $0)
            },
            usage: rawResult.usage,
            firstDeltaAt: rawResult.firstDeltaAt,
            latestResponseID: rawResult.latestResponseID,
            didEmitContent: rawResult.didEmitContent,
            reasoningItemsJSON: rawResult.reasoningItemsJSON
        )
    }

    /// Shows what the stream did not, commits the assistant message, and
    /// publishes the metrics of the turn so far.
    func finishRound(
        _ result: StreamAccumulatorResult,
        of attempt: RoundAttempt,
        turn: PromptTurn,
        state: inout PromptTurnState
    ) async throws {
        if !result.didEmitContent,
           !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            await attempt.outputRelay.forward(.content(result.text), to: turn.onEvent)
        }
        RemoteGenerationClient.appendRoundText(result.text, to: &state.accumulatedText)

        if let cacheWarning = RemoteGenerationClient.promptCacheWarning(
            provider: "ChatGPT",
            usage: result.usage,
            expectsCacheRead: attempt.request.expectsPromptCache
        ) {
            await turn.onEvent(.diagnostic(cacheWarning))
        }

        try Task.checkCancellation()
        try commitAssistantRound(
            result,
            instructions: attempt.request.instructions,
            carriedScreenAttachment: attempt.request.screenAttachment != nil,
            lease: turn.lease
        )

        if let metrics = RemoteGenerationClient.generationMetrics(state.generationStats) {
            await Self.publishChatGPTSubscriptionMetrics(
                metrics,
                estimatedContextTokens: nil,
                completionTokens: result.usage?.completionTokens,
                generatedText: result.text,
                maxTokens: turn.maxContextWindowTokens,
                modelID: turn.modelLLMID,
                onEvent: turn.onEvent
            )
        }
    }

    /// Runs the tool calls of a committed round and appends their results to
    /// the session.
    func dispatchToolCalls(_ toolCalls: [DirectAgentToolCall], turn: PromptTurn) async throws {
        try await RemoteToolBatchDispatcher.dispatch(
            toolCalls,
            toolExecutor: toolExecutor,
            currentSession: {
                currentSession(for: turn.lease).map { session in
                    RemoteToolDispatchSession(
                        sessionID: session.id,
                        workingDirectory: URL(fileURLWithPath: session.cwd),
                        allowedToolNames: session.allowedToolNames
                    )
                }
            },
            // Results land after the committed assistant message, so
            // the continuation delta carries a function_call_output for
            // every call of the batch, including cancelled ones.
            appendToolResults: { messages in
                mutateSession(for: turn.lease) { session in
                    session.messages.append(contentsOf: messages)
                }
            },
            missingSessionError: ChatGPTSubscriptionGenerationError.missingSession,
            onEvent: turn.onEvent
        )
    }

    /// Runs the estimated-context preflight for the request about to be sent.
    ///
    /// - Returns: `true` when the session was compacted and the request must
    ///   be rebuilt from the compacted history.
    func applyPreflightCompaction(
        to session: inout AgentSession,
        estimate: SubscriptionCompactionSupport.RequestEstimate,
        attempts: inout Int,
        retryState: inout TurnRetryState,
        maxContextWindowTokens: Int?,
        lease: SessionLease,
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> Bool {
        guard attempts < AgentConversationCompactionPolicy.maximumPreflightCompactionAttempts else {
            return false
        }
        let outcome = compactSessionForEstimatedContextIfNeeded(
            &session,
            estimate: estimate,
            maxTokens: maxContextWindowTokens,
            maxOutputTokens: configuration.maxOutputTokens
        )
        switch outcome {
        case let .compacted(result):
            guard mutateSession(for: lease, { $0 = session }) else {
                throw ChatGPTSubscriptionGenerationError.missingSession
            }
            attempts += 1
            await onEvent(SubscriptionCompactionSupport.compactionEvent(from: result))
            return true
        case let .unsatisfiableBudget(
            contextWindowTokens,
            reservedOutputTokens,
            overheadTokens
        ):
            // Compaction cannot make this request fit at all. Say so once per
            // turn and let the provider answer or fail, instead of repeating a
            // pass that can never reach its target.
            if !retryState.didReportUnsatisfiableBudget {
                retryState.didReportUnsatisfiableBudget = true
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
            return false
        case .notNeeded:
            return false
        }
    }

    /// Commits a completed round's assistant message together with the
    /// continuation it establishes for the next request. A round whose request
    /// carried the shared screen establishes none
    /// (``continuationResponseID(_:carriedScreenAttachment:)``).
    func commitAssistantRound(
        _ streamResult: StreamAccumulatorResult,
        instructions: String,
        carriedScreenAttachment: Bool,
        lease: SessionLease
    ) throws {
        let responseID = Self.continuationResponseID(
            streamResult.latestResponseID,
            carriedScreenAttachment: carriedScreenAttachment
        )
        guard mutateSession(for: lease, { session in
            Self.appendAssistantMessage(
                text: streamResult.text,
                reasoningText: streamResult.reasoningText,
                toolCalls: streamResult.toolCalls,
                reasoningItemsJSON: streamResult.reasoningItemsJSON,
                responseID: responseID,
                to: &session.messages
            )
            if let responseID {
                session.continuation = ChatGPTSubscriptionContinuationState(
                    responseID: responseID,
                    messageCount: session.messages.count,
                    instructions: instructions,
                    allowsFreshTransport: true
                )
            } else {
                session.continuation = nil
            }
        }) else {
            throw ChatGPTSubscriptionGenerationError.missingSession
        }
    }

    /// Counts one finished response in the usage statistics; memory only, the disk write happens
    /// at the end of the turn.
    static func recordUsageStatistics(_ stats: RemoteGenerationStats, modelID: String) {
        UsageStatisticsRecorder.current.record(
            providerID: AgentRemoteProvider.chatGPTSubscriptionProviderID,
            providerName: AgentRemoteProvider.chatGPTSubscriptionDisplayTitle,
            modelID: modelID, stats: stats
        )
    }
}
