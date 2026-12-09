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

    @Test("/stats completes its periods, and Return sends the complete line")
    func statsPeriods() throws {
        #expect(names("/stats ", in: shared) == ["today", "week", "month", "all"])
        #expect(names("/stats mo", in: shared) == ["month"])
        let accepted = try #require(acceptFirst("/stats mo", in: shared, submitting: true))
        #expect(accepted.draft == "/stats month")
        #expect(accepted.submits)
        // Hidden, a command offers none of its arguments.
        #expect(names("/stats ", in: []).isEmpty)
    }

    @Test("/tools completes its selections and logs; Return on logs sends the line, Tab only completes it")
    func toolsSubcommands() throws {
        #expect(names("/tools ", in: shared) == ["all", "none", "off", "clear", "disabled", "logs"])
        #expect(names("/tools lo", in: shared) == ["logs"])
        // Case-sensitive, as every other completion.
        #expect(names("/tools LO", in: shared).isEmpty)
        let logs = ZenCommandSuggestions.argumentSuggestions(for: "/tools").last
        #expect(logs?.command == "logs")
        #expect(logs?.summary == "open the system log viewer")
        #expect(logs?.requiresArgument == false)

        // `logs` is complete as typed: Return sends `/tools logs`, which the
        // app answers by opening the system log viewer.
        let sent = try #require(acceptFirst("/tools lo", in: shared, submitting: true))
        #expect(sent.draft == "/tools logs")
        #expect(sent.cursor == 11)
        #expect(sent.submits)
        let completed = try #require(acceptFirst("/tools lo", in: shared, submitting: false))
        #expect(completed.draft == "/tools logs")
        #expect(!completed.submits)
        // Hidden, a command offers none of its arguments.
        #expect(names("/tools ", in: []).isEmpty)
        // The later slots of /tools are free-form.
        #expect(names("/tools logs ", in: shared).isEmpty)
    }

    /// The app's own `/telegram` (`ZenAppCommands.telegram`), which runs
    /// `/telegram on|off`.
    private let telegram = ChatCommandDescriptor(
        command: "/telegram",
        summary: "turn Telegram on/off",
        help: "/telegram"
    )

    @Test("/telegram completes on and off, and Return sends the complete line")
    func telegramSubcommands() throws {
        let commands = [telegram]
        #expect(names("/telegram ", in: commands) == ["on", "off"])
        #expect(names("/telegram of", in: commands) == ["off"])
        let accepted = try #require(acceptFirst("/telegram o", in: commands, submitting: true))
        #expect(accepted.draft == "/telegram on")
        #expect(accepted.submits)
        // Hidden while the settings do not enable Telegram.
        #expect(names("/telegram ", in: []).isEmpty)
    }

    /// `/feature` and `/cron` as the app declares them.
    private let feature = ChannelFeatureCommand.descriptor
    private let cron = ChannelCronCommand.descriptor

    @Test("/feature completes its subcommands, and an action that needs an id parks the cursor")
    func featureSubcommands() throws {
        let commands = [feature]
        #expect(names("/feature ", in: commands) == [
            "list", "ls", "status", "reload", "enable", "disable", "edit", "modify", "update",
            "promote", "delete", "build", "validate"
        ])
        #expect(names("/feature en", in: commands) == ["enable"])
        let enable = try #require(acceptFirst("/feature en", in: commands, submitting: true))
        #expect(enable.draft == "/feature enable ")
        #expect(!enable.submits)
        let status = try #require(acceptFirst("/feature st", in: commands, submitting: true))
        #expect(status.draft == "/feature status")
        #expect(status.submits)
        // The feature id and the later operands are free-form.
        #expect(names("/feature enable ", in: commands).isEmpty)
        // Hidden (no Builder agent), its subcommands are not offered either.
        #expect(names("/feature ", in: []).isEmpty)
    }

    @Test("/cron completes its subcommands")
    func cronSubcommands() throws {
        let commands = [cron]
        #expect(names("/cron ", in: commands) == ["list", "add", "remove", "run", "mailto"])
        let add = try #require(acceptFirst("/cron a", in: commands, submitting: true))
        #expect(add.draft == "/cron add ")
        #expect(!add.submits)
        #expect(names("/cron ", in: []).isEmpty)
        #expect(names("/cron add ", in: []).isEmpty)
    }

    @Test("/cron add completes the options, the schedule, -f, and guides every slot")
    func cronAddSlots() {
        let commands = [cron]
        let schedules = [
            "@hourly", "@daily", "@weekly", "@monthly", "@yearly", "@reboot",
            "0 9 * * 1-5", "*/15 * * * *", "30 18 * * *"
        ]
        #expect(names("/cron add ", in: commands) == schedules + ["-json", "-agent"])
        #expect(names("/cron ADD ", in: commands) == schedules + ["-json", "-agent"])
        #expect(names("/cron add -", in: commands) == ["-json", "-agent"])
        #expect(names("/cron add -j", in: commands) == ["-json"])
        #expect(names("/cron add -J", in: commands) == ["<minute>"])
        #expect(names("/cron add @mid", in: commands) == ["@midnight"])
        #expect(names("/cron add 3", in: commands) == ["<minute>"])

        // After -json only -agent is offered; after -agent the name is guided,
        // then skipped (quoted names included).
        #expect(names("/cron add -json ", in: commands) == schedules + ["-agent"])
        #expect(names("/cron add -json -", in: commands) == ["-agent"])
        #expect(names("/cron add -agent ", in: commands) == ["<agent>"])
        #expect(names("/cron add -agent 'Code ", in: commands) == ["<agent>"])
        #expect(names("/cron add -agent 'Code Reviewer' ", in: commands) == schedules)
        #expect(names("/cron add -json -agent Builder -", in: commands) == ["<minute>"])

        // The five fields, one slot each, then the prompt or -f.
        #expect(names("/cron add 0 ", in: commands) == ["<hour>"])
        #expect(names("/cron add 0 9 ", in: commands) == ["<day-of-month>"])
        #expect(names("/cron add 0 9 * ", in: commands) == ["<month>"])
        #expect(names("/cron add 0 9 * * ", in: commands) == ["<day-of-week>"])
        #expect(names("/cron add 0 9 * * 1-5 ", in: commands) == ["<prompt>", "-f"])
        #expect(names("/cron add @daily ", in: commands) == ["<prompt>", "-f"])
        #expect(names("/cron add @daily -", in: commands) == ["-f"])
        #expect(names("/cron add @daily Sum", in: commands) == ["<prompt>"])
        #expect(names("/cron add @daily Summarize the ", in: commands) == ["<prompt>"])
        #expect(names("/cron add @daily -f ", in: commands) == ["<path>"])
        #expect(names("/cron add @daily -f /tmp/prompt.md ", in: commands) == ["<prompt>"])
    }

    @Test("/cron remove, run, and mailto guide their operand; list takes none")
    func cronOtherSlots() {
        let commands = [cron]
        #expect(names("/cron remove ", in: commands) == ["<n>"])
        #expect(names("/cron run ", in: commands) == ["<n>"])
        #expect(names("/cron run 2 ", in: commands).isEmpty)
        #expect(names("/cron mailto ", in: commands) == ["<address>", "none", "default"])
        #expect(names("/cron mailto n", in: commands) == ["none"])
        #expect(names("/cron mailto me@example.com", in: commands) == ["<address>"])
        #expect(names("/cron list ", in: commands).isEmpty)
        // Only /cron completes its later slots.
        #expect(names("/tasks show ", in: shared).isEmpty)
    }

    @Test("A /cron value parks the cursor for the next operand; a guide is never inserted")
    func cronAcceptance() throws {
        let commands = [cron]
        let daily = try #require(acceptFirst("/cron add @d", in: commands, submitting: true))
        #expect(daily.draft == "/cron add @daily ")
        #expect(daily.cursor == 17)
        #expect(!daily.submits)
        let json = try #require(acceptFirst("/cron add -j", in: commands, submitting: false))
        #expect(json.draft == "/cron add -json ")

        // `<prompt>` is a guide: accepting it does nothing, whatever the key,
        // and Return over it sends the draft as typed (ZenComposer).
        let guide = try #require(ZenCommandSuggestions.matches(for: "/cron add @daily ", in: commands).first)
        #expect(guide.command == "<prompt>")
        #expect(ZenCommandSuggestions.isGuide(guide))
        #expect(ZenCommandSuggestions.accept(guide, in: "/cron add @daily ", submitting: true) == nil)
        #expect(ZenCommandSuggestions.accept(guide, in: "/cron add @daily ", submitting: false) == nil)
        let row = try #require(ZenSuggestionRow.rows(for: "/cron mailto ", commands: commands, mentions: []).first)
        #expect(row.isGuide)
        #expect(row.accept(in: "/cron mailto ", submitting: true) == nil)
        #expect(!ZenCommandSuggestions.isGuide(cron))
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
