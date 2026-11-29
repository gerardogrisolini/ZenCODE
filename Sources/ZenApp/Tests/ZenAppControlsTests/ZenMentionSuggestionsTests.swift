//
//  ZenMentionSuggestionsTests.swift
//  ZenApp
//
//  @mention matching and completion (mirroring `TerminalPromptCompletion` and
//  `TerminalPromptEditor.acceptSuggestion`), when the composer refreshes the
//  mention roster, the unified suggestion rows and the summaries of the
//  mention rows.
//

import Foundation
import Testing
import ZenCODECore

@testable import ZenAppControls

private typealias Mention = SharedChatMentionParser.Suggestion

/// The catalogue as the session builds it: `@coordinator` and `@all` first,
/// then the active agents.
private let catalogue: [Mention] = [
    Mention(handle: "coordinator", target: .coordinator),
    Mention(handle: "all", target: .all),
    Mention(handle: "builder", target: .agent(name: "Builder")),
    Mention(handle: "builder-2", target: .agent(name: "Builder")),
    Mention(handle: "reviewer", target: .agent(name: "Reviewer"))
]

@Suite("ZenMentionSuggestions matching")
struct ZenMentionMatchingTests {
    private func handles(_ draft: String, cursor: Int? = nil, in mentions: [Mention] = catalogue) -> [String] {
        ZenMentionSuggestions.matches(for: draft, cursor: cursor, in: mentions).map(\.handle)
    }









}

@Suite("ZenMentionSuggestions roster refresh")
struct ZenMentionRefreshTests {
    private func refreshes(_ old: String, _ oldCursor: Int? = nil, to new: String, _ newCursor: Int? = nil) -> Bool {
        ZenMentionSuggestions.refreshesMentions(from: old, oldCursor: oldCursor, to: new, newCursor: newCursor)
    }




}

@Suite("ZenMentionSuggestions acceptance")
struct ZenMentionAcceptanceTests {
    private func accept(
        _ handle: String,
        in draft: String,
        cursor: Int? = nil
    ) -> ZenCommandSuggestions.Acceptance? {
        guard let mention = catalogue.first(where: { $0.handle == handle }) else { return nil }
        return ZenMentionSuggestions.accept(mention, in: draft, cursor: cursor)
    }





}

@Suite("ZenMentionSuggestions summaries")
struct ZenMentionSummaryTests {

}

@Suite("ZenSuggestionRow")
struct ZenSuggestionRowTests {
    private let commands: [ChatCommandDescriptor] = [
        ChatCommandDescriptor(command: "/help", summary: "show the commands", help: "/help"),
        ChatCommandDescriptor(command: "/save", summary: "save the session", help: "/save <name>", requiresArgument: true),
        ChatCommandDescriptor(command: "/tasks", summary: "inspect tasks", help: "/tasks"),
        // A command descriptor that starts like a mention is not a mention.
        ChatCommandDescriptor(command: "@coordinator", summary: "stale", help: "@coordinator")
    ]

    private func rows(_ draft: String, cursor: Int? = nil) -> [ZenSuggestionRow] {
        ZenSuggestionRow.rows(for: draft, cursor: cursor, commands: commands, mentions: catalogue)
    }






    @Test("Return and Tab on a mention only complete it")
    func mentionAcceptanceNeverSubmits() {
        let row = ZenSuggestionRow(mention: catalogue[0])
        let tab = row.accept(in: "@co", submitting: false)
        let enter = row.accept(in: "@co", submitting: true)
        #expect(tab == .init(draft: "@coordinator ", cursor: 13, submits: false))
        #expect(enter == tab)
        #expect(row.accept(in: "hello", submitting: true) == nil)
    }



}
