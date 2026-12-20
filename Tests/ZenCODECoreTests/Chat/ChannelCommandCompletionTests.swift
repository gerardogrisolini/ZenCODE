//
//  ChannelCommandCompletionTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Slash-command and `@mention` completion: the token under the cursor, the
//  order of the matches, how a row is accepted with Tab and Enter, the
//  `/cron` schedule examples the completion offers, and the `/review` focus
//  guide.
//

import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct ChannelCommandCompletionTests {
    private static let commands = [
        TerminalCommandSuggestion(command: "/feature", summary: ""),
        TerminalCommandSuggestion(command: "/stats-all", summary: ""),
        TerminalCommandSuggestion(command: "/stats", summary: ""),
        TerminalCommandSuggestion(command: "/tasks", summary: ""),
        TerminalCommandSuggestion(command: "/cron", summary: ""),
        TerminalCommandSuggestion(command: "/review", summary: ""),
        TerminalCommandSuggestion(command: "@coordinator ", summary: "")
    ]

    private static func matches(_ draft: String, cursor: Int? = nil) -> [String] {
        TerminalPromptCompletion
            .matches(buffer: Array(draft), cursorIndex: cursor ?? draft.count, commands: commands)
            .map(\.command)
    }

    @Test("The token under the cursor is matched up to the cursor, exact matches first")
    func theTokenUnderTheCursorIsMatched() {
        #expect(Self.matches("/sta") == ["/stats-all", "/stats"])
        #expect(Self.matches("/stats") == ["/stats", "/stats-all"])
        #expect(Self.matches("/feature", cursor: 4) == ["/feature"])
        #expect(Self.matches("@co") == ["@coordinator "])
        // A mention is completed only where it starts the draft, and a tab ends the token.
        #expect(Self.matches("hi @co").isEmpty)
        #expect(Self.matches("/stats\tw").isEmpty)
    }

    @Test("Tab completes the row and Enter sends a complete line; a guide is never inserted")
    func theEditorAcceptsARow() {
        let context = TerminalPromptEditorContext(suggestions: Self.commands)
        func editor(_ draft: String, cursor: Int? = nil) -> TerminalPromptEditor {
            var editor = TerminalPromptEditor()
            editor.buffer = Array(draft)
            editor.cursorIndex = cursor ?? draft.count
            return editor
        }

        var replacing = editor("/feaxture", cursor: 4)
        #expect(replacing.apply(.tab, context: context) == .changed)
        #expect(String(replacing.buffer) == "/feature")
        #expect(replacing.cursorIndex == 8)

        var parking = editor("/tasks sh")
        #expect(parking.apply(.enter, context: context) == .changed)
        #expect(String(parking.buffer) == "/tasks show ")
        #expect(parking.cursorIndex == 12)

        var complete = editor("/stats w")
        #expect(complete.apply(.enter, context: context) == .submitted("/stats week"))

        var guide = editor("/cron run ")
        #expect(guide.apply(.tab, context: context) == .ignored)
        #expect(String(guide.buffer) == "/cron run ")
        #expect(guide.apply(.enter, context: context) == .submitted("/cron run "))
    }

    @Test("Accepting a row replaces the token under the cursor and parks after one that needs an argument")
    func acceptingARow() throws {
        let draft = Array("@co hello")
        let mention = try #require(ChannelCommandCompletion.token(in: draft, cursor: 3))
        #expect(mention.kind == .mention)
        let accepted = ChannelCommandCompletion.accept("@coordinator ", requiresArgument: false, for: mention, in: draft)
        #expect(String(accepted.buffer) == "@coordinator  hello")
        #expect(accepted.cursor == 13)
        #expect(accepted.isComplete)

        let add = Array("/cron ad")
        let parked = ChannelCommandCompletion.accept(
            "add",
            requiresArgument: true,
            for: try #require(ChannelCommandCompletion.token(in: add, cursor: nil)),
            in: add
        )
        #expect(String(parked.buffer) == "/cron add ")
        #expect(!parked.isComplete)
    }

    @Test("Every five-field /cron example is a valid schedule")
    func cronExamplesParse() throws {
        for example in ChannelCommandCompletion.cronScheduleExamples {
            _ = try ZenCronSchedule(parsing: example.command)
        }
    }

    @Test("/review shows the guide of its optional focus on every word, and Enter sends the line as typed")
    func reviewFocusGuide() throws {
        let rows = ChannelCommandCompletion.argumentSuggestions(for: "/review", includingTerminalOnly: false)
        #expect(rows.map(\.command) == ["<focus>"])
        #expect(rows.allSatisfy { $0.isGuide && !$0.requiresArgument })

        // The typed focus never filters the guide out, a path or several words included.
        for draft in ["/review ", "/review sec", "/review security and ", "/review Sources/A.swift conc"] {
            #expect(Self.matches(draft) == ["<focus>"])
        }
        // The command itself completes as before, and a hidden /review leaks no guide.
        #expect(Self.matches("/rev") == ["/review"])
        let token = try #require(ChannelCommandCompletion.token(in: Array("/review "), cursor: nil))
        #expect(ChannelCommandCompletion.matches(for: token, in: [], includingTerminalOnly: true).isEmpty)
        // The app's composer asks without the terminal-only arguments and gets the same guide.
        let review = [ChannelCommandSuggestion(command: "/review", summary: "")]
        for draft in ["/review ", "/review sec", "/review security and "] {
            let token = try #require(ChannelCommandCompletion.token(in: Array(draft), cursor: nil))
            let rows = ChannelCommandCompletion.matches(for: token, in: review, includingTerminalOnly: false)
            #expect(rows.map(\.command) == ["<focus>"])
            #expect(rows.allSatisfy { $0.isGuide })
        }

        let context = TerminalPromptEditorContext(suggestions: Self.commands)
        var editor = TerminalPromptEditor()
        editor.buffer = Array("/review security")
        editor.cursorIndex = editor.buffer.count
        #expect(editor.apply(.tab, context: context) == .ignored)
        #expect(String(editor.buffer) == "/review security")
        #expect(editor.apply(.enter, context: context) == .submitted("/review security"))
    }
}
