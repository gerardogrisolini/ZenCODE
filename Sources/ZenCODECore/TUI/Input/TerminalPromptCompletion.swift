//
//  TerminalPromptCompletion.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

/// The terminal editor's side of ``ChannelCommandCompletion``: the token under
/// the cursor and its rows, projected into the terminal's
/// ``TerminalCommandSuggestion`` (a guide row is an `isHint` row). The
/// terminal offers every argument of the catalog, the terminal-only ones
/// included.
enum TerminalPromptCompletion {
    /// Classifies the token under the cursor; `nil` when nothing is completed
    /// there.
    static func completion(
        buffer: [Character],
        cursorIndex: Int
    ) -> ChannelCommandCompletion.Token? {
        ChannelCommandCompletion.token(in: buffer, cursor: cursorIndex)
    }

    /// Suggestions for the token under the cursor, ordered with exact matches
    /// first so `Enter` never picks a longer neighbour of a complete command.
    static func matches(
        buffer: [Character],
        cursorIndex: Int,
        commands: [TerminalCommandSuggestion]
    ) -> [TerminalCommandSuggestion] {
        guard let token = completion(buffer: buffer, cursorIndex: cursorIndex) else {
            return []
        }
        return ChannelCommandCompletion.matches(
            for: token,
            in: commands.map(ChannelCommandSuggestion.init),
            includingTerminalOnly: true
        )
        .map(TerminalCommandSuggestion.init)
    }
}

extension TerminalCommandSuggestion {
    init(_ suggestion: ChannelCommandSuggestion) {
        self.init(
            command: suggestion.command,
            summary: suggestion.summary,
            requiresArgument: suggestion.requiresArgument,
            isHint: suggestion.isGuide
        )
    }
}

extension ChannelCommandSuggestion {
    init(_ suggestion: TerminalCommandSuggestion) {
        self.init(
            command: suggestion.command,
            summary: suggestion.summary,
            requiresArgument: suggestion.requiresArgument,
            isGuide: suggestion.isHint
        )
    }
}
