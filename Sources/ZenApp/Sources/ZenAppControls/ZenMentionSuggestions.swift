//
//  ZenMentionSuggestions.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Shared-chat `@mention` suggestions of the composer, matched and completed
//  by the completion the terminal UI's prompt editor shares
//  (`ChannelCommandCompletion`'s `.mention` kind), and the row model that
//  lets the suggestion list show slash commands and mentions alike.
//

import Foundation
import ZenCODECore

/// Matching and completion of the leading `@mention` of the composer draft,
/// with the rules of the terminal editor (``ChannelCommandCompletion``):
///
/// - Only a single-line draft that holds no whitespace other than literal
///   spaces is completed, and only its leading `@name` token: leading spaces
///   are harmless (the shared-chat router trims them), but a mention after
///   prose, or a cursor in a later token, completes nothing, because the
///   router would treat the accepted result as ordinary coordinator text.
/// - The token is matched up to the cursor, and accepting a suggestion
///   replaces the whole token (editing `@co|ord` matches `@co` and still
///   replaces `@coord`).
/// - Matching is case-sensitive on the suggestion's ``SharedChatMentionParser/Suggestion/command``
///   (`@handle` and one space), with the exact match first.
/// - A mention needs a message, so accepting one only completes: it never
///   sends the draft, not even with Return.
public enum ZenMentionSuggestions {
    /// The suggestions for the leading mention under the cursor, ordered with
    /// the exact matches first.
    ///
    /// - Parameters:
    ///   - cursor: The cursor in `draft`, in characters; `nil` is the end of
    ///     the draft.
    ///   - mentions: The mention catalogue, in display order.
    public static func matches(
        for draft: String,
        cursor: Int? = nil,
        in mentions: [SharedChatMentionParser.Suggestion]
    ) -> [SharedChatMentionParser.Suggestion] {
        guard let token = mentionToken(in: Array(draft), cursor: cursor) else {
            return []
        }
        return ChannelCommandCompletion.ordered(mentions, prefix: token.prefix, command: \.command)
    }

    /// The one-line description of a mention in the suggestion list, as the
    /// terminal UI words it (``SharedChatMentionParser/Suggestion/summary(fittingAgentName:)``),
    /// with an agent's name whole: unlike the terminal, the list has the room.
    public static func summary(for suggestion: SharedChatMentionParser.Suggestion) -> String {
        suggestion.summary()
    }

    /// Accepts `suggestion` for the leading mention under the cursor
    /// (``ChannelCommandCompletion/accept(_:requiresArgument:for:in:)``): the
    /// whole token is replaced by the suggestion's command (`@handle` and one
    /// space) and the cursor follows it. It never submits: a mention without a
    /// message is invalid.
    ///
    /// `nil` when no leading mention is being completed.
    static func accept(
        _ suggestion: SharedChatMentionParser.Suggestion,
        in draft: String,
        cursor: Int? = nil
    ) -> ZenCommandSuggestions.Acceptance? {
        let buffer = Array(draft)
        guard let token = mentionToken(in: buffer, cursor: cursor) else {
            return nil
        }
        let acceptance = ChannelCommandCompletion.accept(
            suggestion.command,
            requiresArgument: false,
            for: token,
            in: buffer
        )
        return ZenCommandSuggestions.Acceptance(
            draft: String(acceptance.buffer),
            cursor: acceptance.cursor,
            submits: false
        )
    }

    /// Whether the composer asks its owner for a fresh mention roster
    /// (`ZenComposerActions.refreshMentions`) as the draft and the cursor go
    /// from `oldDraft`/`oldCursor` to `newDraft`/`newCursor`: only when the
    /// cursor starts completing the leading mention (it completes one now and
    /// did not before), so the operator typing one, or coming back to edit
    /// one, refreshes the roster, while typing the message after the mention
    /// or moving inside the token refreshes nothing. A cursor of `nil` is the
    /// end of its draft.
    static func refreshesMentions(
        from oldDraft: String,
        oldCursor: Int?,
        to newDraft: String,
        newCursor: Int?
    ) -> Bool {
        mentionToken(in: Array(newDraft), cursor: newCursor) != nil
            && mentionToken(in: Array(oldDraft), cursor: oldCursor) == nil
    }

    /// The leading mention token under the cursor; `nil` when none is
    /// completed there.
    static func mentionToken(in buffer: [Character], cursor: Int?) -> ChannelCommandCompletion.Token? {
        guard let token = ChannelCommandCompletion.token(in: buffer, cursor: cursor),
              token.kind == .mention else {
            return nil
        }
        return token
    }
}

/// One row of the composer's suggestion list: a slash command (or a command
/// argument) or a shared-chat mention, with what the list shows of it and how
/// accepting it edits the draft.
struct ZenSuggestionRow: Equatable, Sendable {
    /// What the row stands for.
    enum Source: Equatable, Sendable {
        case command(ChannelCommandSuggestion)
        case mention(SharedChatMentionParser.Suggestion)
    }

    let source: Source

    init(command suggestion: ChannelCommandSuggestion) {
        source = .command(suggestion)
    }

    init(mention suggestion: SharedChatMentionParser.Suggestion) {
        source = .mention(suggestion)
    }

    /// The first column, in the accent color: the command (or the bare
    /// argument), or the mention as `@handle`.
    var title: String {
        switch source {
        case let .command(suggestion):
            suggestion.command
        case let .mention(suggestion):
            "@\(suggestion.handle)"
        }
    }

    /// The second column, in the suggestion color.
    var summary: String {
        switch source {
        case let .command(suggestion):
            suggestion.summary
        case let .mention(suggestion):
            ZenMentionSuggestions.summary(for: suggestion)
        }
    }

    var isMention: Bool {
        if case .mention = source {
            return true
        }
        return false
    }

    /// A guide row of a command slot (``ChannelCommandSuggestion/isGuide``):
    /// accepting it does nothing, and Return over it sends the draft.
    var isGuide: Bool {
        if case let .command(suggestion) = source {
            return suggestion.isGuide
        }
        return false
    }

    /// The rows for the token under the cursor: the leading mention takes
    /// precedence, as in the terminal editor (a draft cannot be both, because
    /// a slash command starts with `/` and a mention with `@`).
    static func rows(
        for draft: String,
        cursor: Int? = nil,
        commands: [ChatCommandDescriptor],
        mentions: [SharedChatMentionParser.Suggestion]
    ) -> [ZenSuggestionRow] {
        if ZenMentionSuggestions.mentionToken(in: Array(draft), cursor: cursor) != nil {
            return ZenMentionSuggestions.matches(for: draft, cursor: cursor, in: mentions)
                .map(ZenSuggestionRow.init(mention:))
        }
        return ZenCommandSuggestions.matches(for: draft, cursor: cursor, in: commands)
            .map(ZenSuggestionRow.init(command:))
    }

    /// The draft after accepting the row for the token under the cursor.
    /// `submitting` is Return: a mention never submits; a command submits when
    /// it is complete (see ``ZenCommandSuggestions``).
    func accept(in draft: String, cursor: Int? = nil, submitting: Bool) -> ZenCommandSuggestions.Acceptance? {
        switch source {
        case let .command(suggestion):
            ZenCommandSuggestions.accept(suggestion, in: draft, cursor: cursor, submitting: submitting)
        case let .mention(suggestion):
            ZenMentionSuggestions.accept(suggestion, in: draft, cursor: cursor)
        }
    }
}
