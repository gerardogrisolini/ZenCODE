//
//  ChatSessionController+SavedSessionHelpers.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

extension ChatSessionController {
    // MARK: - Saved-session helpers

    /// The conversation a saved session presents: its transcript, or for a
    /// session saved before transcripts were kept its history, preceded by
    /// the compacted context summary when its prompt holds one.
    nonisolated static func savedSessionDisplayHistory(
        _ savedSession: TerminalSavedSession
    ) -> [AgentRuntimeMessage] {
        if let transcriptHistory = savedSession.transcriptHistory {
            return transcriptHistory
        }

        guard let compactedSummary = compactionSummaryDisplayText(
            from: savedSession.systemPrompt
        ) else {
            return savedSession.history
        }

        return [
            AgentRuntimeMessage(
                role: .assistant,
                content: compactedSummary
            )
        ] + savedSession.history
    }

    private nonisolated static func compactionSummaryDisplayText(
        from systemPrompt: String?
    ) -> String? {
        guard let systemPrompt,
              let summaryRange = systemPrompt.range(
                of: AgentConversationCompactionSupport.memorySummaryHeader
              ) else {
            return nil
        }
        let summary = String(systemPrompt[summaryRange.lowerBound...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty else {
            return nil
        }
        return """
        Restored compacted context:

        \(summary)
        """
    }

    /// Derives a session name from the first user prompt in a message list.
    /// Used when `/sessions save` runs without an active saved session so a new
    /// snapshot is named after what the user first asked instead of failing.
    package nonisolated static func derivedSessionName(
        fromFirstPromptIn messages: [AgentRuntimeMessage]
    ) -> String? {
        guard let firstPrompt = messages.first(where: { $0.role == .user })?.content else {
            return nil
        }
        return derivedSessionName(fromFirstPrompt: firstPrompt)
    }

    /// Reduces a raw prompt to a concise single-line session name, truncating at
    /// a word boundary when it exceeds `limit`. Returns nil for blank prompts.
    nonisolated static func derivedSessionName(fromFirstPrompt prompt: String) -> String? {
        let singleLine = prompt
            .replacingOccurrences(of: "\n", with: " ")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !singleLine.isEmpty else {
            return nil
        }
        guard singleLine.count > 40 else {
            return singleLine
        }

        let truncated = String(singleLine.prefix(40))
        if let lastSpace = truncated.lastIndex(of: " ") {
            let wordBounded = String(truncated[..<lastSpace])
                .trimmingCharacters(in: .whitespaces)
            if !wordBounded.isEmpty {
                return wordBounded
            }
        }
        return truncated.trimmingCharacters(in: .whitespaces)
    }

    /// The tool selection a saved session records: the selected keys, sorted.
    nonisolated static func selectedToolSelectionNames(
        _ selectedToolKeys: Set<String>
    ) -> [String] {
        selectedToolKeys.sorted()
    }

    /// The cache key of a saved session whose runtime snapshot has none.
    nonisolated static func savedSessionCacheKey(
        name: String,
        workingDirectory: URL
    ) -> String {
        let stem = TerminalSessionStore.filenameStem(for: name)
        let projectKey = TerminalSessionStore.projectKey(for: workingDirectory)
        return "terminal:\(projectKey):session:\(stem)"
    }
}
