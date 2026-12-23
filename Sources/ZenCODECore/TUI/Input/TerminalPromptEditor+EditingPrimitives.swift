//
//  TerminalPromptEditor+EditingPrimitives.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation

extension TerminalPromptEditor {
    // MARK: - Editing primitives

    mutating func insert(_ characters: [Character]) -> TerminalPromptEditorEffect {
        guard !characters.isEmpty else {
            return .ignored
        }
        buffer.insert(contentsOf: characters, at: cursorIndex)
        cursorIndex += characters.count
        didEditBuffer()
        return .changed
    }

    /// Any edit ends history navigation, invalidates the preferred column and
    /// brings a dismissed completion menu back for the new revision.
    mutating func didEditBuffer() {
        preferredVisualColumn = nil
        historyIndex = nil
        // A new draft revision can produce a different ordered match list.
        // Always restart from its first suggestion rather than letting a
        // numeric position accidentally select a different command.
        suggestionIndex = 0
        areSuggestionsDismissed = false
    }

    mutating func moveCursor(to index: Int) {
        let boundedIndex = min(max(0, index), buffer.count)
        if cursorIndex != boundedIndex {
            cursorIndex = boundedIndex
            // Completion is contextual to the token at the cursor. Moving it
            // therefore starts selection deterministically at the first match.
            suggestionIndex = 0
        }
        preferredVisualColumn = nil
    }

    mutating func submit(
        context: TerminalPromptEditorContext
    ) -> TerminalPromptEditorEffect {
        if context.supportsCompletions,
           let effect = acceptSuggestion(submitWhenComplete: true, context: context) {
            return effect
        }

        return submitCurrentBuffer()
    }

    private mutating func submitCurrentBuffer() -> TerminalPromptEditorEffect {
        let line = String(buffer)
        clearDraft()
        return .submitted(line)
    }

    private mutating func clearDraft() {
        buffer.removeAll()
        cursorIndex = 0
        preferredVisualColumn = nil
        historyIndex = nil
        draftBeforeHistory.removeAll()
        suggestionIndex = 0
        areSuggestionsDismissed = false
    }

    mutating func cancel(
        context: TerminalPromptEditorContext
    ) -> TerminalPromptEditorEffect {
        if context.isProcessing || context.isSpeaking {
            return .cancelRequested
        }
        // Hiding the menu is the least destructive reading of `Esc` while
        // completions are on screen, so it wins over clearing the draft.
        if !visibleSuggestions(context: context).isEmpty {
            areSuggestionsDismissed = true
            return .changed
        }
        guard context.clearsDraftOnCancel else {
            return .ignored
        }
        clearDraft()
        return .changed
    }

    // MARK: - Completions

    /// Replaces the token under the cursor with the selected completion
    /// (``ChannelCommandCompletion/accept(_:requiresArgument:for:in:)``) and
    /// sends the line when `submitWhenComplete` and the line is complete.
    ///
    /// Returns `nil` when no menu is on screen or when the selected row is a
    /// guide (`isHint`), so the caller can fall through to the ordinary meaning
    /// of the key: Tab does nothing and Enter sends the line as typed. A guide
    /// is never inserted, and nothing is mutated before that check.
    mutating func acceptSuggestion(
        submitWhenComplete: Bool,
        context: TerminalPromptEditorContext
    ) -> TerminalPromptEditorEffect? {
        let matches = visibleSuggestions(context: context)
        guard !matches.isEmpty,
              let token = TerminalPromptCompletion.completion(
                  buffer: buffer,
                  cursorIndex: cursorIndex
              ) else {
            return nil
        }

        let boundedIndex = min(max(0, suggestionIndex), matches.count - 1)
        let suggestion = matches[boundedIndex]
        guard !suggestion.isHint else {
            return nil
        }
        let acceptance = ChannelCommandCompletion.accept(
            suggestion.command,
            requiresArgument: suggestion.requiresArgument,
            for: token,
            in: buffer
        )
        buffer = acceptance.buffer
        cursorIndex = acceptance.cursor
        preferredVisualColumn = nil
        historyIndex = nil
        draftBeforeHistory.removeAll()
        suggestionIndex = 0
        areSuggestionsDismissed = false

        guard submitWhenComplete, acceptance.isComplete else {
            return .changed
        }
        return submitCurrentBuffer()
    }

    mutating func reconcileSuggestionSelection(
        context: TerminalPromptEditorContext
    ) {
        let matches = visibleSuggestions(context: context)
        guard !matches.isEmpty else {
            suggestionIndex = 0
            return
        }
        suggestionIndex = min(max(0, suggestionIndex), matches.count - 1)
    }
}
