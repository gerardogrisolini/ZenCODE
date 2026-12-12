//
//  VoiceModeController.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The platform-neutral contract of live voice: a controller hears the
//  microphone for the provider of a live voice model and plays what it
//  answers. Audio is never persisted.
//

import Foundation

/// Where a voice controller reports what happens. Only ``VoiceModeSession``
/// builds them, and hands them to the controller it creates; a test
/// controller calls them to pretend it started or stopped speaking.
public struct VoiceModeCallbacks: Sendable {
    /// A notice of the controller, e.g. that it listens; ends with a newline.
    public let systemMessage: @Sendable (String) async -> Void
    /// A failure of the controller; ends with a newline.
    public let failureMessage: @Sendable (String) async -> Void
    /// The controller started (`true`) or stopped (`false`) playing a spoken
    /// answer, so `Esc` can stop it.
    public let speakingChanged: @Sendable (Bool) async -> Void
    /// The controller hears the microphone (`true`) or does not although
    /// live voice is on and not paused (`false`), e.g. while it starts. A
    /// controller that never reports it is taken to listen from the moment
    /// ``VoiceModeController/start()`` returns.
    public let listeningChanged: @Sendable (Bool) async -> Void
    /// The controller paused itself, e.g. after a long inactivity, without
    /// being asked to (see ``VoiceModeController/setPaused(_:)``). The session
    /// then shows the state as paused and the text, which says why and how to
    /// resume; it ends with a newline. Nothing but the audio is suspended:
    /// the conversation, its tools and the agents it started keep running.
    public let autoPaused: @Sendable (String) async -> Void

    init(
        systemMessage: @escaping @Sendable (String) async -> Void,
        failureMessage: @escaping @Sendable (String) async -> Void,
        speakingChanged: @escaping @Sendable (Bool) async -> Void,
        listeningChanged: @escaping @Sendable (Bool) async -> Void = { _ in },
        autoPaused: @escaping @Sendable (String) async -> Void = { _ in }
    ) {
        self.systemMessage = systemMessage
        self.failureMessage = failureMessage
        self.speakingChanged = speakingChanged
        self.listeningChanged = listeningChanged
        self.autoPaused = autoPaused
    }
}

/// One platform's live voice: the provider hears the microphone and speaks
/// its answers. ``VoiceModeSession`` drives it; a host app implements it only
/// to give the session a test controller (see
/// ``VoiceModeSession/init(makeRealtimeController:)``), which records and plays
/// nothing.
public protocol VoiceModeController: Actor {
    /// `false` once the controller failed or was stopped; `/voice on` then
    /// starts a new one.
    var isActive: Bool { get }
    /// A paused controller neither listens nor plays answers.
    var isPaused: Bool { get }
    /// `true` while a spoken answer is playing.
    var isSpeaking: Bool { get }

    /// Starts listening. It may wait on the system permission prompts or on
    /// the provider connection; the session never awaits it on the channel's
    /// path.
    func start() async
    func stop() async
    /// Stops the answer being played, e.g. after `Esc`.
    func interruptPlayback() async
    /// Returns `false` when already in the requested state.
    @discardableResult
    func setPaused(_ paused: Bool) async -> Bool
}

/// What a controller factory of ``VoiceModeSession`` returns.
public enum VoiceModeControllerCreation: Sendable {
    /// The controller to run; the session starts it.
    case ready(any VoiceModeController)
    /// Live voice cannot run here; the message, which ends with a newline,
    /// explains why.
    case unavailable(String)
}
