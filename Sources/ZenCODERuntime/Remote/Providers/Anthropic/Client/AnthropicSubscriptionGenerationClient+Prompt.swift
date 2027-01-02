//
//  AnthropicSubscriptionGenerationClient+Prompt.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 10/06/26.
//

import Foundation

extension AnthropicSubscriptionGenerationClient {
    public func sendPrompt(
        sessionID: String,
        prompt: String,
        attachments: [AgentRuntimeAttachment],
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> DirectAgentResponse {
        guard !RemoteSubscriptionModelID.modelID(fromLLMID: modelLLMID(), prefix: "claude").isEmpty else {
            throw AgentCoreBackendError.missingRemoteProvider
        }
        if sessions[sessionID] == nil {
            guard !MemoryConsolidationContext.isIsolated else { throw CancellationError() }
            createSession(id: sessionID, cwd: configuration.workingDirectory.path)
        }
        guard var session = sessions[sessionID] else {
            throw RemoteGenerationClientError.missingSession
        }

        // The turn's memory block and instruction are recorded on the prompt,
        // so every later request sends it again as it was first sent.
        session.messages.append(
            RemoteGenerationClient.recordingTurnAddition(
                on: RemoteGenerationClient.remoteMessage(
                    role: AgentRuntimeMessage.Role.user.rawValue,
                    content: prompt,
                    attachments: attachments
                )
            )
        )
        // A new user turn deserves its own explicit preflight diagnostic. A
        // retry of this same turn shares the flag and is therefore silent.
        session.didReportUnsatisfiableBudget = false
        // The cached rate includes the serialized conversation, not only the
        // static tool/system reservation. A user append can change that rate
        // radically (for example with escaped Unicode), so it must never be
        // reused for the new request.
        invalidateRequestOverhead(sessionID: sessionID)
        // Persist before the first suspension. A session lease keeps a later
        // close/recreate from being overwritten by this in-flight turn.
        sessions[sessionID] = session
        guard let lease = sessionLease(for: sessionID) else {
            throw RemoteGenerationClientError.missingSession
        }

        var credentials = try await credentialsLoader()
        guard currentSession(for: lease) != nil else {
            throw RemoteGenerationClientError.missingSession
        }
        let modelLLMID = modelLLMID()
        let modelID = RemoteSubscriptionModelID.modelID(fromLLMID: modelLLMID, prefix: "claude")
        await onEvent(.modelLoaded(AgentRemoteProvider.anthropicSubscriptionDisplayTitle + " · " + RemoteSubscriptionModelID.modelID(fromLLMID: modelLLMID, prefix: "claude")))

        var accumulatedText = ""
        var generationStats: [RemoteGenerationStats] = []
        var didRetryAfterContextLimit = false
        var didRetryAfterThinkingReplayRejection = false
        var didRetryWithoutScreenFrame = false
        var emptyResponseContinuations = 0

        for round in 0..<configuration.maxToolRounds {
            // An agentic turn can outlive the access token. Reloading is cheap
            // (it only refreshes inside the expiry margin), so every round
            // starts from credentials that are valid at that moment.
            if round > 0 {
                credentials = try await credentialsLoader()
            }
            // One forced refresh per round: a second 401/403 on the same round
            // is surfaced instead of looping.
            var didRetryAfterAuthFailure = false
            guard var session = currentSession(for: lease) else {
                throw RemoteGenerationClientError.missingSession
            }
            // Measured once for this round: the request below reuses it while
            // no session has changed, and a compaction or any other write
            // makes it measure again.
            let roundConversation = Self.conversationMeasurement(
                of: session.messages,
                sessionID: session.id,
                atRevision: sessionsRevision,
                reusing: nil
            )
            if let result = compactSessionIfNeeded(
                &session,
                measurement: roundConversation.measurement
            ) {
                guard mutateSession(for: lease, { $0.messages = session.messages }) else {
                    throw RemoteGenerationClientError.missingSession
                }
                await onEvent(SubscriptionCompactionSupport.compactionEvent(from: result))
            }

            while true {
                let streamResult: RemoteStreamResult
                // The latest frame of the share, read again for every request
                // and added after the cache breakpoint of this request only;
                // `nil` without an active share leaves the request unchanged.
                // After a frame-changing call it may first wait briefly for a newer
                // frame; the request reads the session after it.
                let screenAttachment = try await RemoteGenerationClient.settledScreenAttachment(
                    toolExecutor: toolExecutor,
                    sessionID: lease.id
                )
                do {
                    streamResult = try await streamAnthropicMessages(
                        lease: lease,
                        modelID: modelID,
                        credentials: credentials,
                        includeThinkingBlocks: !didRetryAfterThinkingReplayRejection,
                        // Every tool round. The inner `while true` retries
                        // (thinking-replay rejection, context-limit compaction)
                        // are re-attempts of this same round and legitimately
                        // keep the block; each round's outgoing copy is rebuilt
                        // from `session.messages`, so the block appears exactly
                        // once per request.
                        applyTurnMemory: true,
                        roundConversation: roundConversation,
                        screenAttachment: screenAttachment,
                        onEvent: onEvent
                    )
                } catch {
                    if Self.isAuthenticationFailure(error) {
                        // The rejection happens when the stream is opened,
                        // before any assistant message or tool result of this
                        // round is committed, so replaying the same round
                        // cannot duplicate session content.
                        guard !didRetryAfterAuthFailure else {
                            throw Self.authenticationFailureAfterRefresh(error)
                        }
                        didRetryAfterAuthFailure = true
                        credentials = try await refreshCredentialsAfterAuthFailure(
                            credentials,
                            originalError: error
                        )
                        guard currentSession(for: lease) != nil else {
                            throw RemoteGenerationClientError.missingSession
                        }
                        await onEvent(.diagnostic(Self.authRefreshDiagnostic()))
                        continue
                    }
                    if !didRetryAfterThinkingReplayRejection,
                       Self.isThinkingReplayRejected(error) {
                        didRetryAfterThinkingReplayRejection = true
                        guard mutateSession(for: lease, { session in
                            session.messages = Self.removingThinkingBlocks(
                                from: session.messages
                            )
                        }) else {
                            throw RemoteGenerationClientError.missingSession
                        }
                        invalidateRequestOverhead(sessionID: lease.id)
                        await onEvent(
                            .diagnostic(
                                "Anthropic rejected saved thinking blocks; retrying without replaying prior thinking blocks."
                            )
                        )
                        continue
                    }
                    if !didRetryWithoutScreenFrame,
                       screenAttachment?.isFrame == true,
                       RemoteGenerationClient.isScreenFrameRejectedError(error) {
                        // An image is refused when the request is opened,
                        // before any output: one retry per turn, and from now
                        // on the share sends this model a text note instead.
                        didRetryWithoutScreenFrame = true
                        RemoteGenerationClient.markScreenImagesUnsupported(
                            toolExecutor: toolExecutor,
                            sessionID: lease.id
                        )
                        await onEvent(.diagnostic(
                            RemoteGenerationClient.screenFrameRejectedDiagnostic(
                                provider: AgentRemoteProvider.anthropicSubscriptionDisplayTitle
                            )
                        ))
                        continue
                    }
                    guard Self.isContextLimitError(error), !didRetryAfterContextLimit else {
                        throw error
                    }
                    guard var currentSession = currentSession(for: lease),
                          let result = compactSessionForContextLimitRetry(
                              &currentSession
                          ) else {
                        await onEvent(.diagnostic(Self.contextLimitRetryUnavailableDiagnostic()))
                        throw error
                    }
                    didRetryAfterContextLimit = true
                    guard mutateSession(for: lease, { $0.messages = currentSession.messages }) else {
                        throw RemoteGenerationClientError.missingSession
                    }
                    await onEvent(SubscriptionCompactionSupport.contextLimitRetryEvent(from: result))
                    continue
                }

                RemoteGenerationClient.appendRoundText(streamResult.text, to: &accumulatedText)
                generationStats.append(streamResult.stats)
                // Counted once per finished stream: a failed or interrupted one has no usage, and the
                // retries above replay failed requests, never finished ones.
                UsageStatisticsRecorder.current.record(
                    providerID: AgentRemoteProvider.anthropicSubscriptionProviderID,
                    providerName: AgentRemoteProvider.anthropicSubscriptionDisplayTitle,
                    modelID: modelID, stats: streamResult.stats
                )
                // A refused round is discarded, and an empty one that is
                // continued leaves no message either: the history only gains
                // the continuation, on its last message.
                let isRefused = RemoteGenerationClient.isRefusal(streamResult.stopReason)
                let canContinue = round < configuration.maxToolRounds - 1
                    && emptyResponseContinuations < RemoteGenerationClient.maximumEmptyResponseContinuations
                    && RemoteGenerationClient.isContinuableEmptyResponse(streamResult)
                if canContinue {
                    try Task.checkCancellation()
                }
                var isContinued = false
                guard mutateSession(for: lease, { session in
                    if canContinue {
                        isContinued = RemoteGenerationClient.recordEmptyResponseContinuation(
                            on: &session.messages
                        )
                    }
                    if !isContinued, !isRefused {
                        appendAssistantMessage(streamResult: streamResult, to: &session.messages)
                    }
                }) else {
                    throw RemoteGenerationClientError.missingSession
                }
                // The static overhead remains valid, but the cached inflation
                // was measured for the preceding conversation and is invalid
                // after every append.
                invalidateRequestOverhead(sessionID: lease.id)
                if let metrics = RemoteGenerationClient.generationMetrics(generationStats) {
                    await Self.publishAnthropicSubscriptionMetrics(
                        metrics,
                        maxTokens: resolvedContextWindowTokenLimit(),
                        modelID: modelID,
                        onEvent: onEvent
                    )
                }

                if isContinued {
                    emptyResponseContinuations += 1
                    break
                }

                if streamResult.toolCalls.isEmpty {
                    if !configuration.appMode,
                       let summary = RemoteGenerationClient.generationSummary(generationStats) {
                        await onEvent(.diagnostic(summary))
                    }
                    return DirectAgentResponse(
                        text: accumulatedText,
                        stopReason: streamResult.stopReason,
                        modelID: modelID,
                        stopDetail: streamResult.stopDetail
                    )
                }

                emptyResponseContinuations = 0
                try await RemoteToolBatchDispatcher.dispatch(
                    streamResult.toolCalls,
                    toolExecutor: toolExecutor,
                    currentSession: {
                        currentSession(for: lease).map { session in
                            RemoteToolDispatchSession(
                                sessionID: session.id,
                                workingDirectory: session.cwd,
                                allowedToolNames: session.allowedToolNames
                            )
                        }
                    },
                    appendToolResults: { messages in
                        // `mutateSession` already invalidates the cached
                        // request overhead, cancellation results included.
                        mutateSession(for: lease) { session in
                            session.messages.append(contentsOf: messages)
                        }
                    },
                    missingSessionError: RemoteGenerationClientError.missingSession,
                    onEvent: onEvent
                )

                if round == configuration.maxToolRounds - 1 {
                    throw RemoteGenerationClientError.tooManyToolRounds(configuration.maxToolRounds)
                }
                break
            }
        }
        throw RemoteGenerationClientError.tooManyToolRounds(configuration.maxToolRounds)
    }

    /// Forces a refresh after the service rejected the access token. Refresh
    /// failures are surfaced once, with a sign-in hint, and never retried.
    func refreshCredentialsAfterAuthFailure(
        _ credentials: AnthropicSubscriptionCredentials,
        originalError: Error
    ) async throws -> AnthropicSubscriptionCredentials {
        do {
            return try await credentialsRefresher(credentials)
        } catch {
            if Task.isCancelled || error is CancellationError {
                throw error
            }
            // Typed auth errors (for example `refreshTokenRejected`) already
            // carry an actionable "sign in again" description.
            if error is AnthropicSubscriptionAuthError {
                throw error
            }
            throw RemoteGenerationClientError.remoteFailure(
                Self.message(of: originalError)
                    + ". Refreshing the access token failed: "
                    + error.localizedDescription
                    + ". Sign in to Anthropic Subscription again."
            )
        }
    }

    static func authenticationFailureAfterRefresh(_ error: Error) -> Error {
        RemoteGenerationClientError.remoteFailure(
            message(of: error)
                + " (after refreshing the access token). Sign in to Anthropic Subscription again."
        )
    }

    static func authRefreshDiagnostic() -> String {
        "Anthropic Subscription returned an authentication error; refreshed "
            + "the access token and will retry."
    }

    private static func message(of error: Error) -> String {
        if case let .remoteFailure(output)? = error as? RemoteGenerationClientError {
            return output
        }
        return error.localizedDescription
    }

    static func removingThinkingBlocks(
        from messages: [[String: Any]]
    ) -> [[String: Any]] {
        messages.map { message in
            guard message["thinking_blocks"] != nil else {
                return message
            }
            var copy = message
            copy.removeValue(forKey: "thinking_blocks")
            return copy
        }
    }

    static func isThinkingReplayRejected(_ error: Error) -> Bool {
        let message: String
        if let error = error as? RemoteGenerationClientError {
            switch error {
            case let .remoteFailure(output):
                message = output
            default:
                message = error.localizedDescription
            }
        } else {
            message = error.localizedDescription
        }
        return messageIndicatesThinkingReplayRejected(message)
    }

    static func messageIndicatesThinkingReplayRejected(_ message: String) -> Bool {
        let normalized = message
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard normalized.contains("thinking") else {
            return false
        }
        return normalized.contains("invalid_thinking_signature")
            || normalized.contains("thinking_blocks_modified")
            || normalized.contains("signature")
            || normalized.contains("cannot be modified")
            || normalized.contains("redacted_thinking")
            || normalized.contains("thinking block")
    }
}
