//
//  TerminalChat+Voice.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 07/09/26.
//
//  The terminal's voice mode: `VoiceModeSession` coordinates it as in every
//  channel, and `TerminalVoiceModeHost` is its host here (the terminal's
//  texts, the prompt draft of the interactive reader, the panel loop's FIFO).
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
    /// where voice mode cannot run.
    var voiceEventQueue: TerminalChatEventQueue? {
        get { voiceModeHost.eventQueue }
        set { voiceModeHost.eventQueue = newValue }
    }

    /// `/voice [on|off|pause|resume]`. Voice mode is independent of the active
    /// agent, survives agent and session switches, and lasts only for this TUI
    /// session.
    func handleVoiceCommand(_ command: String) async {
        // Voice mode feeds the panel loop's FIFO: outside the loop
        // `/voice on` never reaches the microphone or speech recognition.
        if VoiceModeSession.commandAction(for: command) == .turnOn,
           voiceEventQueue == nil,
           await voiceSession.activeController() == nil {
            await writeFailureMessage(Self.voiceRequiresInteractiveTerminalMessage)
            return
        }
        await voiceSession.handleCommand(command)
    }

    /// Follows the model of this chat with voice mode (see
    /// ``VoiceModeSession/followSessionModel()``): on a model that runs live
    /// voice the provider hears the microphone and speaks by itself, on every
    /// other model voice mode dictates. Called when the model changes and when
    /// the panel loop starts. Outside the loop (`-p`, ACP, and every
    /// non-interactive mode, where ``voiceEventQueue`` is `nil`) it does
    /// nothing: a model change never starts voice mode on its own there.
    func followVoiceModel(sessionChanged: Bool = false) async {
        guard voiceEventQueue != nil else { return }
        await voiceSession.followSessionModel(sessionChanged: sessionChanged)
    }

    /// The instruction that goes out with a prompt (see
    /// ``VoiceModeSession/turnInstruction()``). The runtime merges it into
    /// the outgoing copy of the user message only (see
    /// ``AgentTurnInstructionContext``): it never enters history or snapshots.
    func voiceTurnInstruction() async -> String? {
        await voiceSession.turnInstruction()
    }

    func stopVoiceMode() async {
        await voiceSession.stop()
    }

    /// Offers the runtime loop a comment the root agent wrote before a tool
    /// call, to be read aloud. The loop reads it only while the turn runs,
    /// nothing else is being read and no live-chat question is in progress
    /// (see ``VoiceModeSession/speakCommentary(_:duringTurn:)``); otherwise
    /// the comment is dropped and stays on screen only.
    ///
    /// Not `async` and non-blocking on purpose: generation must never wait on
    /// the terminal FIFO. `offer` is used instead of a backpressure send, so a
    /// full queue simply drops the comment, like any other comment that cannot
    /// be read right away. Does nothing without a voice controller or an
    /// interactive panel loop, or for a blank comment.
    func offerVoiceCommentary(_ text: String, generation: UInt64? = nil) {
        guard generation == nil || generation == voiceCommentaryGeneration,
              voiceCommentaryAgentID == nil,
              voiceController != nil,
              let voiceEventQueue,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        _ = voiceEventQueue.offer(.voiceCommentary(text, generation: voiceCommentaryGeneration))
    }

    /// Only live tool starts of the currently selected agent enter the FIFO.
    func offerSubAgentVoiceCommentary(_ event: DirectSubAgentToolEvent) {
        guard case .started = event.lifecycle,
              event.agentID == voiceCommentaryAgentID,
              let commentary = event.commentary,
              voiceController != nil,
              let voiceEventQueue,
              !commentary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        _ = voiceEventQueue.offer(.voiceCommentary(
            commentary, agentID: event.agentID, generation: voiceCommentaryGeneration
        ))
    }

    /// Set the source before suspending, so in-flight events see the new epoch.
    func setVoiceCommentaryAgent(_ agentID: String?) async {
        guard voiceCommentaryAgentID != agentID else { return }
        voiceCommentaryAgentID = agentID
        voiceCommentaryGeneration &+= 1
        await voiceSession.interruptPlayback()
    }

    func deliverVoiceCommentary(
        _ text: String, agentID: String?, generation: UInt64, isGenerating: Bool
    ) async {
        guard generation == voiceCommentaryGeneration,
              agentID == voiceCommentaryAgentID else { return }
        await voiceSession.speakCommentary(text, duringTurn: agentID != nil || isGenerating)
        // A panel can close outside the FIFO while the voice controller is
        // suspended. Stop a stale reading that started after that switch.
        if generation != voiceCommentaryGeneration {
            await voiceSession.interruptPlayback()
        }
    }

    func voiceTurnDidEnd(finalAnswer: String?) async {
        let generation = voiceCommentaryGeneration
        let answer = voiceCommentaryAgentID == nil ? finalAnswer : nil
        await voiceSession.turnDidEnd(finalAnswer: answer)
        if answer != nil, generation != voiceCommentaryGeneration {
            await voiceSession.interruptPlayback()
        }
    }

    /// Stops the answer being read aloud, e.g. after Esc (see
    /// ``VoiceModeSession/interruptPlayback()``).
    func interruptVoicePlayback() async {
        await voiceSession.interruptPlayback()
    }

    /// A dictated utterance that is not part of the live-chat dialogue is
    /// handled like a typed line, so it also answers a pending plan or
    /// workflow question and queues while a turn runs. Text that would read
    /// as a slash command is always sent as a plain prompt (see
    /// ``VoiceModeDictatedInput``).
    nonisolated static func dictatedPromptEvent(for input: VoiceModeDictatedInput) -> TerminalChatRuntimeEvent {
        switch input {
        case let .plainPrompt(prompt):
            .voicePromptCompleted(
                TerminalVoicePromptResult(origin: .local, outcome: .success(prompt))
            )
        case let .line(line):
            .input(.submitted(line))
        }
    }
}

/// What the panel loop did with a submitted line or a dictated prompt.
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
/// like every command's, previews and sends go straight to the interactive
/// reader's draft, and the controller's events reach the panel loop through
/// its FIFO, whose single consumer hands them back to the session in order.
/// What only the running loop knows (the observed room, the shared-chat
/// reader, how a typed line runs) is installed in ``loop`` while it runs.
@ChatSessionActor
final class TerminalVoiceModeHost: VoiceModeSessionHost {
    /// The panel loop's side of the host.
    struct LoopBindings {
        /// The participants of the room the loop observes.
        let participants: () async -> [AgentSharedChat.Participant]
        let isUnread: (UUID) -> Bool
        /// Marks a message read aloud as read and repaints the dock.
        let markRead: (UUID) async -> Void
        /// Handles a dictated line like a typed one, and tells what it did.
        let submitLine: (String) async -> TerminalSubmittedInputOutcome
        /// Runs or queues a dictated plain prompt, and tells what it did.
        let submitPrompt: (TerminalVoicePromptResult) async -> TerminalSubmittedInputOutcome
    }

    static let refusedDictationMessage = "Voice: the dictation was not sent. Press ↑ to recall it.\n"

    weak var chat: TerminalChat?
    weak var session: VoiceModeSession?
    var loop: LoopBindings?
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

    func voiceModeDidStart() async {
        // An edit that turns the dictation shown in the draft into ordinary
        // text makes voice forget what it accumulated for it.
        reader.setVoiceDictationEndedHandler { [weak session = self.session] id in
            session?.dictationEnded(through: id)
        }
    }

    func voiceModeDidStop() async {
        reader.setVoiceDictationEndedHandler(nil)
        await reader.setPanelSpeaking(false)
    }

    // MARK: Live voice

    /// Whether the model of this chat's session runs on a live voice provider:
    /// `/voice on` then starts a live voice controller instead of dictation,
    /// and ``VoiceModeSession/followSessionModel()`` keeps voice mode on that
    /// model. `false` without a chat.
    func voiceModeUsesRealtimeModel() async -> Bool {
        await chat?.chatSession.usesRealtimeVoiceModel() ?? false
    }

    /// Attaches the live voice of this chat's selected model, or `nil` when it
    /// has none after all. The session owns the link from here on.
    func voiceModeAttachRealtimeVoice() async throws -> RealtimeVoiceLink? {
        try await chat?.chatSession.attachRealtimeVoice()
    }

    /// The model of this chat's session, as its status bar names it: voice
    /// mode that was switched off stays off until another live model is
    /// selected (see ``VoiceModeSession/followSessionModel(sessionChanged:)``).
    func voiceModeModelIdentifier() async -> String? {
        chat?.chatSession.statusModel().modelID
    }

    // MARK: Dictation

    func voiceModeSubmitDictation(_ input: VoiceModeDictatedInput) async -> Bool {
        guard let loop else { return true }
        let text: String
        switch input {
        case let .line(line):
            text = line
        case let .plainPrompt(prompt):
            text = prompt
        }
        let outcome: TerminalSubmittedInputOutcome
        switch TerminalChat.dictatedPromptEvent(for: input) {
        case let .input(.submitted(line)):
            outcome = await loop.submitLine(line)
        case let .voicePromptCompleted(result):
            outcome = await loop.submitPrompt(result)
        default:
            outcome = .handled
        }
        switch outcome {
        case .handled:
            return true
        case .endsLoop:
            return false
        case .refused:
            // A typed line the terminal refuses stays in the prompt history;
            // a dictation, which the voice send takes out of the draft
            // without recording it, is recorded now, so ↑ recalls it.
            reader.recordHistory(text)
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                await chat?.writeSystemMessage(Self.refusedDictationMessage)
            }
            return true
        }
    }

    // MARK: Shared chat

    func voiceModeSharedChatParticipants() async -> [AgentSharedChat.Participant] {
        await loop?.participants() ?? []
    }

    func voiceModeIsSharedChatMessageUnread(_ id: UUID) async -> Bool {
        loop?.isUnread(id) ?? true
    }

    func voiceModeMarkSharedChatMessageRead(_ id: UUID) async {
        await loop?.markRead(id)
    }

    func voiceModeAdmitsInput() async -> Bool {
        await chat?.admitTerminalInput() ?? false
    }

    func voiceModeIsActiveSharedChatDestination(
        _ destination: AgentSharedChat.Destination
    ) async -> Bool {
        await chat?.isCurrentSharedChatDirectDestination(destination) ?? false
    }

    func voiceModeSendSharedChatMessage(
        _ text: String,
        to destination: AgentSharedChat.Destination
    ) async -> Bool {
        await chat?.sendSharedChatMention(
            TerminalChat.SharedChatMentionRoute(destination: destination, text: text)
        ) ?? false
    }

    // MARK: From the controller's context

    nonisolated func voiceModeDictationChanged(id: UInt64, text: String) async {
        // Straight to the reader, not through the event queue: a preview
        // must reach the draft before the send that takes it, and it is
        // reported from inside `setPaused` and `stop`, which the runtime loop
        // itself awaits, so waiting for a full queue could block its only
        // consumer.
        reader.setVoiceDictation(id: id, text: text)
    }

    nonisolated func voiceModeTakeDictation(id: UInt64, text: String) async -> String? {
        reader.takeVoiceDictation(id: id, text: text)
    }

    nonisolated func voiceModeDeliverUtterance(_ text: String) async {
        guard let eventQueue else { return }
        _ = await eventQueue.sendWithBackpressure(.voiceUtterance(text))
    }

    nonisolated func voiceModeDeliverSpeakingChanged(_ isSpeaking: Bool) async {
        await reader.setPanelSpeaking(isSpeaking)
        guard let eventQueue else { return }
        // Reported from inside `speak`, `interruptPlayback`, `setPaused` and
        // `stop`, which the runtime loop itself awaits: waiting here for a
        // full queue would block its only consumer. Only a full queue is
        // retried, from a task of its own.
        if eventQueue.offer(.voiceSpeakingChanged(isSpeaking)) == .rejectedFull {
            Task(name: "ZenCODE.TUI.voice-speaking-changed") {
                _ = await eventQueue.sendWithBackpressure(.voiceSpeakingChanged(isSpeaking))
            }
        }
    }

    nonisolated func voiceModeDeliverAnswerDeadline(_ token: UUID) async {
        guard let eventQueue else { return }
        _ = await eventQueue.sendWithBackpressure(.voiceDialogueTimedOut(token))
    }
}
