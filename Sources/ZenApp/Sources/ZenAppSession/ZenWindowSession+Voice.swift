//
//  ZenWindowSession+Voice.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  A window as the host of the app's voice: its chat session, Esc, and the
//  texts of voice.
//

import Foundation
import ZenCODECore

extension ZenWindowSession {
    // MARK: - Live voice

    /// Live voice or a `/live` call is on, paused or not, and follows this
    /// session: the provider hears the microphone here. `false` for local
    /// text-to-speech.
    public var hasLiveVoice: Bool {
        isVoiceWindow && voiceState.isOn && !voiceState.isTextToSpeech
    }

    /// Voice, live or text-to-speech, is on, not paused, and follows this
    /// session: its user hears it, and may not be at the screen.
    var isVoiceActive: Bool {
        isVoiceWindow && voiceState.isOn && !voiceState.isPaused
    }

    /// Voice stays on this session while the window shows another one: a
    /// `/live` call (`isLiveCall`) does, and live voice when the session can
    /// guide the others.
    func keepsVoice(isLiveCall: Bool) -> Bool {
        !isClosed && (isLiveCall || hasSessionTools)
    }

    /// The chat session the window runs now, which live voice and `/live` use.
    func voiceChatSession() async -> ChatSessionController? {
        await sessionHost.incarnation(in: slotID)?.controller
    }

    /// Esc of the window in the conversation, as the terminal's: it stops
    /// the line that runs, as ``stop()`` does, and, while voice follows this
    /// window, the spoken answer when one is spoken or a line runs. It never
    /// touches ``draft``. A consent sheet keeps its own Esc, which denies.
    public func handleEscape() {
        guard !isClosed else { return }
        let lineRuns = isLineRunning
        stop()
        if lineRuns || voiceState.isSpeaking {
            voiceHost.post(.interruptPlayback(host: voiceHost))
        }
    }

    /// A text of voice or `/live`, as a message row: a failure row for their
    /// failures.
    func showVoiceMessage(_ text: String, isFailure: Bool) async {
        await appendLocal(.local(text: Self.withoutTrailingNewlines(text), isFailure: isFailure))
    }
}
