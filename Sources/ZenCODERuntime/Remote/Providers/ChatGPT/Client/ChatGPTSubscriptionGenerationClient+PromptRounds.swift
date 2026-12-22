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
