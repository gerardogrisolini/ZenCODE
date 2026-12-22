//
//  VoiceModeSession+Command.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Synchronization

extension VoiceModeSession {
    // MARK: Command

    /// The `/voice` subcommand of `line`.
    package nonisolated static func commandAction(for line: String) -> VoiceModeCommandAction {
        VoiceModeCommandAction(argument: ChatCommandRegistry.arguments(from: line, commandPrefix: "/voice"))
    }

    /// Runs `line`, the whole `/voice [on|off|pause|resume]` command; bare
    /// `/voice` pauses a listening live voice and resumes a paused one. The
    /// outcome is shown through the host, with the terminal's texts.
    /// `/voice off` is remembered: following the model starts live voice
    /// again only after `/voice on`, or on another live model (see
    /// ``followSessionModel(sessionChanged:)``). On other models `/voice on`
    /// enables text-to-speech without changing the live voice opt-out.
    public func handleCommand(_ line: String) async {
        switch Self.commandAction(for: line) {
        case .turnOn:
            await turnOn(requestedByUser: true)
        case .turnOff:
            await turnOff()
        case .pause:
            await setPaused(true)
        case .resume:
            await resume()
        case .togglePause:
            guard let controller = await activeController() else {
                await showOffMessage()
                return
            }
            await setPaused(!(await controller.isPaused))
        case .usage:
            await showSystemMessage(VoiceModeCommandAction.usageMessage)
        }
    }

    /// Following a model can start live voice, but never text-to-speech.
    func turnOn(requestedByUser: Bool) async {
        if let controller = await activeController() {
            let state = await controller.isPaused ? " (paused). /voice resume resumes it" : ""
            await showSystemMessage("Voice: already on\(state).\n")
            return
        }
        guard let host else { return }
        let usesRealtime = await host.voiceModeUsesRealtimeModel()
        if usesRealtime {
            if requestedByUser { optOut = nil }
            guard optOut == nil else { return }
            lastModelIdentifier = await host.voiceModeModelIdentifier()
        } else if !requestedByUser {
            return
        }
        // A failed controller is replaced.
        await stop()
        controllerGeneration &+= 1
        let generation = controllerGeneration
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
        // The user switched live voice off while the controller was created.
        if !requestedByUser, optOut != nil {
            await controller.stop()
            return
        }
        self.controller = controller
        // On, and starting until `start()` returns.
        facts = ControllerFacts(isStartPending: usesRealtime)
        publishState()
        await self.host?.voiceModeDidStart()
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

    /// `/voice off`: stops live voice and remembers it, on the model the host
    /// runs now, so that following the model does not start it again. Also
    /// when live voice was off already, e.g. stopped by itself.
    private func turnOff() async {
        let wasOn = await activeController() != nil
        if await host?.voiceModeUsesRealtimeModel() == true {
            let modelIdentifier = await host?.voiceModeModelIdentifier()
            optOut = OptOut(modelIdentifier: modelIdentifier)
            lastModelIdentifier = modelIdentifier
        }
        await stop()
        await showSystemMessage(wasOn ? "Voice: off.\n" : "Voice: already off.\n")
    }

    /// Resumes a paused live voice on command, whether it was paused with
    /// `/voice pause` or paused itself after a long inactivity: the controller
    /// listens and hears the provider again, and the host is shown the result
    /// like for `/voice resume`, which runs this. Live voice that is off is
    /// not started: that is `/voice on`.
    public func resume() async {
        await setPaused(false)
    }

    private func setPaused(_ paused: Bool) async {
        guard let controller = await activeController() else {
            await showOffMessage()
            return
        }
        let changed = await controller.setPaused(paused)
        if self.controller === controller {
            facts.isPaused = paused
            publishState()
        }
        switch (paused, changed) {
        case (true, true):
            await showSystemMessage("Voice: paused; not listening or reading answers aloud. /voice resumes it.\n")
        case (true, false):
            await showSystemMessage("Voice: already paused.\n")
        case (false, true):
            await showSystemMessage("Voice: resumed.\n")
        case (false, false):
            await showSystemMessage(state.isTextToSpeech ? "Voice: already on.\n" : "Voice: already listening.\n")
        }
    }

    /// Stops live voice, without a message: the controller is stopped and the
    /// host told ``VoiceModeSessionHost/voiceModeDidStop()``. `/voice on`
    /// starts it again.
    public func stop() async {
        guard let controller else {
            return
        }
        self.controller = nil
        facts = ControllerFacts()
        publishState()
        await controller.stop()
        await host?.voiceModeDidStop()
    }

    /// Forgets the controller without awaiting anything, and returns it for
    /// the caller to stop: the synchronous fallback of a channel's teardown.
    package func detachController() -> (any VoiceModeController)? {
        let controller = self.controller
        self.controller = nil
        facts = ControllerFacts()
        publishState()
        return controller
    }
}
