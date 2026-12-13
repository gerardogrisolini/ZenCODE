//
//  TerminalChat+Commands.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 07/06/26.
//

import Foundation
import ZenCODERuntime

/// The facts of the terminal chat that hide some of its own commands. They
/// occupy bits 16 and up of ``ChatCommandContext``, above the facts Chat
/// defines.
extension ChatCommandContext {
    /// Telegram is configured (`/telegram`).
    static let telegramEnabled = ChatCommandContext(rawValue: 1 << 16)
    /// The session model is a live voice model (`/voice`).
    static let liveVoiceModel = ChatCommandContext(rawValue: 1 << 17)
}

struct TerminalOptionalCommandAvailability: Sendable, Equatable {
    var telegramEnabled: Bool
    /// The session model runs live voice. Unlike Telegram it is not read from
    /// the settings: it follows the model (``TerminalChat/followVoiceModel(sessionChanged:)``),
    /// so it starts `false` until the chat has read the model.
    var liveVoiceModel = false
    /// The session model runs on a subscription with accounts to switch
    /// (``ChatSessionController/hasSwitchableSubscriptionAccounts()``). Like
    /// ``liveVoiceModel`` it follows the model and starts `false`.
    var subscriptionAccounts = false

    static func load() -> Self {
        from(manifest: AgentSettingsManifestStore.load())
    }

    static func from(manifest: AgentSettingsManifest?) -> Self {
        Self(telegramEnabled: manifest?.telegram?.isEnabled == true)
    }
}

enum TerminalSubmittedLineRole: Sendable, Equatable {
    case empty
    case prompt
    case slashCommand(token: String)
}

extension TerminalChat {
    nonisolated static func submittedLineRole(for line: String) -> TerminalSubmittedLineRole {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .empty
        }
        guard let command = commandToken(from: trimmed) else {
            return .prompt
        }
        return .slashCommand(token: command)
    }

    nonisolated static func isKnownSlashCommand(_ line: String) -> Bool {
        commandRegistry.descriptor(forLine: line) != nil
    }

    nonisolated static func shouldSuspendPanelInput(for line: String) -> Bool {
        switch submittedLineRole(for: line) {
        case .empty, .prompt:
            return false
        case .slashCommand:
            return true
        }
    }

    nonisolated static func isAvailableDuringGeneration(for line: String) -> Bool {
        guard commandToken(from: line) != nil else {
            return false
        }
        // `/tools logs` only reads the session's in-memory tool-call history and
        // shows it in a panel that owns its keys, so it runs while a prompt is
        // generating even though `/tools` does not.
        let arguments = line
            .split(whereSeparator: \.isWhitespace)
            .map { $0.lowercased() }
        if arguments == ["/tools", "logs"] {
            return true
        }
        return commandRegistry.isAvailableDuringGeneration(line)
    }

    func generatingSlashCommandMessage(for line: String) -> String {
        if let hiddenMessage = Self.commandRegistry.message(
            forHiddenLine: line,
            context: currentCommandContext(),
            isGenerating: true
        ) {
            return hiddenMessage
        }
        guard Self.isKnownSlashCommand(line) else {
            return Self.unknownCommandMessage(for: line)
        }
        return ChatCommandRegistry.unavailableDuringGenerationMessage(for: line)
    }

    /// The facts of this session that decide which commands are visible.
    func currentCommandContext() -> ChatCommandContext {
        Self.commandContext(
            builderAgentEnabled: AgentProfileStore.isBuilderAgent(selectedAgent),
            telegramEnabled: optionalCommandAvailability.telegramEnabled,
            liveVoiceModel: optionalCommandAvailability.liveVoiceModel,
            subscriptionAccounts: optionalCommandAvailability.subscriptionAccounts
        )
    }

    nonisolated static func commandContext(
        builderAgentEnabled: Bool,
        telegramEnabled: Bool,
        liveVoiceModel: Bool,
        subscriptionAccounts: Bool
    ) -> ChatCommandContext {
        var context: ChatCommandContext = []
        if builderAgentEnabled {
            context.insert(.builderAgent)
        }
        if telegramEnabled {
            context.insert(.telegramEnabled)
        }
        if liveVoiceModel {
            context.insert(.liveVoiceModel)
        }
        if subscriptionAccounts {
            context.insert(.subscriptionAccounts)
        }
        return context
    }

    func visibleCommandDescriptorsForCurrentAgent() -> [ChatCommandDescriptor] {
        Self.commandRegistry.visibleDescriptors(in: currentCommandContext())
    }

    func visibleCommandNamesForCurrentAgent() -> [String] {
        visibleCommandDescriptorsForCurrentAgent().map(\.command)
    }

    func isTelegramConfigured() -> Bool {
        optionalCommandAvailability.telegramEnabled
    }

    nonisolated static func commandToken(from line: String) -> String? {
        ChatCommandRegistry.commandToken(from: line)
    }

    nonisolated static func unknownCommandMessage(for line: String) -> String {
        ChatCommandRegistry.unknownCommandMessage(for: line)
    }

    /// The terminal chat's slash commands: the shared ones, `/artifacts` and
    /// `/memory` in the terminal's own form (``artifactsCommandDescriptor``,
    /// ``memoryCommandDescriptor``), with the commands only the terminal runs in
    /// their places.
    nonisolated static let commandRegistry = ChatCommandRegistry(
        shared: sharedCommandDescriptors,
        channel: [
            (after: "/tools", descriptors: [
                ChannelFeatureCommand.descriptor,
            ]),
            (after: "/tasks", descriptors: [
                ChatCommandDescriptor(
                    command: "/subagent",
                    summary: "open a sub-agent detail",
                    help: "/subagent opens the live detail of a sub-agent in progress (↑↓ PgUp PgDn Home End scroll, Esc or q closes). /subagent <name|id> opens it directly; without arguments it lists the sub-agents in progress.",
                    scope: .channel,
                    availableDuringGeneration: true
                ),
            ]),
            (after: "/review", descriptors: [
                ChannelCronCommand.descriptor,
                ChatCommandDescriptor(
                    command: "/telegram",
                    summary: "turn Telegram on/off",
                    help: "/telegram shows Telegram status. Use /telegram on or /telegram off for this TUI session.",
                    scope: .channel,
                    availability: .telegramEnabled,
                    availableDuringGeneration: true
                ),
                ChatCommandDescriptor(
                    command: "/voice",
                    summary: "live voice on/off/pause/resume",
                    help: "/voice controls live voice, which runs while the session model is a live voice model (Gemini Live, OpenAI or xAI realtime, or a custom realtime endpoint): the provider hears the microphone and speaks its answers. Live voice starts by itself on a live model; /voice off stops it and /voice on starts it again. /voice pause closes the microphone and stops the spoken answer, /voice resume listens again, and /voice alone toggles pause/resume. Esc stops the spoken answer. /voice is shown only while the session model is a live voice model; typed with any other model it says that a live voice model is needed. Live voice lasts only for this TUI session.",
                    scope: .channel,
                    availability: .liveVoiceModel,
                    availableDuringGeneration: true,
                    hiddenMessage: VoiceModeSession.liveModelRequiredMessage
                ),
                ChatCommandDescriptor(
                    command: "/exit",
                    summary: "close session",
                    help: "/exit closes the session.",
                    scope: .channel
                ),
            ]),
        ]
    )

    /// `/artifacts` as the terminal runs it (``handleArtifactsCommand(_:)``):
    /// it opens the panel of the changed files instead of writing the
    /// artifact history in the transcript, and it runs while a prompt is
    /// generating.
    nonisolated static let artifactsCommandDescriptor = ChatCommandDescriptor(
        command: "/artifacts",
        summary: "browse the files changed in this session",
        help: "/artifacts lists the files changed in this session, from the oldest turn to the newest, with the turn in progress at the bottom and the focus on the last file; Enter opens the diff of the focused file (↑↓ choose, Esc or q closes the list; ↑↓ PgUp PgDn Home End scroll the diff, Esc closes it). With a single changed file it opens its diff directly. Without the interactive terminal layout it prints the artifacts of the finished turns. It accepts no arguments.",
        scope: .channel,
        availableDuringGeneration: true
    )

    /// `/memory` as the terminal runs it (``handleMemoryCommand(_:)``): the bare
    /// command opens the panel of the project memory of the current agent
    /// instead of writing the text index in the transcript (the panel archives,
    /// restores and deletes an entry where the agent's tools allow it),
    /// `/memory context` and any other argument run the shared command. Like
    /// `/artifacts`, every form of `/memory` runs while a prompt is generating
    /// (`generationActions` is `nil`, so the first word after the command does
    /// not matter): the bare command only opens the panel, `/memory context`
    /// shows the memory block of the last prompt, and a wrong argument answers
    /// with the usage, all of it without waiting for the turn in progress.
    nonisolated static let memoryCommandDescriptor = ChatCommandDescriptor(
        command: "/memory",
        summary: "browse project memory",
        help: """
        /memory                      Browse the project memory of the current agent in a panel (↑↓ choose, Enter opens an entry, Esc or q closes the list; ↑↓ PgUp PgDn Home End scroll an entry, A archives, R restores, D deletes it after a Y confirmation, only the keys the agent's memory tools allow, Esc goes back); without the interactive terminal layout it prints the read-only index
        /memory context              Show the memory block of the last prompt
        """,
        scope: .channel,
        availableDuringGeneration: true
    )

    /// `/tools` as the terminal runs it (``handleToolsCommand(_:)``): the
    /// shared tool selection, and `/tools logs`, which opens the terminal's own
    /// viewer of the recent tool calls of the session, kept in memory
    /// (``handleToolLogsCommand()``). The descriptor keeps the shared
    /// command's scope, so `/tools logs` is the one form that runs while a
    /// prompt is generating (``isAvailableDuringGeneration(for:)``).
    nonisolated static let toolsCommandDescriptor = ChatCommandDescriptor(
        command: "/tools",
        summary: "select tool groups",
        help: "/tools selects which tool groups are available to the model. /tools logs opens a viewer of the recent tool execution logs of this session (↑↓ choose, Enter opens a record, Esc or q closes the list; ↑↓ PgUp PgDn Home End scroll a record, Esc goes back); without the interactive terminal layout it prints the latest records."
    )

    /// The shared commands, with ``artifactsCommandDescriptor``,
    /// ``memoryCommandDescriptor`` and ``toolsCommandDescriptor`` in place of
    /// the shared `/artifacts`, `/memory` and `/tools`.
    nonisolated static let sharedCommandDescriptors: [ChatCommandDescriptor] =
        ChatCommandRegistry.sharedDescriptors.map { descriptor in
            switch descriptor.command {
            case artifactsCommandDescriptor.command: artifactsCommandDescriptor
            case memoryCommandDescriptor.command: memoryCommandDescriptor
            case toolsCommandDescriptor.command: toolsCommandDescriptor
            default: descriptor
            }
        }
}
