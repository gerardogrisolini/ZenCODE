//
//  TerminalChat+Voice.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 07/09/26.
//
//  The terminal's live voice and live calls: `VoiceModeSession` coordinates
//  them as in every channel, and `TerminalVoiceModeHost` is its host here (the
//  terminal's texts, the panel's speaking state, the panel loop's FIFO and
//  queue).
//

import Foundation
import Synchronization
import ZenCODERuntime

extension TerminalChat {
    /// What `/voice` and `/live` answer outside the interactive panel loop to a
    /// line that would turn them on.
    static func voiceRequiresInteractiveTerminalMessage(for mode: VoiceModeCommand.Mode) -> String {
        "ZenCODE: \(mode.command) is available only in the interactive terminal.\n"
    }

    /// Event queue of the running interactive panel loop; `nil` outside it,
    /// where live voice and live calls cannot run.
    var voiceEventQueue: TerminalChatEventQueue? {
        get { voiceModeHost.eventQueue }
        set { voiceModeHost.eventQueue = newValue }
    }

    /// `/voice [on|off|pause|resume]` and `/live [on|off|pause|resume]`. Both
    /// are independent of the active agent, survive agent and session switches,
    /// and last only for this TUI session.
    func handleVoiceCommand(_ command: String) async {
        // Both feed the panel loop's FIFO: outside the loop `/voice on`,
        // `/live on`, and the bare `/live`, which turns a call on, never reach
        // the microphone.
        if voiceEventQueue == nil,
           let parsed = VoiceModeCommand(line: command),
           parsed.action == .turnOn || (parsed.mode == .live && parsed.action == .toggle),
           await voiceSession.activeController() == nil {
            await writeFailureMessage(Self.voiceRequiresInteractiveTerminalMessage(for: parsed.mode))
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
    /// its own there. `/subscriptions` still follows the model outside the loop.
    func followVoiceModel(sessionChanged: Bool = false) async {
        refreshModelCommandFacts()
        guard voiceEventQueue != nil else { return }
        await voiceSession.followSessionModel(sessionChanged: sessionChanged)
    }

    /// `/subscriptions` is visible only with accounts to switch, and `/live`
    /// only with a ChatGPT subscription account.
    func refreshModelCommandFacts() {
        optionalCommandAvailability.accountFacts = chatSession.accountCommandFacts()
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
    /// The running panel loop, which queues what a `/live` call asks for; `nil`
    /// outside it. Weak: the loop holds the chat, which holds this host.
    weak var loop: TerminalInteractivePanelLoop?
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

    // MARK: Live voice and live calls

    /// The session of this chat, `nil` without a chat. A `/live` call is about
    /// it, and its model answers the three live voice requirements: on a live
    /// model `/voice on` starts a live voice controller, and
    /// ``VoiceModeSession/followSessionModel(sessionChanged:)`` keeps live
    /// voice on that model.
    func voiceModeChatSession() async -> ChatSessionController? {
        chat?.chatSession
    }

    // MARK: Requests by voice

    /// Queues the request behind the prompts that wait in the panel loop, and
    /// returns without waiting for the turn that runs.
    func voiceModeSubmit(_ request: ChatSpokenRequest) async -> SessionToolSubmission {
        guard let loop, !loop.isExitRequested else {
            return .refused(Self.closingChatReason)
        }
        let submission = await loop.enqueue(request.text, origin: .live(request))
        // The queue refuses only when it is full.
        guard case .refused = submission else { return submission }
        return .refused(Self.fullQueueReason)
    }

    /// Why a request by voice is not done by a chat that ends.
    static let closingChatReason =
        "The chat in the terminal is closing, so nothing was done about this request."
    /// Why a request by voice is not done when too many prompts wait.
    static let fullQueueReason =
        "The prompt queue of the terminal is full, so nothing was done about this request. "
        + "The user can ask again once a queued prompt has started."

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
