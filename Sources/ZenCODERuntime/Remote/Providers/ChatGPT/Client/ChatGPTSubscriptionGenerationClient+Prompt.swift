//
//  ChatGPTSubscriptionGenerationClient+Prompt.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation

extension ChatGPTSubscriptionGenerationClient {
    public func sendPrompt(
        sessionID: String,
        prompt: String,
        attachments: [AgentRuntimeAttachment],
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> DirectAgentResponse {
        guard !RemoteSubscriptionModelID.modelID(fromLLMID: modelLLMID(), prefix: "chatgpt").isEmpty else {
            throw AgentCoreBackendError.missingRemoteProvider
        }
        return try await sendPrompt(
            sessionID: sessionID,
            prompt: prompt,
            attachments: attachments,
            loadCredentials: { [subscriptionAccountID] in
                try await ChatGPTSubscriptionAuthService.loadValidCredentials(accountID: subscriptionAccountID)
            },
            onEvent: onEvent
        )
    }

    // Internal credential seam keeps deterministic caller tests off real auth storage.
    func sendPrompt(
        sessionID: String,
        prompt: String,
        attachments: [AgentRuntimeAttachment],
        loadCredentials: @Sendable () async throws -> CodexAgentCredentials,
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> DirectAgentResponse {
        guard !RemoteSubscriptionModelID.modelID(fromLLMID: modelLLMID(), prefix: "chatgpt").isEmpty else {
            throw AgentCoreBackendError.missingRemoteProvider
        }
        let lease = try recordPrompt(prompt, attachments: attachments, sessionID: sessionID)
        var (turn, state) = try await openPromptTurn(
            lease: lease,
            loadCredentials: loadCredentials,
            onEvent: onEvent
        )

        for _ in 0..<configuration.maxToolRounds {
            try await compactBeforeRound(turn)

            // The preflight may only compact a bounded number of times per
            // round. Every successful compaction strictly shrinks the prompt,
            // so this cap is a safety net rather than the termination
            // argument, but it keeps a mis-estimated overhead from spinning.
            var preflightCompactionAttempts = 0
            state.retryState.lastRequestEstimate = .unmeasured
            let outputRelay = RemoteRoundOutputRelay()
            while true {
                guard let request = try await prepareRoundRequest(
                    turn: turn,
                    preflightCompactionAttempts: &preflightCompactionAttempts,
                    retryState: &state.retryState
                ) else {
                    continue
                }
                let attempt = RoundAttempt(request: request, outputRelay: outputRelay)
                let completion: ChatGPTSubscriptionResponsesClient.StreamCompletion
                do {
                    completion = try await streamRound(attempt, turn: turn, client: state.client)
                } catch {
                    try await recoverFromStreamFailure(error, of: attempt, turn: turn, state: &state)
                    continue
                }
                guard let result = try await roundResult(
                    of: attempt,
                    completion: completion,
                    turn: turn,
                    state: &state
                ) else {
                    continue
                }
                try await finishRound(result, of: attempt, turn: turn, state: &state)

                if result.toolCalls.isEmpty {
                    return DirectAgentResponse(
                        text: state.accumulatedText,
                        stopReason: result.stopReason,
                        modelID: turn.modelLLMID
                    )
                }
                try await dispatchToolCalls(result.toolCalls, turn: turn)
                break
            }
        }
        throw ChatGPTSubscriptionGenerationError.tooManyToolRounds(configuration.maxToolRounds)
    }
}
