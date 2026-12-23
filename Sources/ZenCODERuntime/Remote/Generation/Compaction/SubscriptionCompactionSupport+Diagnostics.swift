//
//  SubscriptionCompactionSupport+Diagnostics.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

extension SubscriptionCompactionSupport {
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
