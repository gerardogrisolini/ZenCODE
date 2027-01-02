//
//  VoiceModeSessionHost.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  What a channel does for the live voice coordinator (`VoiceModeSession`):
//  it shows the session's texts, attaches the live voice of its model, and
//  carries the controller's events into its serialized context. The terminal
//  and a host app implement it; nothing here is persisted.
//

import Foundation

/// The channel a ``VoiceModeSession`` speaks for: the terminal, or the active
/// window of a host app. The session calls the isolated requirements on the
/// chat actor and awaits them, so each one returns quickly, like a
/// presenter call.
///
/// The `nonisolated` requirement is called from the voice controller's own
/// context, also while the channel awaits the controller (the end of a spoken
/// answer is reported from inside `/voice pause` and `/voice off`): it never
/// waits on the channel's serialized context. It puts its event in that
/// context, in order (the terminal uses its event FIFO), and the channel then
/// hands it back to the session from there with
/// ``VoiceModeSession/speakingChanged(_:)``.
@ChatSessionActor
public protocol VoiceModeSessionHost: AnyObject, Sendable {
    // MARK: Texts

    /// Shows a notice of live voice, e.g. `Voice: off.` or the controller's
    /// `Voice: listening …`. The text ends with a newline.
    func voiceModeShowSystemMessage(_ text: String) async
    /// Shows a failure of live voice, e.g. that it is off or cannot run here.
    /// The text ends with a newline.
    func voiceModeShowFailureMessage(_ text: String) async

    // MARK: Lifecycle

    /// Live voice started on this host, or this host became the session's
    /// host while it runs.
    func voiceModeDidStart() async
    /// Live voice stopped, or this host stopped being the session's host
    /// while it ran: show that nothing is being spoken.
    func voiceModeDidStop() async

    // MARK: Live voice

    /// The chat session this host shows now: a live call (`/live`) is about it,
    /// and moves to another one when it changes (see
    /// ``VoiceModeSession/followSessionModel(sessionChanged:)``). It also answers
    /// the three requirements below for a host that does not implement them.
    /// `nil`, the default, when there is none: `/live` then cannot start.
    func voiceModeChatSession() async -> ChatSessionController?
    /// Puts what the user asked for in a live call in the queue of the prompts of
    /// ``voiceModeChatSession()``, and returns at once with what became of it:
    /// it starts now, it waits, or it is refused, for a reason in one or more
    /// whole sentences for the user.
    ///
    /// The session calls it when no turn can take the request while it runs (see
    /// ``ChatSessionController/submitSpokenRequest(_:enqueue:)``), and also right
    /// before a turn ends, from inside it and even once the call is over, for
    /// what the turn did not read. So it never waits for the turn that is
    /// running, and the request waits behind it.
    ///
    /// The text of the request is the prompt of its turn and what the chat shows.
    /// It was heard, not typed: it never runs as a command, and mentions nobody.
    /// The turn carries the request in ``ChatTurnRequest/spokenRequest``, which
    /// is what connects its answer with the call. The default refuses.
    func voiceModeSubmit(_ request: ChatSpokenRequest) async -> SessionToolSubmission
    /// Whether the model of this host's session runs on a live voice provider:
    /// `/voice on` then starts a live voice controller on the link the host
    /// attaches, and ``VoiceModeSession/followSessionModel()`` keeps live
    /// voice on that model. `false` when the host has no live voice.
    func voiceModeUsesRealtimeModel() async -> Bool
    /// Attaches the live voice of the provider of this host's model and hands
    /// it to the session, which owns it from now on: microphone audio in,
    /// events out. `nil` when the selected model has no live voice after all.
    /// A failure explains why; the session shows it as the reason `/voice on`
    /// could not start.
    func voiceModeAttachRealtimeVoice() async throws -> RealtimeVoiceLink?
    /// Names the model of this host's session (the provider's model id, say),
    /// so live voice can tell that the model changed: live voice the user
    /// switched off, or that stopped by itself, stays off until the user turns
    /// it on or the host selects another live model (see
    /// ``VoiceModeSession/followSessionModel(sessionChanged:)``). `nil` when
    /// the host cannot tell; an unknown model never counts as another one.
    func voiceModeModelIdentifier() async -> String?

    // MARK: From the controller's context

    /// The controller started (`true`) or stopped (`false`) playing a spoken
    /// answer: show it at once (the terminal's `Esc` stops it), then hand it
    /// to ``VoiceModeSession/speakingChanged(_:)`` from the serialized
    /// context. Reported from inside calls the channel awaits, so it must not
    /// wait for room there: the terminal offers the event and retries a full
    /// FIFO from a task of its own.
    nonisolated func voiceModeDeliverSpeakingChanged(_ isSpeaking: Bool) async
}

extension VoiceModeSessionHost {
    /// A channel without a chat session to offer.
    public func voiceModeChatSession() async -> ChatSessionController? { nil }

    /// A channel that takes no requests by voice.
    public func voiceModeSubmit(_: ChatSpokenRequest) async -> SessionToolSubmission {
        .refused("This chat takes no requests by voice. The user has to write them in it.")
    }

    /// The model of ``voiceModeChatSession()``. Without one the channel has no
    /// live voice: no model is a live one.
    public func voiceModeUsesRealtimeModel() async -> Bool {
        await voiceModeChatSession()?.usesRealtimeVoiceModel() ?? false
    }

    /// The live voice of ``voiceModeChatSession()``. Without one the channel has
    /// no live voice and attaches no link.
    public func voiceModeAttachRealtimeVoice() async throws -> RealtimeVoiceLink? {
        try await voiceModeChatSession()?.attachRealtimeVoice()
    }

    /// The model of ``voiceModeChatSession()``, as a status bar names it. Without
    /// one the channel cannot name its model: live voice that was switched off
    /// stays off until `/voice on`.
    public func voiceModeModelIdentifier() async -> String? {
        await voiceModeChatSession()?.statusModel().modelID
    }
}

/// What a ``VoiceModeSession`` is doing, for a status bar and for `Esc`.
public struct VoiceModeSessionState: Sendable, Equatable {
    /// A controller runs: `/voice on` or `/live on` started it and it neither
    /// stopped nor failed.
    public var isOn: Bool
    /// Reads assistant messages only; no microphone is open.
    public internal(set) var isTextToSpeech = false
    /// A call with GPT-Live about the chat session, which `/live` started: the
    /// model of the session is not the one that listens and speaks.
    public internal(set) var isLiveCall = false
    /// Live voice is on but neither listens nor plays answers.
    public var isPaused: Bool
    /// A spoken answer is playing, as the controller reported it through
    /// ``VoiceModeSession/speakingChanged(_:)``: `Esc` stops it.
    public var isSpeaking: Bool
    /// Live voice is on but does not hear the microphone yet: its controller
    /// is starting (see ``VoiceModeCallbacks/listeningChanged``). The session
    /// publishes it only while live voice is on, neither paused nor speaking.
    public var isStarting: Bool

    public static let off = VoiceModeSessionState(isOn: false, isPaused: false, isSpeaking: false)

    public init(isOn: Bool, isPaused: Bool, isSpeaking: Bool, isStarting: Bool = false) {
        self.isOn = isOn
        self.isPaused = isPaused
        self.isSpeaking = isSpeaking
        self.isStarting = isStarting
    }
}
