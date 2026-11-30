//
//  ZenCommandSuggestionsTests.swift
//  ZenApp
//
//  Slash-command matching and completion (mirroring the terminal editor),
//  the suggestion navigator and the composer's pure rules.
//

import Foundation
import SwiftUI
import Testing
import ZenCODECore

@testable import ZenAppControls

@Suite("ZenCommandSuggestions")
struct ZenCommandSuggestionsTests {
    private let commands: [ChatCommandDescriptor] = [
        ChatCommandDescriptor(command: "/help", summary: "help", help: "/help"),
        ChatCommandDescriptor(command: "/sessions", summary: "sessions", help: "/sessions"),
        ChatCommandDescriptor(command: "/skills", summary: "skills", help: "/skills"),
        ChatCommandDescriptor(command: "/save", summary: "save", help: "/save <name>", requiresArgument: true),
        ChatCommandDescriptor(command: "/session", summary: "alias", help: "/session"),
        ChatCommandDescriptor(command: "@coordinator", summary: "mention", help: "@coordinator")
    ]

    private func names(_ draft: String) -> [String] {
        ZenCommandSuggestions.matches(for: draft, in: commands).map(\.command)
    }





    @Test("completion adds a space to commands that need an argument")
    func completion() throws {
        let help = try #require(ZenCommandSuggestions.accept(commands[0], in: "/he", submitting: false))
        let save = try #require(ZenCommandSuggestions.accept(commands[3], in: "/sa", submitting: false))
        #expect(help.draft == "/help")
        #expect(save.draft == "/save ")
        // Return sends a complete command, and only completes one that needs
        // an argument (TerminalPromptEditor.acceptSuggestion).
        #expect(ZenCommandSuggestions.accept(commands[0], in: "/he", submitting: true)?.submits == true)
        #expect(ZenCommandSuggestions.accept(commands[3], in: "/sa", submitting: true)?.submits == false)
        // The completed argument form no longer matches, so the list closes.
        #expect(names(save.draft).isEmpty)
    }
}

/// The completion rules of the terminal editor (`TerminalPromptEditorTests`),
/// for the shared commands the app offers.
@Suite("ZenCommandSuggestions arguments")
struct ZenCommandArgumentSuggestionsTests {
    /// The catalog of the terminal tests.
    private let commandCatalog: [ChatCommandDescriptor] = [
        ChatCommandDescriptor(command: "/tasks", summary: "inspect tasks", help: "/tasks"),
        ChatCommandDescriptor(command: "/feature", summary: "manage features", help: "/feature"),
        ChatCommandDescriptor(command: "/featurex", summary: "another prefix match", help: "/featurex"),
        ChatCommandDescriptor(command: "/plan", summary: "plan work", help: "/plan", requiresArgument: true)
    ]

    /// The shared commands, as the app offers them.
    private let shared = ChatCommandRegistry.sharedDescriptors

    private func names(_ draft: String, cursor: Int? = nil, in commands: [ChatCommandDescriptor]) -> [String] {
        ZenCommandSuggestions.matches(for: draft, cursor: cursor, in: commands).map(\.command)
    }

    /// Accepts the first suggestion, like Return (`submitting`) or Tab.
    private func acceptFirst(
        _ draft: String,
        cursor: Int? = nil,
        in commands: [ChatCommandDescriptor],
        submitting: Bool
    ) -> ZenCommandSuggestions.Acceptance? {
        guard let first = ZenCommandSuggestions.matches(for: draft, cursor: cursor, in: commands).first else {
            return nil
        }
        return ZenCommandSuggestions.accept(first, in: draft, cursor: cursor, submitting: submitting)
    }

    /// The app's own `/voice` (`ZenAppCommands.voice`), which runs
    /// `/voice on|off|pause|resume`.
    private let voice = ChatCommandDescriptor(
        command: "/voice",
        summary: "voice mode on/off/pause/resume",
        help: "/voice"
    )

    @Test("/voice completes its subcommands, and Return sends the complete line")
    func voiceSubcommands() throws {
        let commands = [voice]
        #expect(names("/voice ", in: commands) == ["on", "off", "pause", "resume"])
        #expect(names("/voice pa", in: commands) == ["pause"])
        let accepted = try #require(acceptFirst("/voice re", in: commands, submitting: true))
        #expect(accepted.draft == "/voice resume")
        #expect(accepted.cursor == 13)
        #expect(accepted.submits)
    }















}

@Suite("ZenSuggestionNavigator")
struct ZenSuggestionNavigatorTests {
    private let matches = [
        ChatCommandDescriptor(command: "/a", summary: "", help: ""),
        ChatCommandDescriptor(command: "/b", summary: "", help: ""),
        ChatCommandDescriptor(command: "/c", summary: "", help: "")
    ]






    @Test("Esc hides the list until the draft changes")
    func escapeDismissesUntilEdit() {
        var navigator = ZenSuggestionNavigator()
        navigator.dismiss(draft: "/s")
        #expect(navigator.isDismissed(for: "/s"))
        navigator.draftChanged(to: "/s")
        #expect(navigator.isDismissed(for: "/s"))
        navigator.draftChanged(to: "/se")
        #expect(!navigator.isDismissed(for: "/se"))
        #expect(!navigator.isDismissed(for: "/s"))
    }
}

@Suite("ZenComposerLogic")
struct ZenComposerLogicTests {








}
