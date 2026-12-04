//
//  ZenAppCommands.swift
//  ZenApp
//
//  The slash commands of an app window: the shared ones, with `/artifacts`
//  run by the window, `/feature` after `/tools`, and `/cron` after
//  `/review`, then `/telegram`, `/voice`, and `/exit`.
//

import Foundation
import ZenCODECore

/// The slash commands of a window.
public enum ZenAppCommands {
    /// The shared `/tools`, whose `logs` argument is the only line of it that
    /// the dispatcher leaves to the channel (``isToolLogsRequest(_:)``).
    static let toolsCommand = "/tools"

    /// The settings enable Telegram (`telegram.isEnabled` of the settings
    /// manifest): the operator sees ``telegram``. A fact of the app, from bit
    /// 16 up, as ``ChatCommandContext`` asks of a channel's facts.
    public static let telegramEnabled = ChatCommandContext(rawValue: 1 << 16)

    /// `/exit`, which the window runs itself: it closes the window. Like the
    /// terminal's, it does not run while a prompt is generating.
    public static let exit = ChatCommandDescriptor(
        command: "/exit",
        summary: "close this window",
        help: "/exit closes this window.",
        scope: .channel
    )

    /// `/artifacts`, which the window runs itself: it shows or hides the
    /// artifacts sidebar instead of writing the artifact history in the
    /// transcript. It runs while a prompt is generating.
    public static let artifacts = ChatCommandDescriptor(
        command: "/artifacts",
        summary: "show or hide the artifacts sidebar",
        help: "/artifacts shows or hides the sidebar with the file artifacts of the session. It accepts no arguments.",
        scope: .channel,
        availableDuringGeneration: true
    )

    /// `/feature`, the terminal's, which the window runs through
    /// ``ChannelFeatureCommand``: its questions open as the menus and the
    /// sheets of the session's requests. Visible with the Builder agent only
    /// (`.builderAgent`); hidden, it answers that the Builder runs it. It
    /// does not run while a prompt is generating.
    public static let feature = ChannelFeatureCommand.descriptor

    /// `/cron`, the terminal's, which the window runs through the app's
    /// ``ChannelCronCommand``: the prompts scheduled in the user's crontab,
    /// added in the window's workspace. Always visible; it does not run while
    /// a prompt is generating.
    public static let cron = ChannelCronCommand.descriptor

    /// `/telegram`, which the window runs itself, as the terminal does: the
    /// status of the link, `on` hands the window's slot to the linked chat,
    /// `off` takes it back. Visible only while the settings enable Telegram
    /// (``telegramEnabled``); hidden, it answers as an unknown command. The
    /// status and `off` run while a prompt is generating; `on` does not, since
    /// the window cannot hand the ending of its own running turn to Telegram.
    public static let telegram = ChatCommandDescriptor(
        command: "/telegram",
        summary: "turn Telegram on/off",
        help: "/telegram shows Telegram status. Use /telegram on or /telegram off for this window's session.",
        scope: .channel,
        availability: telegramEnabled,
        availableDuringGeneration: true,
        generationActions: ["off"]
    )

    /// `/voice`, which the window runs through the app's voice session, as
    /// the terminal runs it: `on`, `off`, `pause`, `resume`, and bare
    /// `/voice`, which pauses or resumes. Voice mode is one for the whole
    /// app and follows the active window; the window that runs the command
    /// becomes that window first. Always visible, and it runs while a prompt
    /// is generating.
    public static let voice = ChatCommandDescriptor(
        command: "/voice",
        summary: "voice mode on/off/pause/resume",
        help: "/voice on starts voice mode with any agent in the app: utterances become prompts through local speech recognition and answers are read aloud (the app uses the system speech frameworks). Esc stops the reading. /voice off stops voice mode; /voice pause stops listening and reading aloud, /voice resume restarts both, and /voice alone toggles pause/resume. Voice mode lasts until the app quits.",
        scope: .channel,
        availableDuringGeneration: true
    )

    /// The shared commands of a window, in their order, with the shared
    /// `/artifacts` replaced in place by ``artifacts``.
    static let sharedDescriptors: [ChatCommandDescriptor] = ChatCommandRegistry.sharedDescriptors.map { descriptor in
        descriptor.command == artifacts.command ? artifacts : descriptor
    }

    /// The window's own commands and where they go among the shared ones,
    /// as the terminal places them: ``feature`` after `/tools`, ``cron``
    /// after `/review`, then ``telegram``, ``voice``, and ``exit`` after every
    /// shared command.
    static let channelGroups: [(after: String, descriptors: [ChatCommandDescriptor])] = [
        (after: "/tools", descriptors: [feature]),
        (after: "/review", descriptors: [cron]),
        (after: "", descriptors: [telegram, voice, exit]),
    ]

    /// The registry of every window: the shared commands (``artifacts`` in
    /// place of the shared `/artifacts`) with ``channelGroups`` placed among
    /// them.
    public static let registry = ChatCommandRegistry(
        shared: sharedDescriptors,
        channel: channelGroups
    )

    /// Every command of ``registry``, in display order, hidden ones included:
    /// the placement of ``ChatCommandRegistry/init(shared:channel:)``.
    public static let descriptors: [ChatCommandDescriptor] = {
        let sharedCommands = Set(sharedDescriptors.map(\.command))
        var descriptors: [ChatCommandDescriptor] = []
        for descriptor in sharedDescriptors {
            descriptors.append(descriptor)
            for group in channelGroups where group.after == descriptor.command {
                descriptors.append(contentsOf: group.descriptors)
            }
        }
        for group in channelGroups where !sharedCommands.contains(group.after) {
            descriptors.append(contentsOf: group.descriptors)
        }
        return descriptors
    }()

    /// `true` when `line` is `/tools logs`: the line the shared `/tools`
    /// answers with `.channelCommand`, which the window runs by opening the
    /// system log viewer (``ZenWindowSession/runToolLogsCommand()``). Read as
    /// the core reads it: one word after `/tools`, whose case does not
    /// matter; any other argument is a tool selection.
    static func isToolLogsRequest(_ line: String) -> Bool {
        let words = line.split(whereSeparator: \.isWhitespace)
        return words.count == 2 && words[0] == toolsCommand && words[1].lowercased() == "logs"
    }

    /// The commands the operator sees in `context`, in display order.
    public static func visibleDescriptors(in context: ChatCommandContext) -> [ChatCommandDescriptor] {
        descriptors.filter { context.isSuperset(of: $0.availability) }
    }

    /// The context of a session whose selected agent is `agent`:
    /// `.builderAgent` for the Builder, and ``telegramEnabled`` when
    /// `telegramConfigured`; otherwise empty.
    public static func context(for agent: AgentProfile?, telegramConfigured: Bool = false) -> ChatCommandContext {
        var context: ChatCommandContext = AgentProfileStore.isBuilderAgent(agent) ? .builderAgent : []
        if telegramConfigured {
            context.insert(telegramEnabled)
        }
        return context
    }

    /// Whether the settings enable Telegram, read from the settings manifest
    /// at each call, as the terminal and ACP read it.
    static func isTelegramConfigured() -> Bool {
        AgentSettingsManifestStore.load()?.telegram?.isEnabled == true
    }

    /// The commands after which the model, thinking level, agent, and command
    /// context of the next turn are read again: the selections and the
    /// session operations.
    public static let statusFactCommands: Set<String> = [
        "/models", "/think", "/agents", "/tools", "/skills", "/sessions",
    ]

    /// `true` when `line` runs one of ``statusFactCommands`` (the `/session`
    /// alias included). `/tools logs` selects nothing: it only opens the
    /// system log viewer, so it changes no fact.
    public static func changesStatusFacts(_ line: String) -> Bool {
        guard !isToolLogsRequest(line),
              let command = registry.descriptor(forLine: line)?.command else { return false }
        return statusFactCommands.contains(command)
    }
}
