//
//  TerminalStatusBarVoiceTests.swift
//  ZenCODE
//
//  The voice-mode indicator of the terminal status bar: always the
//  microphone while voice mode is on, in its position.
//

import Foundation
import Testing
@testable import ZenCODECore
import ZenCODERuntime

@Suite("TerminalStatusBarVoice")
struct TerminalStatusBarVoiceTests {
    private static let listening = VoiceModeSessionState(
        isOn: true, isPaused: false, isSpeaking: false
    )

    /// The status text of `voice` (and `accessMode`) without its styles.
    private func statusText(
        voice: VoiceModeSessionState,
        accessMode: AgentLocalExecAccessMode = .standard
    ) -> String {
        let bar = TerminalStatusBar(isEnabled: false) { _ in }
        var state = TerminalStatusBar.State()
        state.isVoiceModeOn = voice.isOn
        state.localExecAccessMode = accessMode
        state.latestAgentName = "Developer"
        state.latestModelID = "deepseek/deepseek-flash"
        return TerminalANSIText.stripANSI(bar.statusTextLocked(state: &state))
    }

    @Test("voice mode off shows no indicator")
    func offShowsNoIndicator() {
        #expect(statusText(voice: .off) == "Developer · deepseek-flash")
    }

    @Test("the microphone leads while voice mode listens")
    func microphoneLeads() {
        #expect(statusText(voice: Self.listening) == "🎤 · Developer · deepseek-flash")
    }

    @Test("the indicator follows the full-access dot")
    func afterFullAccessDot() {
        #expect(
            statusText(voice: Self.listening, accessMode: .fullAccess)
                == "● · 🎤 · Developer · deepseek-flash"
        )
    }

    @Test("the microphone stays whatever voice mode does")
    func indicatorIgnoresVoiceState() {
        let starting = VoiceModeSessionState(
            isOn: true, isPaused: false, isSpeaking: false, isStarting: true
        )
        #expect(statusText(voice: starting).hasPrefix("🎤 · "))

        let paused = VoiceModeSessionState(isOn: true, isPaused: true, isSpeaking: false)
        #expect(statusText(voice: paused).hasPrefix("🎤 · "))

        let reading = VoiceModeSessionState(isOn: true, isPaused: true, isSpeaking: true)
        #expect(statusText(voice: reading).hasPrefix("🎤 · "))
    }

    @Test("an update reaches the bar and its end hides the indicator")
    func updatesReplaceTheState() async {
        let bar = TerminalStatusBar(isEnabled: false) { _ in }
        await bar.update(voiceModeOn: true)
        #expect(await bar.state.isVoiceModeOn)

        // The end of the panel loop clears the indicator.
        await bar.update(voiceModeOn: false)
        #expect(!(await bar.state.isVoiceModeOn))
    }
}
