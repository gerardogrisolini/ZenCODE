//
//  ZenAppCommands.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The slash commands of an app window: the shared ones, with `/artifacts`
//  and the bare `/memory` run by the window, `/feature` after `/tools`, and
//  `/cron` after `/review`, then `/telegram`, `/voice`, and `/exit`.
//

import Foundation
import ZenCODECore

/// The slash commands of a window.
public enum ZenAppCommands {
    /// The settings enable Telegram (`telegram.isEnabled` of the settings
    /// manifest): the operator sees ``telegram``. A fact of the app, from bit
    /// 16 up, as ``ChatCommandContext`` asks of a channel's facts.
    public static let telegramEnabled = ChatCommandContext(rawValue: 1 << 16)

    /// The session model is a live voice model: the operator sees ``voice``.
    /// A fact of the app, from bit 16 up, as ``telegramEnabled``.
    public static let liveVoiceModel = ChatCommandContext(rawValue: 1 << 17)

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

    /// `/memory`, in place of the shared one: the bare command, which the
    /// window runs itself before the shared dispatch, shows or hides the
    /// memory sidebar instead of writing the text index in the transcript;
    /// `/memory context` and any other argument stay the shared command's
    /// (`.shared`). Every form runs while a prompt is generating (no
    /// generation actions, so the first word after the command does not
    /// matter), as `/artifacts` does: the bare command only toggles the
    /// sidebar, `/memory context` shows the block of the last prompt, and a
    /// wrong argument answers with the usage.
    public static let memory = ChatCommandDescriptor(
        command: "/memory",
        summary: "show or hide the memory sidebar",
        help: """
        /memory                      Show or hide the memory sidebar: the project memory of the current agent in this folder, newest first, archived entries included, loaded as you scroll; an entry opens to its content and metadata, and archives, restores, or deletes where the agent's memory tools allow it
        /memory context              Show the memory block of the last prompt
        """,
        scope: .shared,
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
    /// `/voice`, which pauses or resumes. Live voice is one for the whole
    /// app and follows the active window; the window that runs the command
    /// becomes that window first. Visible only while the session model is a
    /// live voice model (``liveVoiceModel``); hidden, it answers that a live
    /// voice model is needed, whatever the subcommand. It runs while a prompt
    /// is generating.
    public static let voice = ChatCommandDescriptor(
        command: "/voice",
        summary: "live voice on/off/pause/resume",
        help: "/voice controls live voice, which runs while the session model is a live voice model (Gemini Live, OpenAI or xAI realtime, or a custom realtime endpoint): the provider hears the microphone and speaks its answers. Live voice starts by itself on a live model; /voice off stops it and /voice on starts it again. /voice pause closes the microphone and stops the spoken answer, /voice resume listens again, and /voice alone toggles pause/resume. Esc stops the spoken answer. /voice is shown only while the session model is a live voice model; typed with any other model it says that a live voice model is needed. Live voice is one for the whole app and lasts until the app quits.",
        scope: .channel,
        availability: liveVoiceModel,
        availableDuringGeneration: true,
        hiddenMessage: VoiceModeSession.liveModelRequiredMessage
    )

    /// The shared commands of a window, in their order, with the shared
    /// `/artifacts` and `/memory` replaced in place by ``artifacts`` and
    /// ``memory``.
    static let sharedDescriptors: [ChatCommandDescriptor] = ChatCommandRegistry.sharedDescriptors.map { descriptor in
        switch descriptor.command {
        case artifacts.command: artifacts
        case memory.command: memory
        default: descriptor
        }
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

    /// The registry of every window: the shared commands (``artifacts`` and
    /// ``memory`` in place of the shared `/artifacts` and `/memory`) with
    /// ``channelGroups`` placed among them.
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

    /// The commands the operator sees in `context`, in display order.
    public static func visibleDescriptors(in context: ChatCommandContext) -> [ChatCommandDescriptor] {
        descriptors.filter { context.isSuperset(of: $0.availability) }
    }

    /// The context of a session whose selected agent is `agent`:
    /// `.builderAgent` for the Builder, ``telegramEnabled`` when
    /// `telegramConfigured`, ``liveVoiceModel`` when `liveVoiceModel`, and
    /// `.subscriptionAccounts` when `subscriptionAccounts`; otherwise empty.
    public static func context(
        for agent: AgentProfile?,
        telegramConfigured: Bool = false,
        liveVoiceModel isLiveVoiceModel: Bool = false,
        subscriptionAccounts hasSubscriptionAccounts: Bool = false
    ) -> ChatCommandContext {
        var context: ChatCommandContext = AgentProfileStore.isBuilderAgent(agent) ? .builderAgent : []
        if telegramConfigured {
            context.insert(telegramEnabled)
        }
        if isLiveVoiceModel {
            context.insert(liveVoiceModel)
        }
        if hasSubscriptionAccounts {
            context.insert(.subscriptionAccounts)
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
    /// alias included).
    public static func changesStatusFacts(_ line: String) -> Bool {
        guard let command = registry.descriptor(forLine: line)?.command else { return false }
        return statusFactCommands.contains(command)
    }
}
