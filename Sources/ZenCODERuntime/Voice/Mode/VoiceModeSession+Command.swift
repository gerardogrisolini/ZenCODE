//
//  VoiceModeSession+Command.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation

extension VoiceModeSession {
    // MARK: Command

    /// Runs `line`, the whole `/voice [on|off|pause|resume]` or
    /// `/live [on|off|pause|resume]` command; a line that names neither does
    /// nothing. Each command acts on its own mode only, and turning one on
    /// stops the other first, since there is one microphone. Bare `/voice`
    /// and `/live` pause what is on and resume what is paused, and `/live`
    /// turns on when it is off. The outcome is shown through the host, with the
    /// terminal's texts.
    ///
    /// `/voice off` is remembered: following the model starts live voice
    /// again only after `/voice on`, or on another live model (see
    /// ``followSessionModel(sessionChanged:)``). On other models `/voice on`
    /// enables text-to-speech without changing the live voice opt-out. `/live`
    /// never changes it, and does not start on a live model, which already
    /// speaks by itself.
    public func handleCommand(_ line: String) async {
        guard let command = VoiceModeCommand(line: line) else { return }
        let mode = command.mode
        switch command.action {
        case .turnOn:
            await turnOn(mode)
        case .turnOff:
            await turnOff(mode)
        case .pause:
            await setPaused(true, in: mode)
        case .resume:
            await setPaused(false, in: mode)
        case .toggle:
            if let controller = await activeController(of: mode) {
                await setPaused(!(await controller.isPaused), in: mode)
            } else if mode == .live {
                await turnOn(mode)
            } else {
                await showOffMessage(of: mode)
            }
        case .usage:
            await showSystemMessage("Usage: \(mode.command) [on|off|pause|resume]\n")
        }
    }

    private func turnOn(_ mode: VoiceModeCommand.Mode) async {
        switch mode {
        case .voice:
            await turnOn(requestedByUser: true)
        case .live:
            await turnOnLiveCall()
        }
    }

    /// Whether `mode` is on, which is then shown: there is nothing to start.
    func isAlreadyOn(_ mode: VoiceModeCommand.Mode) async -> Bool {
        guard let controller = await activeController(of: mode) else { return false }
        let state = await controller.isPaused ? " (paused). \(mode.command) resume resumes it" : ""
        await showSystemMessage("\(mode.label): already on\(state).\n")
        return true
    }

    /// Following a model can start live voice, but never text-to-speech.
    func turnOn(requestedByUser: Bool) async {
        guard await !isAlreadyOn(.voice) else { return }
        guard let host else { return }
        let usesRealtime = await host.voiceModeUsesRealtimeModel()
        if usesRealtime {
            if requestedByUser { optOut = nil }
            guard optOut == nil else { return }
            lastModelIdentifier = await host.voiceModeModelIdentifier()
        } else if !requestedByUser {
            return
        }
        // A failed controller is replaced, and a live call ends.
        await stop()
        let generation = newGeneration()
        let callbacks = makeCallbacks(generation: generation)
        let creation = usesRealtime
            ? await liveVoiceCreation(host: host, callbacks: callbacks)
            : makeTextToSpeechController(callbacks)
        let controller: any VoiceModeController
        switch creation {
        case let .ready(ready):
            controller = ready
        case let .unavailable(message):
            await showFailureMessage(message)
            return
        }
        // What started while the controller was created gives way to it.
        await freeMicrophone()
        // The user switched live voice off while the controller was created.
        if !requestedByUser, optOut != nil {
            await controller.stop()
            return
        }
        // On, and starting until `start()` returns.
        await run(controller, generation: generation, facts: ControllerFacts(isStartPending: usesRealtime))
    }

    /// Makes `controller` the one that runs, and starts it.
    func run(_ controller: any VoiceModeController, generation: UInt64, facts: ControllerFacts) async {
        self.controller = controller
        controllerGeneration = generation
        self.facts = facts
        publishState()
        await host?.voiceModeDidStart()
        // Starting may wait on the system permission prompts or on the
        // provider connection; never hold the channel on it. The controller
        // reports when it listens.
        controllerStart = Task(name: "ZenCODE.voice-start") { [weak self] in
            await controller.start()
            await self?.controllerDidStart(generation: generation)
        }
    }

    /// The controller of a live voice model: the host attaches the link of the
    /// provider first, since a live voice controller runs on it. A model whose
    /// host attaches no link, and a link that cannot be attached, are failures
    /// of `/voice on`; so is a link the factory has no controller for, which is
    /// then closed.
    private func liveVoiceCreation(
        host: any VoiceModeSessionHost,
        callbacks: VoiceModeCallbacks
    ) async -> VoiceModeControllerCreation {
        let link: RealtimeVoiceLink
        do {
            guard let attached = try await host.voiceModeAttachRealtimeVoice() else {
                return .unavailable(Self.liveVoiceFailure(reason: Self.liveVoiceUnsupportedReason))
            }
            link = attached
        } catch {
            return .unavailable(Self.liveVoiceFailure(reason: error.localizedDescription))
        }
        let creation = makeRealtimeController(link, callbacks)
        if case .unavailable = creation {
            await link.close()
        }
        return creation
    }

    /// What `/voice on` shows when the live voice of the selected model cannot
    /// start.
    static func liveVoiceFailure(reason: String) -> String {
        "\(liveVoiceFailurePrefix)\(reason)\n"
    }

    /// `/voice off` and `/live off`. `/voice off` is remembered, on the model
    /// the host runs now, so that following the model does not start live voice
    /// again. Also when live voice was off already, e.g. stopped by itself.
    private func turnOff(_ mode: VoiceModeCommand.Mode) async {
        var wasOn = await activeController(of: mode) != nil
        switch mode {
        case .voice:
            if await host?.voiceModeUsesRealtimeModel() == true {
                let modelIdentifier = await host?.voiceModeModelIdentifier()
                optOut = OptOut(modelIdentifier: modelIdentifier)
                lastModelIdentifier = modelIdentifier
            }
        case .live:
            // Also a call that still waits for the microphone.
            wasOn = wasOn || pendingLiveCall != nil
            pendingLiveCall = nil
        }
        if isRunning(mode) {
            await endController()
        }
        await showSystemMessage(wasOn ? "\(mode.label): off.\n" : "\(mode.label): already off.\n")
    }

    /// Resumes what is on and paused, on command, whether it was paused with
    /// `/voice pause` or `/live pause` or paused itself after a long
    /// inactivity: the controller listens and hears the provider again, and the
    /// host is shown the result like for `/voice resume` or `/live resume`,
    /// which run this. What is off is not started: that is `/voice on` or
    /// `/live on`.
    public func resume() async {
        await setPaused(false, in: facts.isLiveCall ? .live : .voice)
    }

    private func setPaused(_ paused: Bool, in mode: VoiceModeCommand.Mode) async {
        guard let controller = await activeController(of: mode) else {
            if paused, mode == .live {
                // A call that still waits for the microphone never opens it.
                pendingLiveCall = nil
            }
            await showOffMessage(of: mode)
            return
        }
        let changed = await controller.setPaused(paused)
        if self.controller === controller {
            facts.isPaused = paused
            publishState()
        }
        let label = mode.label
        switch (paused, changed) {
        case (true, true):
            await showSystemMessage("\(label): paused; not listening or reading answers aloud. \(mode.command) resumes it.\n")
        case (true, false):
            await showSystemMessage("\(label): already paused.\n")
        case (false, true):
            await showSystemMessage("\(label): resumed.\n")
        case (false, false):
            await showSystemMessage("\(label): already \(state.isTextToSpeech ? "on" : "listening").\n")
        }
    }

    /// Stops live voice, text-to-speech, or the live call, without a message:
    /// the controller is stopped and the host told
    /// ``VoiceModeSessionHost/voiceModeDidStop()``. `/voice on` or `/live on`
    /// starts it again. Returns once the microphone is released.
    public func stop() async {
        pendingLiveCall = nil
        await endController()
    }

    /// Forgets the controller without awaiting anything, and returns it for
    /// the caller to stop: the synchronous fallback of a channel's teardown.
    package func detachController() -> (any VoiceModeController)? {
        let controller = self.controller
        pendingLiveCall = nil
        self.controller = nil
        controllerGeneration = nil
        facts = ControllerFacts()
        publishState()
        return controller
    }
}
