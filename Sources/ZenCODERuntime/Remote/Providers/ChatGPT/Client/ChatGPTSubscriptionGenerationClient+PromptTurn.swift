//
//  ChatGPTSubscriptionGenerationClient+PromptTurn.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 22/12/26.
//

import Foundation
import ToolCore

extension ChatGPTSubscriptionGenerationClient {
    /// What every request of one prompt turn shares, fixed when the turn opens.
    struct PromptTurn {
        let lease: SessionLease
        /// The model with its provider prefix, as the response reports it.
        let modelLLMID: String
        /// The model as the provider names it.
        let modelID: String
        let promptCacheKey: String
        /// The transport session ID the turn started with; a transport reset
        /// replaces it on the session.
        let chatGPTSessionID: String
        let httpFallbackScopeID: String
        let reasoningEffort: String?
        let maxContextWindowTokens: Int?
        let onEvent: @Sendable (DirectAgentEvent) async -> Void
    }

    /// What one prompt turn accumulates and replaces over its rounds.
    struct PromptTurnState {
        var credentials: CodexAgentCredentials
        var client: ChatGPTSubscriptionResponsesClient
        var accumulatedText = ""
        var generationStats: [RemoteGenerationStats] = []
        var retryState = TurnRetryState()
    }

    /// Appends the prompt to the session, created when missing, and leases the
    /// session for the turn.
    func recordPrompt(
        _ prompt: String,
        attachments: [AgentRuntimeAttachment],
        sessionID: String
    ) throws -> SessionLease {
        if sessions[sessionID] == nil {
            guard !MemoryConsolidationContext.isIsolated else { throw CancellationError() }
            createSession(
                id: sessionID,
                cwd: configuration.workingDirectory.path,
                systemPrompt: nil
            )
        }
        guard var session = sessions[sessionID] else {
            throw ChatGPTSubscriptionGenerationError.missingSession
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
        // This is the first durable turn mutation; it must precede credential
        // loading so concurrent compaction sees it and close invalidates the
        // in-flight operation rather than allowing it to restore the session.
        sessions[sessionID] = session
        guard let lease = sessionLease(for: sessionID) else {
            throw ChatGPTSubscriptionGenerationError.missingSession
        }
        return lease
    }

    /// Loads the credentials, announces the model, and settles the cache and
    /// transport identities of the turn whose prompt `lease` already holds.
    func openPromptTurn(
        lease: SessionLease,
        loadCredentials: @Sendable () async throws -> CodexAgentCredentials,
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> (turn: PromptTurn, state: PromptTurnState) {
        let credentials = try await loadCredentials()
        guard currentSession(for: lease) != nil else {
            throw ChatGPTSubscriptionGenerationError.missingSession
        }
        let modelLLMID = modelLLMID()
        let modelID = RemoteSubscriptionModelID.modelID(fromLLMID: modelLLMID, prefix: "chatgpt")
        await onEvent(.modelLoaded(AgentRemoteProvider.chatGPTSubscriptionDisplayTitle + " · " + modelID))
        guard let session = currentSession(for: lease) else {
            throw ChatGPTSubscriptionGenerationError.missingSession
        }
        let sessionIdentity = SessionIdentity(configuration: RequestConfiguration(
            modelID: modelLLMID,
            workingDirectory: session.cwd,
            systemPrompt: session.systemPrompt ?? "",
            sessionKey: session.cacheKey?.nilIfBlank ?? session.id,
            connectionScopeID: connectionScopeID,
            history: [],
            allowedToolNames: session.allowedToolNames,
            thinkingSelection: session.thinkingSelection,
            appMode: configuration.appMode,
            subscriptionAccountID: replayAccountID
        ))
        // Keep cache routing stable across transport resets. The WebSocket ID
        // may rotate after a failure, but the canonical identity must not.
        let proposedPromptCacheKey = promptCacheKey(for: sessionIdentity) ?? UUID().uuidString
        let promptCacheKey = storePromptCacheKey(
            proposedPromptCacheKey,
            for: sessionIdentity
        )
        let chatGPTSessionID = session.chatGPTSessionID ?? promptCacheKey
        guard mutateSession(for: lease, { session in
            if session.chatGPTSessionID == nil {
                session.chatGPTSessionID = chatGPTSessionID
            }
        }) else {
            throw ChatGPTSubscriptionGenerationError.missingSession
        }

        let turn = PromptTurn(
            lease: lease,
            modelLLMID: modelLLMID,
            modelID: modelID,
            promptCacheKey: promptCacheKey,
            chatGPTSessionID: chatGPTSessionID,
            httpFallbackScopeID: Self.httpFallbackScopeID(for: lease),
            reasoningEffort: session.thinkingSelection.flatMap {
                Self.chatGPTReasoningEffort(
                    for: $0,
                    catalogLevels: configuration.generationParameterOverrides.subscriptionReasoningLevels
                )
            },
            maxContextWindowTokens: resolvedContextWindowTokenLimit(),
            onEvent: onEvent
        )
        let state = PromptTurnState(
            credentials: credentials,
            client: ChatGPTSubscriptionResponsesClient(
                credentials: credentials,
                webSocketPool: webSocketPool
            )
        )
        return (turn, state)
    }
}
