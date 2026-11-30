//
//  TerminalStatusBarVoiceTests.swift
//  ZenCODE
//
//  The voice-mode indicator of the terminal status bar: the state of voice
//  mode, in its position.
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

    private static let starting = VoiceModeSessionState(
        isOn: true, isPaused: false, isSpeaking: false, isStarting: true
    )

    private static let paused = VoiceModeSessionState(
        isOn: true, isPaused: true, isSpeaking: false
    )

    private static let reading = VoiceModeSessionState(
        isOn: true, isPaused: true, isSpeaking: true
    )

    /// The status text of `voice` (and `accessMode`) without its styles.
    private func statusText(
        voice: VoiceModeSessionState,
        accessMode: AgentLocalExecAccessMode = .standard
    ) -> String {
        let bar = TerminalStatusBar(isEnabled: false) { _ in }
        var state = TerminalStatusBar.State()
        state.voiceModeState = voice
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

    @Test("a starting voice mode shows the outline microphone")
    func startingShowsOutlineMicrophone() {
        #expect(statusText(voice: Self.starting).hasPrefix("🎙️ · "))
    }

    @Test("a paused voice mode shows the barred microphone")
    func pausedShowsBarredMicrophone() {
        #expect(statusText(voice: Self.paused).hasPrefix("\(TerminalStatusBar.pausedVoiceGlyph) · "))
    }

    @Test("the barred microphone is one wide cluster")
    func barredMicrophoneIsOneWideCluster() {
        #expect(TerminalStatusBar.pausedVoiceGlyph.count == 1)
        #expect(TerminalTextMetrics.displayWidth(TerminalStatusBar.pausedVoiceGlyph) == 2)
    }

    @Test("reading aloud shows the speaker and wins over the pause")
    func readingAloudShowsSpeaker() {
        #expect(statusText(voice: Self.reading).hasPrefix("🔊 · "))

        let readingWhileListening = VoiceModeSessionState(
            isOn: true, isPaused: false, isSpeaking: true
        )
        #expect(statusText(voice: readingWhileListening).hasPrefix("🔊 · "))
    }

    @Test("an update reaches the bar and its off hides the indicator")
    func updatesReplaceTheState() async {
        let bar = TerminalStatusBar(isEnabled: false) { _ in }
        await bar.update(voiceMode: Self.paused)
        #expect(await bar.state.voiceModeState == Self.paused)

        await bar.update(voiceMode: Self.reading)
        #expect(await bar.state.voiceModeState == Self.reading)

        // The end of the panel loop clears the indicator.
        await bar.update(voiceMode: .off)
        #expect(await bar.state.voiceModeState == .off)
    }

    @Test("the on/off update shows the listening microphone")
    func onOffUpdateShowsListening() async {
        let bar = TerminalStatusBar(isEnabled: false) { _ in }
        await bar.update(voiceModeOn: true)
        #expect(await bar.state.voiceModeState == Self.listening)

        await bar.update(voiceModeOn: false)
        #expect(await bar.state.voiceModeState == .off)
    }
}
