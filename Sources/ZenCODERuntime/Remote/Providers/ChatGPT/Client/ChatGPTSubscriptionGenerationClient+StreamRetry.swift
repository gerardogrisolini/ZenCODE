//
//  ChatGPTSubscriptionGenerationClient+StreamRetry.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Retry support of the ChatGPT Subscription prompt loop: classification of
//  stream interruptions, authentication failures and lost continuations, the
//  diagnostics reported when a turn is retried, and the recovery that prepares
//  the session for the retry.
//

import Foundation
import ToolCore
#if canImport(os)
import os
#endif

extension ChatGPTSubscriptionGenerationClient {
    static func continuationReplayFallbackDiagnostic() -> String {
        "ChatGPT Subscription lost the previous response id (the WebSocket "
            + "continuation is no longer available); retrying this turn with a "
            + "full conversation replay."
    }

    static let maxStreamInterruptionRetries = 1

    static func streamInterruptionRetryDiagnostic() -> String {
        "ChatGPT Subscription response was interrupted by a transient transport "
            + "failure; reopening the connection and retrying this turn with "
            + "a full conversation replay."
    }

    static func httpFallbackDiagnostic() -> String {
        "ChatGPT Subscription switched this session from WebSocket to HTTP "
            + "streaming after a recoverable WebSocket backend failure."
    }

    static func shouldRetryStreamInterruption(
        _ error: Error,
        completedRetries: Int
    ) -> Bool {
        guard completedRetries >= 0,
              completedRetries < maxStreamInterruptionRetries else {
            return false
        }
        return isRetryableStreamInterruption(error)
    }

    static func underlyingStreamInterruptionError(_ error: Error) -> Error {
        if let failure = error as?
            ChatGPTSubscriptionResponsesClient.ReplayUnsafeStreamFailure {
            return failure.underlying
        }
        return error
    }

    static func isRetryableStreamInterruption(_ error: Error) -> Bool {
        let error = underlyingStreamInterruptionError(error)
        guard !ChatGPTSubscriptionResponsesClient.isCancellationError(error) else {
            return false
        }
        if let error = error as? RemoteTransportError,
           case let .upgradeRejected(status, _) = error,
           status == 429 {
            // The Responses client already applied its bounded backoff budget.
            // A second full-turn retry would only duplicate the same rate-limit
            // batch and delay the enriched limit error shown to the user.
            return false
        }
        return ChatGPTSubscriptionResponsesClient.isRetryableTransportError(error)
            || isAuthenticationFailure(error)
    }

    /// True when either transport returns an auth-related HTTP status (401/403).
    /// Such failures warrant a forced token refresh.
    static func isAuthenticationFailure(_ error: Error) -> Bool {
        if let error = error as? RemoteTransportError,
           case let .upgradeRejected(status, _) = error {
            return status == 401 || status == 403
        }
        if let error = error as? ChatGPTSubscriptionGenerationError,
           case let .http(status, _) = error {
            return status == 401 || status == 403
        }
        return false
    }

    static func authRefreshDiagnostic() -> String {
        "ChatGPT Subscription returned an authentication error; refreshed "
            + "the access token and will retry."
    }

    static func continuationUnavailableError(
        from error: Error
    ) -> ChatGPTSubscriptionGenerationError? {
        if let error = error as? ChatGPTSubscriptionGenerationError {
            switch error {
            case .continuationUnavailable:
                return error
            case let .http(_, output), let .responseFailed(output):
                guard messageIndicatesContinuationUnavailable(output) else {
                    return nil
                }
                return .continuationUnavailable(output)
            default:
                return nil
            }
        }

        let message = error.localizedDescription
        guard messageIndicatesContinuationUnavailable(message) else {
            return nil
        }
        return .continuationUnavailable(message)
    }

    static func messageIndicatesContinuationUnavailable(_ message: String) -> Bool {
        let normalized = message
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard normalized.contains("previous_response_id")
                || normalized.contains("previous response")
                || normalized.contains("response id")
                || normalized.contains("response_id")
                || normalized.contains("response with id") else {
            return false
        }

        if normalized.contains("unsupported parameter")
            && normalized.contains("previous_response_id") {
            return true
        }

        return normalized.contains("not found")
            || normalized.contains("cannot be found")
            || normalized.contains("could not be found")
            || normalized.contains("not available")
            || normalized.contains("unavailable")
            || normalized.contains("cannot resolve")
            || normalized.contains("could not resolve")
            || normalized.contains("does not exist")
            || normalized.contains("expired")
            || normalized.contains("invalid")
            || normalized.contains("missing")
    }
}

// MARK: - Recovery

extension ChatGPTSubscriptionGenerationClient {
    /// Prepares the turn to send the round again after the request of
    /// `attempt` failed with `error`. Returns when the request must be rebuilt
    /// and sent again; throws when the failure ends the turn.
    func recoverFromStreamFailure(
        _ error: Error,
        of attempt: RoundAttempt,
        turn: PromptTurn,
        state: inout PromptTurnState
    ) async throws {
        if !state.retryState.didRetryWithoutScreenFrame,
           attempt.request.screenAttachment?.isFrame == true,
           Self.isScreenFrameRejectedError(error, isCancelled: Task.isCancelled) {
            // One retry per turn, and from now on the share sends
            // this model a text note instead of its frames.
            state.retryState.didRetryWithoutScreenFrame = true
            RemoteGenerationClient.markScreenImagesUnsupported(
                toolExecutor: toolExecutor,
                sessionID: turn.lease.id
            )
            await turn.onEvent(.diagnostic(
                RemoteGenerationClient.screenFrameRejectedDiagnostic(
                    provider: AgentRemoteProvider.chatGPTSubscriptionDisplayTitle
                )
            ))
            return
        }
        switch Self.streamFailureDecision(
            for: error,
            isCancelled: Task.isCancelled,
            hasContinuationReplay: attempt.request.hasContinuationReplay,
            streamInterruptionRetries: state.retryState.streamInterruptionRetries,
            didRetryAfterContextLimit: state.retryState.didRetryAfterContextLimit
        ) {
        case .rethrow:
            throw error
        case .replayWithoutContinuation:
            // The server no longer has the previous response state
            // (for example the WebSocket died and store=false state
            // expired). Fall back to a full conversation replay:
            // the request payload always carries the whole session.
            try discardContinuation(for: turn.lease)
            await turn.onEvent(.diagnostic(Self.continuationReplayFallbackDiagnostic()))
        case let .retryInterruption(refreshCredentials):
            // Force a refresh before rebuilding the client and
            // retrying on the session's active transport.
            if refreshCredentials {
                try await refreshRejectedCredentials(turn: turn, state: &state)
            }
            // The transport client could not replay after provisional
            // stream callbacks. At this generation boundary, final
            // content and tool calls are still buffered, so discarding
            // the failed accumulator and replaying on a fresh connection
            // cannot duplicate a committed assistant response or tool.
            state.retryState.streamInterruptionRetries += 1
            try discardContinuation(for: turn.lease)
            await turn.onEvent(.diagnostic(Self.streamInterruptionRetryDiagnostic()))
        case .retryAfterContextLimit:
            try await compactAfterContextLimit(error, turn: turn, retryState: &state.retryState)
        }
    }

    /// Renews the credentials the server refused and rebuilds the client with
    /// them. A refresh that fails leaves both as they are, for the retry to
    /// report the refusal; only a cancellation is thrown.
    private func refreshRejectedCredentials(
        turn: PromptTurn,
        state: inout PromptTurnState
    ) async throws {
        do {
            let refreshed = try await ChatGPTSubscriptionAuthService
                .refresh(credentials: state.credentials, accountID: subscriptionAccountID)
            state.credentials = refreshed
            state.client = ChatGPTSubscriptionResponsesClient(
                credentials: refreshed,
                baseURL: state.client.baseURL,
                webSocketPool: webSocketPool
            )
            await turn.onEvent(.diagnostic(Self.authRefreshDiagnostic()))
        } catch {
            if Task.isCancelled
                || ChatGPTSubscriptionResponsesClient.isCancellationError(error) {
                throw error
            }
        }
    }

    /// Compacts the session after the provider refused the request for its
    /// length; throws that `error` when there is nothing left to compact.
    private func compactAfterContextLimit(
        _ error: Error,
        turn: PromptTurn,
        retryState: inout TurnRetryState
    ) async throws {
        guard var latestSession = currentSession(for: turn.lease),
              let result = compactSessionForContextLimitRetry(
                  &latestSession,
                  maxTokens: turn.maxContextWindowTokens,
                  maxOutputTokens: configuration.maxOutputTokens,
                  estimate: retryState.lastRequestEstimate
              ) else {
            await turn.onEvent(.diagnostic(Self.contextLimitRetryUnavailableDiagnostic()))
            throw error
        }
        retryState.didRetryAfterContextLimit = true
        guard mutateSession(for: turn.lease, { $0 = latestSession }) else {
            throw ChatGPTSubscriptionGenerationError.missingSession
        }
        await turn.onEvent(SubscriptionCompactionSupport.contextLimitRetryEvent(from: result))
    }

    /// Makes the next request replay the whole conversation on a transport of
    /// its own.
    func discardContinuation(for lease: SessionLease) throws {
        guard mutateSession(for: lease, { session in
            resetContinuationAndTransport(session: &session)
        }) else {
            throw ChatGPTSubscriptionGenerationError.missingSession
        }
    }
}
