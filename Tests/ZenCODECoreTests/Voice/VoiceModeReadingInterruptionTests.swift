//
//  VoiceModeReadingInterruptionTests.swift
//  ZenCODECoreTests
//
//  `VoiceModeSession.interruptReading()`: it stops the local reading of a
//  model that is not live and its queue, never live voice.
//

import Testing
@testable import ZenCODERuntime

@Suite
@ChatSessionActor
struct VoiceModeReadingInterruptionTests {
    private final class Host: VoiceModeSessionHost {
        var answers: [String] = []

        func voiceModeShowSystemMessage(_ text: String) async {}
        func voiceModeShowFailureMessage(_ text: String) async {}
        func voiceModeDidStart() async {}
        func voiceModeDidStop() async {}
        nonisolated func voiceModeDeliverSpeakingChanged(_ isSpeaking: Bool) async {}
    }

    /// A live voice controller that only counts the interruptions it gets.
    private actor LiveController: VoiceModeController {
        var isActive = true
        var isPaused = false
        var isSpeaking = true
        private(set) var interruptions = 0

        func start() async {}
        func stop() async { isActive = false }
        func interruptPlayback() async {
            interruptions += 1
            isSpeaking = false
        }
        func setPaused(_ paused: Bool) async -> Bool {
            defer { isPaused = paused }
            return isPaused != paused
        }
    }

    @Test("Interrupting the reading drops the block being read and the queued ones; voice stays on")
    func interruptsTextToSpeech() async throws {
        let host = Host()
        let session = VoiceModeSession()
        let (blocked, release) = AsyncStream.makeStream(of: Void.self)
        defer { release.finish() }
        session.makeTextToSpeechController = { callbacks in
            .ready(TextToSpeechController(callbacks: callbacks) { @ChatSessionActor text in
                if text == "Primo blocco" { for await _ in blocked {} }
                try Task.checkCancellation()
                host.answers.append(text)
                return true
            })
        }
        await session.setHost(host, followingSessionModel: false)
        await session.handleCommand("/voice on")
        let reader = try #require(session.controller as? TextToSpeechController)
        await session.readAnswerAloud("Primo blocco")
        await session.readAnswerAloud("In coda")
        #expect(await reader.isSpeaking)

        await session.interruptReading()
        #expect(await !reader.isSpeaking)
        #expect(session.state.isOn)

        await session.readAnswerAloud("Dopo")
        let deadline = ContinuousClock.now + .seconds(30)
        while await reader.isSpeaking, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(host.answers == ["Dopo"])
        await session.stop()
    }

    @Test("Interrupting the reading never interrupts live voice, which Esc still does")
    func leavesLiveVoiceAlone() async {
        let session = VoiceModeSession()
        let live = LiveController()
        session.controller = live

        await session.interruptReading()
        #expect(await live.interruptions == 0)
        #expect(await live.isSpeaking)

        await session.interruptPlayback()
        #expect(await live.interruptions == 1)
    }
}
