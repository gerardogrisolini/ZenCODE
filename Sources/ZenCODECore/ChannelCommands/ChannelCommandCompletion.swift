//
//  ChannelCommandCompletion.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The completion of slash commands and of the leading shared-chat `@mention`
//  in a draft, shared by the terminal's prompt editor and the macOS app's
//  composer: each projects the rows into its own suggestion type.
//

/// One row of the completion menu: a command, one of its arguments, or a
/// guide that names what a slot expects.
public struct ChannelCommandSuggestion: Sendable, Equatable {
    /// The text that replaces the token under the cursor: the full `/command`
    /// or `@handle `, or the bare argument (`save` for `/sessions save`).
    public let command: String
    /// The short description shown next to it.
    public let summary: String
    /// The row still needs an operand: accepting it types a separator instead
    /// of sending an incomplete line.
    public let requiresArgument: Bool
    /// A guide row (`<minute>`, `<prompt>`, …) only names what the slot
    /// expects: it is listed and selected like any other row but never
    /// inserted, so accepting it leaves the draft as typed.
    public let isGuide: Bool

    public init(
        command: String,
        summary: String,
        requiresArgument: Bool = false,
        isGuide: Bool = false
    ) {
        self.command = command
        self.summary = summary
        self.requiresArgument = requiresArgument
        self.isGuide = isGuide
    }
}

/// Matching and acceptance of slash commands, of their arguments, and of the
/// leading shared-chat `@mention` in a draft:
///
/// - Only a single-line draft that holds no whitespace other than literal
///   spaces is completed.
/// - The token under the cursor is matched up to the cursor, and accepting a
///   row replaces the whole token (editing `/fea|ture` matches `/fea` and
///   still replaces `/feature`).
/// - A draft that starts with `/` completes the command in its leading token
///   and the command's first argument after it, from a static catalog
///   (``argumentSuggestions(for:includingTerminalOnly:)``), for commands the
///   operator can run only. Later slots are completed only for `/cron`, whose
///   operands form a small static grammar, and for the free-form focus of
///   `/review`, whose every word keeps its `<focus>` guide; the later operands
///   of every other command are free-form ids, paths or text.
/// - The leading `@name` token completes a mention, which mirrors the
///   shared-chat router grammar exactly.
/// - Matching is case-sensitive, with the exact match first.
public enum ChannelCommandCompletion {
    /// What the cursor is completing.
    public enum Kind: Equatable, Sendable {
        /// The leading `/command` token.
        case command
        /// The first argument of `command`, i.e. its subcommand slot.
        case argument(command: String)
        /// A slot after the first argument of a command with a static later
        /// vocabulary (`/cron`, and the focus guide of `/review`). The arguments
        /// already typed before the token under the cursor travel with it,
        /// because what a slot means depends on them.
        case laterArgument(command: String, precedingArguments: [String])
        /// The leading `@name` token of the draft.
        case mention
    }

    /// The token under the cursor.
    ///
    /// The prefix is measured up to the cursor while the replacement covers
    /// the whole token, otherwise the accepted completion would leave the old
    /// suffix behind.
    public struct Token: Equatable, Sendable {
        public let kind: Kind
        /// The characters of the draft replaced when a row is accepted.
        let replacementRange: Range<Int>
        /// The token between its start and the cursor, used for matching.
        public let prefix: String
    }

    /// The draft after accepting a row.
    public struct Acceptance: Equatable, Sendable {
        /// The new draft.
        public let buffer: [Character]
        /// The cursor in ``buffer``, in characters.
        public let cursor: Int
        /// Whether the line is complete, so a key that sends (Enter, Return)
        /// may send it. `false` when the row still needs an operand and the
        /// cursor waits after a separator.
        public let isComplete: Bool
    }

    /// Classifies the token under the cursor; `nil` when nothing is completed
    /// there.
    ///
    /// A shared-chat mention is the leading token only: leading spaces are
    /// harmless because the router trims them, but a mention after prose, or a
    /// cursor in a later token, completes nothing, because the router would
    /// treat the accepted result as ordinary coordinator text.
    ///
    /// - Parameter cursor: The cursor in `buffer`, in characters; `nil` is the
    ///   end of the buffer.
    public static func token(in buffer: [Character], cursor: Int?) -> Token? {
        guard !buffer.contains("\n"),
              !buffer.contains(where: { $0.isWhitespace && $0 != " " }) else {
            return nil
        }

        let cursor = min(max(0, cursor ?? buffer.count), buffer.count)
        if let mention = mentionToken(in: buffer, cursor: cursor) {
            return mention
        }
        guard buffer.first == "/" else {
            return nil
        }
        let commandEnd = buffer.firstIndex(of: " ") ?? buffer.count
        if cursor <= commandEnd {
            return Token(kind: .command, replacementRange: 0..<commandEnd, prefix: String(buffer[0..<cursor]))
        }

        var start = cursor
        while start > commandEnd, buffer[start - 1] != " " {
            start -= 1
        }
        var end = cursor
        while end < buffer.count, buffer[end] != " " {
            end += 1
        }

        let command = String(buffer[0..<commandEnd])
        let precedingArguments = buffer[commandEnd..<start]
            .split(separator: " ")
            .map { String($0) }
        let prefix = String(buffer[start..<cursor])
        guard precedingArguments.isEmpty else {
            // Later slots depend on the arguments before them, which only a
            // command with its own static vocabulary can interpret; every other
            // command stops at its subcommand slot, exactly as the dispatcher
            // offers nothing deeper to complete.
            guard completesLaterArguments(of: command) else {
                return nil
            }
            return Token(
                kind: .laterArgument(command: command, precedingArguments: precedingArguments),
                replacementRange: start..<end,
                prefix: prefix
            )
        }
        return Token(kind: .argument(command: command), replacementRange: start..<end, prefix: prefix)
    }

    /// The rows for `token`, ordered with the exact matches first so that
    /// Enter never picks a longer neighbour of a complete command.
    ///
    /// Command and mention rows are elements of `commands` (`/command` and
    /// `@handle ` entries); argument rows come from the catalog and are
    /// offered only after a command among `commands`, so a hidden command
    /// never leaks through its arguments.
    ///
    /// - Parameter includingTerminalOnly: Whether the arguments only the
    ///   terminal runs are offered.
    public static func matches(
        for token: Token,
        in commands: [ChannelCommandSuggestion],
        includingTerminalOnly: Bool
    ) -> [ChannelCommandSuggestion] {
        switch token.kind {
        case .command:
            guard !token.prefix.isEmpty else {
                return []
            }
            return ordered(commands.filter { $0.command.hasPrefix("/") }, prefix: token.prefix, command: \.command)
        case .mention:
            return ordered(commands.filter { $0.command.hasPrefix("@") }, prefix: token.prefix, command: \.command)
        case let .argument(command):
            guard commands.contains(where: { $0.command == command }) else {
                return []
            }
            // A guide row is a placeholder such as `<focus>` that the typed
            // prefix must not filter out. It follows the matching values, so
            // Enter still accepts a value the prefix matches.
            let arguments = argumentSuggestions(for: command, includingTerminalOnly: includingTerminalOnly)
            return ordered(arguments.filter { !$0.isGuide }, prefix: token.prefix, command: \.command)
                + arguments.filter(\.isGuide)
        case let .laterArgument(command, precedingArguments):
            // Same guard as above. The catalog matches the prefix itself and
            // returns the final list: its guide rows are placeholders such as
            // `<minute>` that the typed prefix must not filter out.
            guard commands.contains(where: { $0.command == command }) else {
                return []
            }
            return laterArgumentSuggestions(
                for: command,
                precedingArguments: precedingArguments,
                prefix: token.prefix
            )
        }
    }

    /// The candidates whose `command` starts with `prefix`, in their order,
    /// with the exact matches first.
    public static func ordered<Candidate>(
        _ candidates: [Candidate],
        prefix: String,
        command: (Candidate) -> String
    ) -> [Candidate] {
        let matches = candidates.filter { command($0).hasPrefix(prefix) }
        let exactMatches = matches.filter { command($0) == prefix }
        guard !exactMatches.isEmpty else {
            return matches
        }
        return exactMatches + matches.filter { command($0) != prefix }
    }

    /// Replaces `token` in `buffer` with `replacement` and moves the cursor
    /// after it.
    ///
    /// A row that requires an argument is complete only when an operand
    /// already follows it, and is then left as typed: the cursor never moves
    /// into or overwrites that operand. Otherwise the cursor waits after a
    /// separator. Any other row is complete. A guide row is never inserted:
    /// the caller does not accept it.
    public static func accept(
        _ replacement: String,
        requiresArgument: Bool,
        for token: Token,
        in buffer: [Character]
    ) -> Acceptance {
        var buffer = buffer
        let replacement = Array(replacement)
        buffer.replaceSubrange(token.replacementRange, with: replacement)
        var cursor = token.replacementRange.lowerBound + replacement.count
        guard requiresArgument, !hasArgument(in: buffer, after: cursor) else {
            return Acceptance(buffer: buffer, cursor: cursor, isComplete: true)
        }
        if cursor >= buffer.count || buffer[cursor] != " " {
            buffer.insert(" ", at: cursor)
        }
        cursor += 1
        return Acceptance(buffer: buffer, cursor: cursor, isComplete: false)
    }

    // MARK: - Helpers

    private static func mentionToken(in buffer: [Character], cursor: Int) -> Token? {
        var start = cursor
        while start > 0, buffer[start - 1] != " " {
            start -= 1
        }
        let firstTokenStart = buffer.firstIndex { $0 != " " } ?? buffer.count
        guard start == firstTokenStart, start < buffer.count, buffer[start] == "@" else {
            return nil
        }
        var end = cursor
        while end < buffer.count, buffer[end] != " " {
            end += 1
        }
        return Token(kind: .mention, replacementRange: start..<end, prefix: String(buffer[start..<cursor]))
    }

    /// Whether an operand follows `index`, with the literal-space grammar of
    /// the slash-command dispatcher.
    private static func hasArgument(in buffer: [Character], after index: Int) -> Bool {
        let start = min(max(0, index), buffer.count)
        guard start < buffer.count, buffer[start] == " " else {
            return false
        }
        return buffer[(start + 1)...].contains { $0 != " " }
    }
}
