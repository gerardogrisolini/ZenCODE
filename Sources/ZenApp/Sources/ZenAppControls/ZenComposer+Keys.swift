//
//  ZenComposer+Keys.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import SwiftUI
import ZenCODECore

extension ZenComposer {
    // MARK: - Keys

    func handleReturn(modifiers: EventModifiers) -> KeyPress.Result {
        let highlighted = navigator.highlighted(in: visibleSuggestions)
        // A guide row (`<prompt>`, …) is never inserted: Return over it sends
        // the draft as typed, like the terminal editor.
        switch ZenComposerLogic.returnAction(
            modifiers: modifiers,
            hasSuggestion: highlighted.map { !$0.isGuide } ?? false,
            hasMarkedText: ZenComposerLogic.focusedInputHasMarkedText()
        ) {
        case .insertNewline:
            insertNewline()
        case .acceptSuggestion:
            if let highlighted {
                accept(highlighted, submitting: true)
            }
        case .passThrough:
            // The input method commits its composition; `.onSubmit` stays
            // the fallback of a real submission.
            return .ignored
        case .submit:
            submitIfPossible()
        }
        return .handled
    }

    func handleVerticalKey(delta: Int, modifiers: EventModifiers) -> KeyPress.Result {
        // The input method's candidate window owns ↑ and ↓ while it composes.
        guard !ZenComposerLogic.focusedInputHasMarkedText() else { return .ignored }
        // An open reader scrolls its message, over the suggestions too.
        if readerConsumes(delta < 0 ? .upArrow : .downArrow, modifiers: modifiers) {
            return .handled
        }
        let matches = visibleSuggestions
        if !matches.isEmpty {
            navigator.move(by: delta, count: matches.count)
            return .handled
        }

        let isRecalling = recalledDraft != nil && recalledDraft == draft
        guard isRecalling || ZenComposerLogic.cursorIsOnBoundaryLine(
            draft,
            selection: selectedRange,
            movingUp: delta < 0
        ) else {
            return .ignored
        }

        let recalled = delta < 0 ? actions.historyPrevious() : actions.historyNext()
        guard recalled else {
            return isRecalling ? .handled : .ignored
        }
        // The binding reads the owner's draft, already replaced by the recall.
        let current = draft
        recalledDraft = current
        selection = TextSelection(insertionPoint: current.endIndex)
        return .handled
    }

    /// ←, →, Home and End: the reader's when it consumes them, otherwise the
    /// field's (cursor moves, selection).
    func handleReaderKey(_ key: KeyEquivalent, modifiers: EventModifiers) -> KeyPress.Result {
        guard !ZenComposerLogic.focusedInputHasMarkedText() else { return .ignored }
        return readerConsumes(key, modifiers: modifiers) ? .handled : .ignored
    }

    /// Offers a reader key to the owner: `true` when it consumed it.
    private func readerConsumes(_ key: KeyEquivalent, modifiers: EventModifiers) -> Bool {
        guard let readerKey = ZenComposerLogic.readerKey(for: key, modifiers: modifiers) else {
            return false
        }
        return actions.readerKey(readerKey)
    }

    func handleTab() -> KeyPress.Result {
        guard !ZenComposerLogic.focusedInputHasMarkedText(),
              let suggestion = navigator.highlighted(in: visibleSuggestions) else {
            return .ignored
        }
        accept(suggestion, submitting: false)
        return .handled
    }

    func handleEscape() -> KeyPress.Result {
        // Esc while an input method composes cancels the composition.
        guard !ZenComposerLogic.focusedInputHasMarkedText() else { return .ignored }
        guard !visibleSuggestions.isEmpty else {
            // Let the window's Esc handle it: it denies a waiting tool
            // consent, otherwise it stops the turn.
            return .ignored
        }
        navigator.dismiss(draft: draft)
        return .handled
    }

    // MARK: - Editing

    var selectedRange: Range<String.Index>? {
        guard case let .selection(range)? = selection?.indices else {
            return nil
        }
        return range
    }

    /// Accepts a suggestion for the token under the cursor. `submitting` is
    /// Return: a mention never submits, whatever the key.
    func accept(_ suggestion: ZenSuggestionRow, submitting: Bool) {
        guard let acceptance = suggestion.accept(
            in: draft,
            cursor: cursor,
            submitting: submitting
        ) else {
            return
        }
        draft = acceptance.draft
        let text = acceptance.draft
        selection = TextSelection(insertionPoint: text.index(text.startIndex, offsetBy: acceptance.cursor))
        if acceptance.submits {
            submitIfPossible()
        }
    }

    private func insertNewline() {
        guard isEnabled else { return }
        let edit = ZenComposerLogic.insertingNewline(into: draft, replacing: selectedRange)
        draft = edit.text
        selection = TextSelection(insertionPoint: edit.cursor)
    }

    func submitIfPossible() {
        guard isEnabled, ZenComposerLogic.canSend(draft: draft) else { return }
        recalledDraft = nil
        actions.submit()
    }
}
