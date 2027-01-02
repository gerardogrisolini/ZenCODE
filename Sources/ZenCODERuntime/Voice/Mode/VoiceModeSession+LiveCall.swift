//
//  VoiceModeSession+LiveCall.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 02/01/27.
//
//  `/live` in the voice coordinator: a call with GPT-Live about the chat
//  session of the host, on any model that is not live. It starts on command
//  only, and it follows the session the host shows.
//

import Foundation

extension VoiceModeSession {
    /// `/live`, for every channel that runs it with ``handleCommand(_:)``: it is
    /// seen with the fact of ``ChatSessionController/accountCommandFacts()``, and
    /// is an unknown command otherwise.
    public nonisolated static let liveCommandDescriptor = ChatCommandDescriptor(
        command: VoiceModeCommand.Mode.live.command,
        summary: "talk with GPT-Live about this session",
        help: "/live starts a conversation by voice with GPT-Live about this session, whatever its model is, on the ChatGPT subscription; while it is on, /live pauses or resumes it. Use /live on, /live off, /live pause, or /live resume to say which. GPT-Live hears the microphone, gets the text of the chat, sees the screen while the session shares it, and passes what you ask for to the session, which does the work; you give consents on screen only. Esc stops the answer being spoken. /live and /voice turn each other off, and a live model, which already speaks by itself, does not need /live.",
        scope: .channel,
        availability: .chatGPTSubscription,
        availableDuringGeneration: true
    )

    /// What `/live` answers while a live model is selected.
    static let liveCallNotNeededMessage = "Live: the selected model is a live model and already speaks by itself, so /live does not start.\n"
    /// Shown when a live model is selected during a live call.
    static let liveCallStoppedMessage = "Live: off; the selected model is a live model and already speaks by itself.\n"
    /// What `/live` answers on a host without a chat session.
    static let liveCallWithoutSessionMessage = "ZenCODE: /live needs a chat session, and there is none here.\n"

    // MARK: - Start

    /// `/live on`, and `/live` while it is off.
    func turnOnLiveCall() async {
        guard await !isAlreadyOn(.live), let host else { return }
        guard await !host.voiceModeUsesRealtimeModel() else {
            await showSystemMessage(Self.liveCallNotNeededMessage)
            return
        }
        await startLiveCall(beginLiveCall())
    }

    /// Announces a start, which `/live off`, ``stop()`` or a later start call
    /// off by changing `pendingLiveCall`.
    private func beginLiveCall() -> UInt64 {
        let generation = newGeneration()
        pendingLiveCall = generation
        return generation
    }

    /// Starts the call announced as `generation`, about the session the host
    /// shows now. A paused one opens no microphone until it is resumed.
    private func startLiveCall(_ generation: UInt64, isPaused: Bool = false) async {
        let session = await host?.voiceModeChatSession()
        guard pendingLiveCall == generation else { return }
        // Created before anything is stopped: when no feature can carry a call,
        // `/voice` goes on.
        let creation: VoiceModeControllerCreation = session.map {
            makeLiveCallController(
                $0, makeRequestSubmission(to: $0), makeCallbacks(generation: generation, isLiveCall: true)
            )
        } ?? .unavailable(Self.liveCallWithoutSessionMessage)
        let controller: any VoiceModeController
        switch creation {
        case let .ready(ready):
            controller = ready
        case let .unavailable(message):
            pendingLiveCall = nil
            await showFailureMessage(message)
            return
        }
        if isPaused {
            await controller.setPaused(true)
        }
        await freeMicrophone()
        // A controller that never started holds nothing.
        guard pendingLiveCall == generation else { return }
        pendingLiveCall = nil
        liveCallSession = session
        var facts = ControllerFacts(isStartPending: true)
        facts.isLiveCall = true
        facts.isPaused = isPaused
        await run(controller, generation: generation, facts: facts)
    }

    // MARK: - Requests

    /// Hands what the user asks for in a live call about `session` to it, and to
    /// the queue of the host that shows it. The host is kept with a request that
    /// a turn was handed, which may outlive the call.
    private func makeRequestSubmission(
        to session: ChatSessionController
    ) -> LiveCallController.RequestSubmission {
        { [weak self, weak session] request in
            guard let session, let host = await self?.host,
                  await host.voiceModeChatSession() === session else {
                return .refused(reason: Self.otherSessionReason)
            }
            return await session.submitSpokenRequest(request) { await host.voiceModeSubmit($0) }
        }
    }

    /// Why a request is not done while the host changes session.
    nonisolated static let otherSessionReason =
        "The chat is moving to another session. The user can ask again in a moment."

    // MARK: - Session of the host

    /// Ends the live call when the model of the host became live, and opens it
    /// again, paused if it was, when the host shows another chat session.
    /// Returns whether the model is live.
    ///
    /// The session is compared first, before anything that takes time: a call
    /// whose session was replaced ends by itself within a second, with a notice
    /// that is of no use to the user.
    @discardableResult
    func followLiveCall() async -> Bool {
        var moved: (start: UInt64, isPaused: Bool)?
        if let call = controller, facts.isLiveCall,
           let session = await host?.voiceModeChatSession(),
           session !== liveCallSession,
           controller === call {
            let start = beginLiveCall()
            // Read from the controller, which knows of a pause in progress.
            let isPaused = await call.isPaused
            moved = (start, isPaused)
            if controller === call {
                await endController()
            }
        }
        guard await host?.voiceModeUsesRealtimeModel() == true else {
            if let moved {
                await startLiveCall(moved.start, isPaused: moved.isPaused)
            }
            return false
        }
        if isRunning(.live) || pendingLiveCall != nil {
            await stop()
            await showSystemMessage(Self.liveCallStoppedMessage)
        }
        return true
    }

    // MARK: - Reports of the controller

    /// The live call `generation` ended on its own because of `message`. One
    /// that was stopped or replaced meanwhile has nothing to tell.
    ///
    /// A channel reports another session only once its model is loaded, which
    /// may take longer than the call needs to find out: the call then moves to
    /// the new session from here, without the notice.
    func liveCallDidFail(_ message: String, generation: UInt64) async {
        guard generation == controllerGeneration else { return }
        await followLiveCall()
        guard generation == controllerGeneration else { return }
        await showFailureMessage(message)
        _ = await activeController()
    }
}
