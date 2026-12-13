//
//  TerminalChat+Voice.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 07/09/26.
//
//  The terminal's live voice: `VoiceModeSession` coordinates it as in every
//  channel, and `TerminalVoiceModeHost` is its host here (the terminal's
//  texts, the panel's speaking state, the panel loop's FIFO).
//

import Foundation
import Synchronization
import ZenCODERuntime

extension TerminalChat {
    static let voiceRequiresInteractiveTerminalMessage = "ZenCODE: /voice is available only in the interactive terminal.\n"

    /// The controller of the voice session; settable by tests, which install
    /// a controller without starting it.
    var voiceController: (any VoiceModeController)? {
        get { voiceSession.controller }
        set { voiceSession.controller = newValue }
    }

    /// Event queue of the running interactive panel loop; `nil` outside it,
    /// where live voice cannot run.
    var voiceEventQueue: TerminalChatEventQueue? {
        get { voiceModeHost.eventQueue }
        set { voiceModeHost.eventQueue = newValue }
    }

    /// `/voice [on|off|pause|resume]`. Live voice is independent of the active
    /// agent, survives agent and session switches, and lasts only for this TUI
    /// session.
    func handleVoiceCommand(_ command: String) async {
        // Live voice feeds the panel loop's FIFO: outside the loop
        // `/voice on` never reaches the microphone.
        if VoiceModeSession.commandAction(for: command) == .turnOn,
           voiceEventQueue == nil,
           await voiceSession.activeController() == nil {
            await writeFailureMessage(Self.voiceRequiresInteractiveTerminalMessage)
            return
        }
        await voiceSession.handleCommand(command)
    }

    /// Follows the model of this chat with live voice (see
    /// ``VoiceModeSession/followSessionModel()``): on a model that runs live
    /// voice the provider hears the microphone and speaks by itself. Called
    /// when the model changes and when the panel loop starts. Outside the loop
    /// (`-p`, ACP, and every non-interactive mode, where ``voiceEventQueue``
    /// is `nil`) it does not follow: a model change never starts live voice on
    /// its own there. It always reads the facts the model decides first
    /// (``refreshModelCommandFacts()``), so `/voice` and `/subscriptions` are
    /// shown or hidden with the model also outside the loop.
    func followVoiceModel(sessionChanged: Bool = false) async {
        await refreshModelCommandFacts()
        guard voiceEventQueue != nil else { return }
        await voiceSession.followSessionModel(sessionChanged: sessionChanged)
    }

    /// Reads what the session model decides about the commands and keeps it in
    /// ``optionalCommandAvailability``, where ``currentCommandContext()`` reads
    /// it: whether the model is a live voice model (`/voice`) and whether it
    /// runs on a subscription with accounts to switch (`/subscriptions`).
    /// Starts nothing: it is the facts only, not the voice.
    func refreshModelCommandFacts() async {
        optionalCommandAvailability.liveVoiceModel = await chatSession.usesRealtimeVoiceModel()
        optionalCommandAvailability.subscriptionAccounts = chatSession.hasSwitchableSubscriptionAccounts()
    }

    func stopVoiceMode() async {
        await voiceSession.stop()
    }

    /// Stops the spoken answer, e.g. after Esc outside a panel (see
    /// ``VoiceModeSession/interruptPlayback()``). A panel never stops it:
    /// what plays is the provider's own answer.
    func interruptVoicePlayback() async {
        await voiceSession.interruptPlayback()
    }
}

/// What the panel loop did with a submitted line.
enum TerminalSubmittedInputOutcome: Sendable, Equatable {
    /// It ran, was queued, or was sent as a live message.
    case handled
    /// The terminal refused it and showed why: Telegram drives the slot, the
    /// prompt queue is full, a mention has no message, or the command cannot
    /// run now.
    case refused
    /// It ends the loop, as a line that exits.
    case endsLoop
}

/// The terminal as the host of its ``VoiceModeSession``: texts are written
/// like every command's, and the start and end of a spoken answer reach the
/// interactive reader at once and the panel loop through its FIFO, whose
/// single consumer hands them back to the session in order.
@ChatSessionActor
final class TerminalVoiceModeHost: VoiceModeSessionHost {
    weak var chat: TerminalChat?
    nonisolated let reader: TerminalInteractiveLineReader
    private nonisolated let eventQueueStorage = Mutex<TerminalChatEventQueue?>(nil)

    init(reader: TerminalInteractiveLineReader) {
        self.reader = reader
    }

    /// The FIFO of the running panel loop; `nil` outside it.
    nonisolated var eventQueue: TerminalChatEventQueue? {
        get { eventQueueStorage.withLock { $0 } }
        set { eventQueueStorage.withLock { $0 = newValue } }
    }

    // MARK: Texts

    func voiceModeShowSystemMessage(_ text: String) async {
        await chat?.writeSystemMessage(text)
    }

    func voiceModeShowFailureMessage(_ text: String) async {
        await chat?.writeFailureMessage(text)
    }

    // MARK: Lifecycle

    func voiceModeDidStart() async {}

    func voiceModeDidStop() async {
        await reader.setPanelSpeaking(false)
    }

    // MARK: Live voice

    /// Whether the model of this chat's session runs on a live voice provider:
    /// `/voice on` then starts a live voice controller, and
    /// ``VoiceModeSession/followSessionModel()`` keeps live voice on that
    /// model. `false` without a chat.
    func voiceModeUsesRealtimeModel() async -> Bool {
        await chat?.chatSession.usesRealtimeVoiceModel() ?? false
    }

    /// Attaches the live voice of this chat's selected model, or `nil` when it
    /// has none after all. The session owns the link from here on.
    func voiceModeAttachRealtimeVoice() async throws -> RealtimeVoiceLink? {
        try await chat?.chatSession.attachRealtimeVoice()
    }

    /// The model of this chat's session, as its status bar names it: live
    /// voice that was switched off stays off until another live model is
    /// selected (see ``VoiceModeSession/followSessionModel(sessionChanged:)``).
    func voiceModeModelIdentifier() async -> String? {
        chat?.chatSession.statusModel().modelID
    }

    // MARK: From the controller's context

    nonisolated func voiceModeDeliverSpeakingChanged(_ isSpeaking: Bool) async {
        await reader.setPanelSpeaking(isSpeaking)
        guard let eventQueue else { return }
        // Reported from inside `interruptPlayback`, `setPaused` and `stop`,
        // which the runtime loop itself awaits: waiting here for a full queue
        // would block its only consumer. Only a full queue is retried, from a
        // task of its own.
        if eventQueue.offer(.voiceSpeakingChanged(isSpeaking)) == .rejectedFull {
            Task(name: "ZenCODE.TUI.voice-speaking-changed") {
                _ = await eventQueue.sendWithBackpressure(.voiceSpeakingChanged(isSpeaking))
            }
        }
    }
}
