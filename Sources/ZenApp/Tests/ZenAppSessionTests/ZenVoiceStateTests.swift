//
//  ZenVoiceStateTests.swift
//  ZenAppSessionTests
//
//  What the app publishes about voice mode: the session's own state with the
//  controller's reading report applied, never rebuilt field by field.
//

import Testing
import ZenCODECore
@testable import ZenAppSession

@Suite("Voice state presentation")
struct ZenVoiceStateTests {
    private func startingState() -> VoiceModeSessionState {
        VoiceModeSessionState(
            isOn: true,
            isPaused: false,
            isSpeaking: false,
            isStarting: true
        )
    }

    @Test("the state the app publishes is the session's when nothing is read")
    func stateIsKept() {
        let state = startingState()
        #expect(state.presented(isSpeaking: false) == state)
    }

    @Test("a reading is shown at once and hides the start")
    func readingHidesStart() {
        let presented = startingState().presented(isSpeaking: true)
        #expect(presented.isSpeaking)
        #expect(!presented.isStarting)
        #expect(presented.isOn)
        #expect(!presented.isPaused)
    }

    @Test("a paused voice mode keeps its pause while it reads")
    func pauseIsKept() {
        var state = startingState()
        state.isPaused = true
        state.isStarting = false
        let presented = state.presented(isSpeaking: true)
        #expect(presented.isPaused)
        #expect(presented.isSpeaking)
    }

    @Test("a voice mode that is off never shows a reading")
    func offDoesNotSpeak() {
        let presented = VoiceModeSessionState.off.presented(isSpeaking: true)
        #expect(!presented.isSpeaking)
        #expect(!presented.isStarting)
    }
}
