//
//  TextToSpeechTests.swift
//  ZenCODECoreTests
//

import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
@ChatSessionActor
struct TextToSpeechTests {
    private final class Host: VoiceModeSessionHost {
        var live = false
        var attachments = 0
        var failures: [String] = []
        var answers: [String] = []

        func voiceModeUsesRealtimeModel() async -> Bool { live }
        func voiceModeModelIdentifier() async -> String? { live ? "live" : "text" }
        func voiceModeAttachRealtimeVoice() async throws -> RealtimeVoiceLink? {
            attachments += 1
            return nil
        }
        func voiceModeShowSystemMessage(_ text: String) async {}
        func voiceModeShowFailureMessage(_ text: String) async { failures.append(text) }
        func voiceModeDidStart() async {}
        func voiceModeDidStop() async {}
        nonisolated func voiceModeDeliverSpeakingChanged(_ isSpeaking: Bool) async {}
    }

    @Test("Voice is offered on text models and reads only nonblank answers while enabled")
    func readAnswers() async throws {
        #expect(TerminalChat.commandRegistry.visibleDescriptors(in: []).contains { $0.command == "/voice" })
        let host = Host()
        let session = VoiceModeSession()
        session.makeTextToSpeechController = { callbacks in
            .ready(TextToSpeechController(callbacks: callbacks) { @ChatSessionActor text in
                host.answers.append(text)
                return true
            })
        }
        await session.setHost(host)
        #expect(session.state == .off)
        await session.handleCommand("/voice on")
        await session.controllerStart?.value
        let reader = try #require(session.controller as? TextToSpeechController)
        #expect(StatusLineVoiceIndicator(session.state) == .textToSpeech(paused: false))
        await session.followSessionModel(sessionChanged: true)
        await session.handleCommand("/voice pause")
        #expect(session.state.isPaused)
        await session.readAnswerAloud("paused")
        await session.handleCommand("/voice resume")
        await session.readAnswerAloud(" \n")
        await session.readAnswerAloud("Risposta finale")
        let deadline = ContinuousClock.now + .seconds(30)
        while await reader.isSpeaking, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        await session.handleCommand("/voice off")
        await session.readAnswerAloud("off")
        #expect(session.state == .off)
        #expect(host.answers == ["Risposta finale"])
        #expect(host.failures.isEmpty)
        #expect(host.attachments == 0)
    }

    @Test("Intermediate messages and the final answer play in order, even while the first is still speaking")
    func queuedBlocks() async throws {
        let host = Host()
        let session = VoiceModeSession()
        let (blocked, release) = AsyncStream.makeStream(of: Void.self)
        session.makeTextToSpeechController = { callbacks in
            .ready(TextToSpeechController(callbacks: callbacks) { @ChatSessionActor text in
                if text == "Controllo i file." { for await _ in blocked {} }
                try Task.checkCancellation()
                host.answers.append(text)
                return true
            })
        }
        await session.setHost(host)
        await session.handleCommand("/voice on")
        let reader = try #require(session.controller as? TextToSpeechController)
        let output = TerminalAssistantResponseBuffer(presentation: .streamed)
        _ = await output.append("Controllo ")
        _ = await output.append("i file.")
        await session.readAnswerAloud(output.closeBlock().text)
        // A preview followed by the tool start closes the same block twice.
        await session.readAnswerAloud(output.closeBlock().text)
        _ = await output.append("Eseguo i test.")
        await session.readAnswerAloud(output.closeBlock().text)
        _ = await output.append("Fatto.")
        await session.readAnswerAloud(output.finalAnswer(fallback: "Controllo i file. Eseguo i test. Fatto.").text)
        release.finish()
        let deadline = ContinuousClock.now + .seconds(30)
        while await reader.isSpeaking, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(host.answers == ["Controllo i file.", "Eseguo i test.", "Fatto."])
        #expect(host.failures.isEmpty)
        await session.stop()
    }

    @Test("Esc interrupts playback; switching back to a live model respects its opt-out")
    func switchModels() async throws {
        let host = Host()
        let session = VoiceModeSession()
        let (blocked, finish) = AsyncStream.makeStream(of: Void.self)
        defer { finish.finish() }
        session.makeTextToSpeechController = { callbacks in
            .ready(TextToSpeechController(callbacks: callbacks) { @ChatSessionActor text in
                if text == "Answer" { for await _ in blocked {} }
                try Task.checkCancellation()
                host.answers.append(text)
                return true
            })
        }
        host.live = true
        await session.setHost(host, followingSessionModel: false)
        await session.handleCommand("/voice off")
        host.live = false
        await session.followSessionModel()
        await session.handleCommand("/voice on")
        let reader = try #require(session.controller as? TextToSpeechController)
        await session.readAnswerAloud("Answer")
        await session.readAnswerAloud("Queued before Esc")
        #expect(await reader.isSpeaking)
        await session.interruptPlayback()
        #expect(await !reader.isSpeaking)
        #expect(session.state.isOn)
        await session.readAnswerAloud("After Esc")
        let deadline = ContinuousClock.now + .seconds(30)
        while await reader.isSpeaking, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(host.answers == ["After Esc"])
        host.live = true
        await session.followSessionModel()
        #expect(session.state == .off)
        #expect(host.attachments == 0)
        await session.handleCommand("/voice on")
        #expect(host.attachments == 1)
        #expect(session.state == .off)
    }
}
