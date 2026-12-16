//
//  ZenCommandSuggestions.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Slash-command suggestions of the composer, matched and completed by the
//  completion the terminal UI's prompt editor shares
//  (`ChannelCommandCompletion`).
//

import Foundation
import SwiftUI
import ZenAppTheme
import ZenCODECore

/// Matching and completion of slash commands and of their arguments in the
/// composer draft, with the rules of the terminal editor
/// (``ChannelCommandCompletion``): the token under the cursor is matched up to
/// the cursor, accepting a row replaces the whole token, and the arguments
/// come from the shared catalog, for commands the operator can run only.
///
/// The app leaves out the arguments only the terminal runs
/// (`/sessions tree`, `/sessions branches`, `/sessions checkpoint`,
/// `/tools logs`). A guide row (``ChannelCommandSuggestion/isGuide``, such as
/// `<minute>`) names what a slot expects and is never inserted: accepting it
/// does nothing, and Return over it sends the draft as typed, like the
/// terminal editor.
public enum ZenCommandSuggestions {
    /// The draft after accepting a suggestion.
    struct Acceptance: Equatable, Sendable {
        /// The new draft.
        let draft: String
        /// The cursor in `draft`, in characters.
        let cursor: Int
        /// Whether the draft is sent as well: Return on a suggestion that is
        /// complete as typed.
        let submits: Bool
    }

    /// The suggestions for the slash command or argument under the cursor,
    /// ordered with the exact matches first (so Return never picks a longer
    /// neighbour of a complete command).
    ///
    /// Command suggestions are the elements of `commands`; argument
    /// suggestions carry the bare argument in
    /// ``ChannelCommandSuggestion/command`` (`save` for `/sessions save`) and
    /// are offered only after a command among `commands`, so a hidden command
    /// never leaks through its arguments.
    ///
    /// - Parameter cursor: The cursor in `draft`, in characters; `nil` is
    ///   the end of the draft.
    public static func matches(
        for draft: String,
        cursor: Int? = nil,
        in commands: [ChatCommandDescriptor]
    ) -> [ChannelCommandSuggestion] {
        guard let token = commandToken(in: Array(draft), cursor: cursor) else {
            return []
        }
        return ChannelCommandCompletion.matches(
            for: token,
            in: commands.map(suggestion(for:)),
            includingTerminalOnly: false
        )
    }

    /// Accepts `suggestion` for the token under the cursor
    /// (``ChannelCommandCompletion/accept(_:requiresArgument:for:in:)``): the
    /// token is replaced and the cursor follows it. The draft is sent when
    /// `submitting` (Return) and the line is complete; Tab and a click only
    /// complete.
    ///
    /// `nil` when no slash command is being completed, or when `suggestion`
    /// is a guide row, which is never inserted.
    static func accept(
        _ suggestion: ChannelCommandSuggestion,
        in draft: String,
        cursor: Int? = nil,
        submitting: Bool
    ) -> Acceptance? {
        guard !suggestion.isGuide else {
            return nil
        }
        let buffer = Array(draft)
        guard let token = commandToken(in: buffer, cursor: cursor) else {
            return nil
        }
        let acceptance = ChannelCommandCompletion.accept(
            suggestion.command,
            requiresArgument: suggestion.requiresArgument,
            for: token,
            in: buffer
        )
        return Acceptance(
            draft: String(acceptance.buffer),
            cursor: acceptance.cursor,
            submits: submitting && acceptance.isComplete
        )
    }

    /// The slash-command token under the cursor; `nil` when none is completed
    /// there (a leading `@mention` is ``ZenMentionSuggestions``').
    private static func commandToken(in buffer: [Character], cursor: Int?) -> ChannelCommandCompletion.Token? {
        guard let token = ChannelCommandCompletion.token(in: buffer, cursor: cursor),
              token.kind != .mention else {
            return nil
        }
        return token
    }

    /// The row of a command of the menu.
    private static func suggestion(for descriptor: ChatCommandDescriptor) -> ChannelCommandSuggestion {
        ChannelCommandSuggestion(
            command: descriptor.command,
            summary: descriptor.summary,
            requiresArgument: descriptor.requiresArgument
        )
    }
}

/// Keyboard state of the suggestion list: the highlighted row and the draft
/// for which Esc dismissed the list.
///
/// Like the terminal editor, every edit and every cursor move restarts from
/// the first suggestion, an edit brings a dismissed list back, and ↑/↓ wrap
/// around.
struct ZenSuggestionNavigator: Equatable {
    private(set) var highlightedIndex = 0
    private(set) var dismissedDraft: String?

    /// Whether Esc dismissed the list for this exact draft.
    func isDismissed(for draft: String) -> Bool {
        dismissedDraft == draft
    }

    /// Esc: hides the list until the draft changes.
    mutating func dismiss(draft: String) {
        dismissedDraft = draft
    }

    /// Any edit of the draft.
    mutating func draftChanged(to draft: String) {
        highlightedIndex = 0
        if dismissedDraft != draft {
            dismissedDraft = nil
        }
    }

    /// The cursor moved: completion follows the token at the cursor, so the
    /// highlight restarts from the first suggestion (a dismissed list stays
    /// hidden, like the terminal editor).
    mutating func cursorMoved() {
        highlightedIndex = 0
    }

    /// ↑ (`-1`) or ↓ (`+1`), wrapping around `count` rows.
    mutating func move(by delta: Int, count: Int) {
        guard count > 0 else {
            highlightedIndex = 0
            return
        }
        highlightedIndex = ((highlightedIndex + delta) % count + count) % count
    }

    /// The highlighted row clamped to `count` rows.
    func boundedIndex(count: Int) -> Int {
        guard count > 0 else { return 0 }
        return min(max(0, highlightedIndex), count - 1)
    }

    /// The highlighted row of `matches` (command suggestions or
    /// ``ZenSuggestionRow``s), `nil` when there is none.
    func highlighted<Row>(in matches: [Row]) -> Row? {
        guard !matches.isEmpty else { return nil }
        return matches[boundedIndex(count: matches.count)]
    }
}

/// The glass list of suggestions shown above the composer field: the slash
/// command or the `@mention` in the accent color, its summary in the
/// suggestion color.
struct ZenCommandSuggestionList: View {
    @Environment(\.zenPalette) private var palette
    let matches: [ZenSuggestionRow]
    let highlightedIndex: Int
    let monospaced: Bool
    let onSelect: (Int) -> Void

    private static let rowHeight: CGFloat = 26
    private static let maximumVisibleRows = 6

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(matches.enumerated()), id: \.offset) { index, suggestion in
                        row(suggestion, isHighlighted: index == highlightedIndex)
                            .id(index)
                            .onTapGesture { onSelect(index) }
                    }
                }
                .padding(6)
            }
            .scrollIndicators(.automatic)
            .frame(height: listHeight)
            .onChange(of: highlightedIndex) { _, newValue in
                proxy.scrollTo(newValue)
            }
        }
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
        .accessibilityLabel(accessibilityLabel)
    }

    /// The list is either all commands or all mentions.
    private var accessibilityLabel: String {
        matches.first?.isMention == true ? "Mention suggestions" : "Command suggestions"
    }

    private var listHeight: CGFloat {
        CGFloat(min(matches.count, Self.maximumVisibleRows)) * Self.rowHeight + 12
    }

    private func row(_ suggestion: ZenSuggestionRow, isHighlighted: Bool) -> some View {
        HStack(spacing: 10) {
            Text(suggestion.title)
                .font(monospaced ? ZenFonts.monoSmall : .callout.weight(.medium))
                .foregroundStyle(palette.accent)
            Text(suggestion.summary)
                .font(.callout)
                .foregroundStyle(palette.suggestion)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: Self.rowHeight)
        .background {
            if isHighlighted {
                RoundedRectangle(cornerRadius: 8)
                    .fill(palette.accent.opacity(0.18))
            }
        }
        .contentShape(Rectangle())
        .accessibilityAddTraits(isHighlighted ? .isSelected : [])
    }
}
