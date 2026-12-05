//
//  RealtimeVoiceModeControllerTests.swift
//  ZenCODECoreTests
//
//  Live voice mode on a live provider: the start that waits for the link, the
//  playback with and without echo cancellation, `Esc`, the pause, the
//  transcript and tool messages, the idle stop, and the ends of the link.
//  Audio is a fake and the link is the real one, fed by the test: no
//  microphone, speaker, network or settings file is involved.
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODERuntime

@Suite("RealtimeVoiceModeController")
struct RealtimeVoiceModeControllerTests {
    static let listeningMessage = "Voice: listening (Gemini live · gemini-live, test audio). Your voice and the tool results are sent to Gemini. Speak or type; /voice pauses or resumes, /voice off stops.\n"

    @Test("Start waits for the link, starts the audio, and announces listening")
    func startAnnouncesListening() async throws {
        try await Self.withHarness { harness in
            await harness.start()

            #expect(harness.recorder.events.listening == [false, true])
            #expect(harness.audio.starts == 1)
            #expect(harness.controller.isRealtime)
            #expect(harness.controller.languageCode == "it")
            #expect(await harness.controller.isActive)
            #expect(harness.recorder.events.messages == [Self.listeningMessage])
        }
    }

    @Test("A link that never becomes ready fails the start")
    func readyTimeoutFails() async throws {
        try await Self.withHarness(readyTimeout: .milliseconds(100)) { harness in
            await harness.controller.start()

            #expect(harness.recorder.events.failures == [
                "Voice: live voice could not start: the provider connection did not become ready. Run /voice on to retry.\n"
            ])
            #expect(harness.audio.starts == 0)
            #expect(!(await harness.controller.isActive))
            #expect(!harness.link.isOpen)
        }
    }

    @Test("Audio that cannot start fails the controller")
    func audioStartFailure() async throws {
        try await Self.withHarness { harness in
            harness.audio.failsToStart = true
            await harness.start()

            #expect(harness.recorder.events.failures == [
                "ZenCODE: live voice audio could not start: live voice audio is unavailable\n"
            ])
            #expect(!(await harness.controller.isActive))
            #expect(harness.recorder.events.listening == [false])
        }
    }

    @Test("The captured blocks reach the link")
    func capturedAudioReachesTheLink() async throws {
        try await Self.withHarness { harness in
            await harness.start()
            harness.audio.capture(Data([7, 8]))

            #expect(await Self.waitUntil { harness.linkLog.audioBlocks == [Data([7, 8])] })
        }
    }

    @Test("Without echo cancellation the microphone is suspended while the answer plays")
    func captureSuspendedWithoutEchoCancellation() async throws {
        try await Self.withHarness(echoCancellation: false) { harness in
            await harness.start()
            harness.link.yield(.audio(Data([1, 2])))
            #expect(await Self.waitUntil { harness.audio.playback.count == 1 })
            #expect(harness.audio.captureEnabled == [false])
            #expect(harness.linkLog.endStreams == 1)
            #expect(harness.recorder.events.speaking == [true])

            // A second block of the turn neither suspends again nor ends the
            // microphone stream a second time.
            harness.link.yield(.audio(Data([3, 4])))
            #expect(await Self.waitUntil { harness.audio.playback.count == 2 })
            #expect(harness.audio.captureEnabled == [false])
            #expect(harness.linkLog.endStreams == 1)

            harness.link.yield(.turnComplete)
            #expect(await Self.waitUntil { harness.audio.endedTurns == 1 })
            harness.audio.emit(.playbackDrained)
            #expect(await Self.waitUntil { harness.audio.captureEnabled == [false, true] })
            #expect(harness.recorder.events.speaking == [true, false])
            #expect(harness.audio.playback == [Data([1, 2]), Data([3, 4])])
        }
    }

    @Test("With echo cancellation the microphone keeps running while the answer plays")
    func captureStaysOnWithEchoCancellation() async throws {
        try await Self.withHarness { harness in
            await harness.start()
            harness.link.yield(.audio(Data([1, 2])))
            #expect(await Self.waitUntil { harness.audio.playback.count == 1 })

            #expect(harness.audio.captureEnabled.isEmpty)
            #expect(harness.linkLog.endStreams == 0)
            #expect(harness.recorder.events.speaking == [true])
            #expect(await harness.controller.isSpeaking)
        }
    }

    @Test("Esc drops the rest of the turn until it completes")
    func escDropsTheTurn() async throws {
        try await Self.withHarness { harness in
            await harness.start()
            harness.link.yield(.audio(Data([1])))
            #expect(await Self.waitUntil { harness.audio.playback.count == 1 })

            await harness.controller.interruptPlayback()
            #expect(harness.audio.interruptions == 1)
            #expect(await Self.waitUntil { harness.recorder.events.speaking == [true, false] })

            // Nothing of the discarded turn is played.
            harness.link.yield(.audio(Data([2])))
            #expect(!(await Self.waitUntil(timeout: .milliseconds(200)) {
                harness.audio.playback.count > 1
            }))

            // The turn completes and the next one is read aloud again.
            harness.link.yield(.turnComplete)
            harness.link.yield(.audio(Data([3])))
            #expect(await Self.waitUntil { harness.audio.playback == [Data([1]), Data([3])] })
            #expect(harness.audio.endedTurns == 0)
        }
    }

    @Test("The provider interrupting its answer ends the reading")
    func providerInterrupts() async throws {
        try await Self.withHarness { harness in
            await harness.start()
            harness.link.yield(.audio(Data([1])))
            #expect(await Self.waitUntil { harness.audio.playback.count == 1 })

            harness.link.yield(.interrupted)
            #expect(await Self.waitUntil { harness.audio.interruptions == 1 })
            #expect(await Self.waitUntil { harness.recorder.events.speaking == [true, false] })
            #expect(!(await harness.controller.isSpeaking))
        }
    }

    @Test("Pause stops the audio and the microphone stream; resume starts them again")
    func pauseStopsAndResumes() async throws {
        try await Self.withHarness { harness in
            await harness.start()
            #expect(harness.audio.starts == 1)

            #expect(await harness.controller.setPaused(true))
            #expect(harness.audio.stops == 1)
            #expect(harness.linkLog.endStreams == 1)
            #expect(await harness.controller.isPaused)
            #expect(!(await harness.controller.setPaused(true)))

            // Nothing arrives to the audio device while paused.
            harness.link.yield(.audio(Data([9])))
            #expect(!(await Self.waitUntil(timeout: .milliseconds(200)) {
                !harness.audio.playback.isEmpty
            }))

            #expect(await harness.controller.setPaused(false))
            #expect(harness.audio.starts == 2)
            #expect(!(await harness.controller.isPaused))

            harness.link.yield(.audio(Data([4])))
            #expect(await Self.waitUntil { harness.audio.playback == [Data([4])] })
        }
    }

    @Test("The transcripts and the tool calls are shown as they happen")
    func transcriptsAndTools() async throws {
        try await Self.withHarness { harness in
            await harness.start()
            harness.link.yield(.voiceTurn(input: "Ciao", output: "Ecco"))
            harness.link.yield(.voiceTurn(input: " \n", output: "Solo risposta"))
            harness.link.yield(.voiceTurn(input: "", output: ""))
            harness.link.yield(.tool(name: "read_file", outcome: nil))
            harness.link.yield(.tool(name: "read_file", outcome: .completed))
            harness.link.yield(.tool(name: "shell", outcome: .permissionDenied))
            harness.link.yield(.tool(name: "shell", outcome: .failed))

            #expect(await Self.waitUntil { harness.recorder.events.messages.count == 7 })
            #expect(harness.recorder.events.messages == [
                Self.listeningMessage,
                "Voice · you: Ciao\nVoice · Gemini: Ecco\n",
                "Voice · Gemini: Solo risposta\n",
                "Voice · read_file: started\n",
                "Voice · read_file: completed\n",
                "Voice · shell: denied\n",
                "Voice · shell: failed\n",
            ])
        }
    }

    @Test("A later ready of a reconnected link says nothing")
    func reconnectedReadyIsSilent() async throws {
        try await Self.withHarness { harness in
            await harness.start()
            harness.link.yield(.ready)

            #expect(!(await Self.waitUntil(timeout: .milliseconds(200)) {
                harness.recorder.events.messages.count > 1
            }))
        }
    }

    @Test("A quiet live voice stops after the idle timeout")
    func idleTimeoutStops() async throws {
        try await Self.withHarness(idleTimeout: .milliseconds(150)) { harness in
            await harness.start()

            #expect(await Self.waitUntil(timeout: .seconds(5)) {
                !harness.recorder.events.failures.isEmpty
            })
            #expect(harness.recorder.events.failures == [
                "Voice: live voice stopped after 5 minutes without speech. /voice on starts it again.\n"
            ])
            #expect(!(await harness.controller.isActive))
            #expect(harness.audio.stops == 1)
            #expect(!harness.link.isOpen)
        }
    }

    @Test("A paused live voice does not stop for inactivity")
    func pausedVoiceDoesNotStop() async throws {
        try await Self.withHarness(idleTimeout: .milliseconds(120)) { harness in
            await harness.start()
            #expect(await harness.controller.setPaused(true))

            try await Task.sleep(for: .milliseconds(400))
            #expect(harness.recorder.events.failures.isEmpty)
            #expect(await harness.controller.isActive)

            // Resuming starts the wait again.
            #expect(await harness.controller.setPaused(false))
            #expect(await Self.waitUntil(timeout: .seconds(5)) {
                !harness.recorder.events.failures.isEmpty
            })
        }
    }

    @Test("The end of the session stops live voice with a message")
    func sessionEndedStops() async throws {
        try await Self.withHarness { harness in
            await harness.start()
            harness.link.finish(.sessionEnded)

            #expect(await Self.waitUntil { !harness.recorder.events.failures.isEmpty })
            #expect(harness.recorder.events.failures == [
                "Voice: live voice stopped: the session ended.\n"
            ])
            #expect(!(await harness.controller.isActive))
            #expect(harness.audio.stops == 1)
        }
    }

    @Test("A failed link ends the controller with its message")
    func failedLinkStops() async throws {
        try await Self.withHarness { harness in
            await harness.start()
            harness.link.finish(.failed("ZenCODE: the provider hung up."))

            #expect(await Self.waitUntil { !harness.recorder.events.failures.isEmpty })
            #expect(harness.recorder.events.failures == ["ZenCODE: the provider hung up.\n"])
            #expect(!(await harness.controller.isActive))
        }
    }

    @Test("Audio that fails stops the controller with its message")
    func audioFailureStops() async throws {
        try await Self.withHarness { harness in
            await harness.start()
            harness.audio.emit(.failed("ZenCODE: microphone capture stopped. Run /voice on to retry.\n"))

            #expect(await Self.waitUntil { !harness.recorder.events.failures.isEmpty })
            #expect(harness.recorder.events.failures == [
                "ZenCODE: microphone capture stopped. Run /voice on to retry.\n"
            ])
            #expect(!(await harness.controller.isActive))
        }
    }

    @Test("A detached link stops the controller without a message")
    func detachedStopsQuietly() async throws {
        try await Self.withHarness { harness in
            await harness.start()
            harness.link.finish(.detached)

            #expect(await Self.waitUntil { !(await harness.controller.isActive) })
            #expect(harness.recorder.events.messages == [Self.listeningMessage])
            #expect(harness.recorder.events.failures.isEmpty)
        }
    }

    @Test("Stopping closes the link and the audio")
    func stopClosesTheLink() async throws {
        try await Self.withHarness { harness in
            await harness.start()
            await harness.controller.stop()

            #expect(!harness.link.isOpen)
            #expect(harness.audio.stops == 1)
            #expect(!(await harness.controller.isActive))
            #expect(harness.recorder.events.failures.isEmpty)
        }
    }

    @Test("Live voice neither reads text itself nor dictates")
    func commandsDoNothing() async throws {
        try await Self.withHarness { harness in
            await harness.start()

            #expect(!(await harness.controller.speak("ciao", rendering: .answer)))
            #expect(!(await harness.controller.speak("ciao", rendering: .plainText)))
            await harness.controller.setAwaitingShortAnswer(true)
            await harness.controller.discardDictation(through: 2)

            #expect(harness.recorder.events.utterances.isEmpty)
            #expect(harness.recorder.events.dictation.isEmpty)
        }
    }
}

// MARK: - Support

private extension RealtimeVoiceModeControllerTests {
    /// The controller with its fake audio, its link and the callbacks that
    /// record what happens.
    final class Harness: @unchecked Sendable {
        let audio: FakeAudio
        let link: RealtimeVoiceLink
        let linkLog: LinkLog
        let recorder: Recorder
        let controller: RealtimeVoiceModeController

        init(
            echoCancellation: Bool = true,
            idleTimeout: Duration = .seconds(300),
            readyTimeout: Duration = .seconds(30)
        ) {
            let audio = FakeAudio(echoCancellation: echoCancellation)
            let linkLog = LinkLog()
            let recorder = Recorder()
            self.audio = audio
            self.linkLog = linkLog
            self.recorder = recorder
            link = RealtimeVoiceLink(
                providerDisplayName: "Gemini",
                modelDisplayName: "gemini-live",
                sendAudio: { linkLog.appendAudio($0) },
                endAudioStream: { linkLog.endStream() }
            )
            controller = RealtimeVoiceModeController(
                link: link,
                audio: audio,
                languageCode: "it",
                callbacks: recorder.callbacks,
                idleTimeout: idleTimeout,
                readyTimeout: readyTimeout
            )
        }

        /// Starts the controller with the link ready.
        func start() async {
            link.yield(.ready)
            await controller.start()
        }
    }

    static func withHarness<Result>(
        echoCancellation: Bool = true,
        idleTimeout: Duration = .seconds(300),
        readyTimeout: Duration = .seconds(30),
        _ body: (Harness) async throws -> Result
    ) async throws -> Result {
        let harness = Harness(
            echoCancellation: echoCancellation,
            idleTimeout: idleTimeout,
            readyTimeout: readyTimeout
        )
        do {
            let result = try await body(harness)
            await harness.controller.stop()
            return result
        } catch {
            await harness.controller.stop()
            throw error
        }
    }

    /// Polls `condition` until it holds, up to `timeout`.
    static func waitUntil(
        timeout: Duration = .seconds(30),
        _ condition: () async -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while true {
            if await condition() {
                return true
            }
            guard ContinuousClock.now < deadline else {
                return false
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// The voice messages and the state changes reported to the session.
    final class Recorder: @unchecked Sendable {
        let callbacks: VoiceModeCallbacks
        private let log: EventLog

        init() {
            let log = EventLog()
            self.log = log
            callbacks = VoiceModeCallbacks(
                systemMessage: { message in log.appendMessage(message) },
                failureMessage: { message in log.appendFailure(message) },
                utteranceRecognized: { utterance in log.appendUtterance(utterance) },
                dictationChanged: { id, _ in log.appendDictation(id) },
                speakingChanged: { speaking in log.appendSpeaking(speaking) },
                listeningChanged: { listening in log.appendListening(listening) }
            )
        }

        var events: EventLog.Events {
            log.snapshot
        }
    }

    /// What the callbacks recorded, in order.
    final class EventLog: @unchecked Sendable {
        struct Events: Sendable {
            var messages: [String] = []
            var failures: [String] = []
            var listening: [Bool] = []
            var speaking: [Bool] = []
            var utterances: [VoiceModeUtterance] = []
            var dictation: [UInt64] = []
        }

        private let storage = Mutex(Events())

        var snapshot: Events {
            storage.withLock { $0 }
        }

        func appendMessage(_ message: String) {
            storage.withLock { $0.messages.append(message) }
        }

        func appendFailure(_ message: String) {
            storage.withLock { $0.failures.append(message) }
        }

        func appendUtterance(_ utterance: VoiceModeUtterance) {
            storage.withLock { $0.utterances.append(utterance) }
        }

        func appendDictation(_ id: UInt64) {
            storage.withLock { $0.dictation.append(id) }
        }

        func appendSpeaking(_ speaking: Bool) {
            storage.withLock { $0.speaking.append(speaking) }
        }

        func appendListening(_ listening: Bool) {
            storage.withLock { $0.listening.append(listening) }
        }
    }

    /// What the link received from the controller.
    final class LinkLog: @unchecked Sendable {
        struct State: Sendable {
            var audioBlocks: [Data] = []
            var endStreams = 0
        }

        private let storage = Mutex(State())

        var audioBlocks: [Data] {
            storage.withLock { $0.audioBlocks }
        }

        var endStreams: Int {
            storage.withLock { $0.endStreams }
        }

        func appendAudio(_ block: Data) {
            storage.withLock { $0.audioBlocks.append(block) }
        }

        func endStream() {
            storage.withLock { $0.endStreams += 1 }
        }
    }

    /// Why the fake audio refuses to start.
    enum FakeAudioError: LocalizedError, Sendable {
        case unavailable

        var errorDescription: String? {
            "live voice audio is unavailable"
        }
    }

    /// Audio that records what it is asked and plays whatever the test decides.
    final class FakeAudio: @unchecked Sendable, RealtimeVoiceAudio {
        struct State: Sendable {
            var starts = 0
            var stops = 0
            var captureEnabled: [Bool] = []
            var playback: [Data] = []
            var endedTurns = 0
            var interruptions = 0
            var failsToStart = false
            var onCapture: (@Sendable (Data) -> Void)?
            var onEvent: (@Sendable (RealtimeVoiceAudioEvent) -> Void)?
        }

        let description = "test audio"
        private let echoCancellation: Bool
        private let state = Mutex(State())

        init(echoCancellation: Bool) {
            self.echoCancellation = echoCancellation
        }

        var starts: Int { state.withLock { $0.starts } }
        var stops: Int { state.withLock { $0.stops } }
        var captureEnabled: [Bool] { state.withLock { $0.captureEnabled } }
        var playback: [Data] { state.withLock { $0.playback } }
        var endedTurns: Int { state.withLock { $0.endedTurns } }
        var interruptions: Int { state.withLock { $0.interruptions } }

        var failsToStart: Bool {
            get { state.withLock { $0.failsToStart } }
            set { state.withLock { $0.failsToStart = newValue } }
        }

        /// A microphone block, as the device delivers it.
        func capture(_ block: Data) {
            let handler = state.withLock { $0.onCapture }
            handler?(block)
        }

        /// An event of the device, as it reports it.
        func emit(_ event: RealtimeVoiceAudioEvent) {
            let handler = state.withLock { $0.onEvent }
            handler?(event)
        }

        func start(
            onCapture: @escaping @Sendable (Data) -> Void,
            onEvent: @escaping @Sendable (RealtimeVoiceAudioEvent) -> Void
        ) async throws -> Bool {
            let fails = state.withLock { state -> Bool in
                state.starts += 1
                guard !state.failsToStart else {
                    return true
                }
                state.onCapture = onCapture
                state.onEvent = onEvent
                return false
            }
            guard !fails else {
                throw FakeAudioError.unavailable
            }
            return echoCancellation
        }

        func setCaptureEnabled(_ enabled: Bool) {
            state.withLock { $0.captureEnabled.append(enabled) }
        }

        func enqueuePlayback(_ pcm16: Data) {
            state.withLock { $0.playback.append(pcm16) }
        }

        func endPlaybackTurn() {
            state.withLock { $0.endedTurns += 1 }
        }

        func interruptPlayback() {
            // As the device does: the queue is dropped and the reading is over.
            let handler = state.withLock { state -> (@Sendable (RealtimeVoiceAudioEvent) -> Void)? in
                state.interruptions += 1
                return state.onEvent
            }
            handler?(.playbackDrained)
        }

        func stop() async {
            state.withLock { state in
                state.stops += 1
                state.onCapture = nil
                state.onEvent = nil
            }
        }
    }
}
