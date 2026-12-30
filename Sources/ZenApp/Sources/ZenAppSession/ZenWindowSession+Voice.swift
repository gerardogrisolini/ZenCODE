//
//  ZenWindowSession+Voice.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  A window as the host of the app's live voice: its model, Esc, and the
//  texts of live voice.
//

import Foundation
import ZenCODECore

extension ZenWindowSession {
    // MARK: - Live voice

    /// Live voice is on, paused or not, and follows this session: the provider
    /// hears the microphone here. `false` for local text-to-speech.
    public var hasLiveVoice: Bool {
        isVoiceWindow && voiceState.isOn && !voiceState.isTextToSpeech
    }

    /// Voice, live or text-to-speech, is on, not paused, and follows this
    /// session: its user hears it, and may not be at the screen.
    var isVoiceActive: Bool {
        isVoiceWindow && voiceState.isOn && !voiceState.isPaused
    }

    /// Live voice stays on this session while the window shows another one: it
    /// can guide the others.
    var keepsLiveVoice: Bool {
        !isClosed && hasSessionTools
    }

    /// Whether the current session's model uses live voice.
    func usesRealtimeVoiceModel() async -> Bool {
        guard let controller = await sessionHost.incarnation(in: slotID)?.controller else { return false }
        return await controller.usesRealtimeVoiceModel()
    }

    /// The model of the current session as the status bar names it, which
    /// live voice uses to tell that the model changed.
    func voiceModelIdentifier() async -> String? {
        await sessionHost.incarnation(in: slotID)?.controller.statusModel().modelID
    }

    /// Attaches live voice to the current session, if available.
    func attachRealtimeVoice() async throws -> RealtimeVoiceLink? {
        guard let controller = await sessionHost.incarnation(in: slotID)?.controller else { return nil }
        return try await controller.attachRealtimeVoice()
    }

    /// Esc of the window in the conversation, as the terminal's: it stops
    /// the line that runs, as ``stop()`` does, and, while live voice follows
    /// this window, the spoken answer when one is spoken or a line runs. It
    /// never touches ``draft``. A consent sheet keeps its own Esc, which
    /// denies.
    public func handleEscape() {
        guard !isClosed else { return }
        let lineRuns = isLineRunning
        stop()
        if lineRuns || voiceState.isSpeaking {
            voiceHost.post(.interruptPlayback(host: voiceHost))
        }
    }

    /// A text of live voice, as a message row: a failure row for its
    /// failures.
    func showVoiceMessage(_ text: String, isFailure: Bool) async {
        await appendLocal(.local(text: Self.withoutTrailingNewlines(text), isFailure: isFailure))
    }
}
