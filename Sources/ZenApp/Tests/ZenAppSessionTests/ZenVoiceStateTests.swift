//
//  ZenVoiceStateTests.swift
//  ZenAppSessionTests
//
//  What the app publishes about voice mode: the session's own state with the
//  controller's reading report applied, never rebuilt field by field, so the
//  walkie-talkie mode reaches the windows.
//

import Testing
import ZenCODECore
@testable import ZenAppSession

@Suite("Voice state presentation")
struct ZenVoiceStateTests {
    private func walkieTalkieState(isStarting: Bool) -> VoiceModeSessionState {
        var state = VoiceModeSessionState(
            isOn: true,
            isPaused: false,
            isSpeaking: false,
            isStarting: isStarting
        )
        state.usesWalkieTalkie = true
        return state
    }

    @Test("the walkie-talkie mode survives the state the app publishes")
    func walkieTalkieIsKept() {
        let state = walkieTalkieState(isStarting: true)
        #expect(state.presented(isSpeaking: false) == state)
        #expect(state.presented(isSpeaking: false).usesWalkieTalkie)
    }

    @Test("a reading is shown at once and hides the start")
    func readingHidesStart() {
        let state = walkieTalkieState(isStarting: true)
        let presented = state.presented(isSpeaking: true)
        #expect(presented.isSpeaking)
        #expect(!presented.isStarting)
        #expect(presented.usesWalkieTalkie)
        #expect(presented.isOn)
        #expect(!presented.isPaused)
    }

    @Test("a voice mode that is off never shows a reading")
    func offDoesNotSpeak() {
        var state = VoiceModeSessionState.off
        state.usesWalkieTalkie = true
        let presented = state.presented(isSpeaking: true)
        #expect(!presented.isSpeaking)
        #expect(!presented.isStarting)
        #expect(presented.usesWalkieTalkie)
    }
}
