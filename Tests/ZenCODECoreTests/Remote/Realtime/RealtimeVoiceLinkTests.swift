//
//  RealtimeVoiceLinkTests.swift
//  ZenCODECoreTests
//

import Foundation
import Synchronization
import Testing
import ToolCore
import ZenCODERuntime

@Suite
struct RealtimeVoiceLinkTests {
    @Test
    func linkFinishesSynchronouslyAndClosesOnce() async {
        let closed = Mutex<[RealtimeVoiceCloseReason]>([])
        let sent = Mutex<[Data]>([])
        let ends = Mutex(0)
        let pcm = Data([1, 0])
        let link = RealtimeVoiceLink(
            providerDisplayName: "Fixture", modelDisplayName: "fixture-live",
            sendAudio: { data in sent.withLock { $0.append(data) } },
            endAudioStream: { ends.withLock { $0 += 1 } }
        )
        link.onClose { reason in closed.withLock { $0.append(reason) } }
        #expect(link.isOpen)
        link.yield(.ready)
        link.yieldConversation(.userTranscript("Hello"))
        link.sendAudio(pcm)
        link.endAudioStream()
        link.finish(.sessionEnded)
        #expect(!link.isOpen)
        #expect(closed.withLock { $0 } == [.sessionEnded])
        link.onClose { reason in closed.withLock { $0.append(reason) } }
        #expect(closed.withLock { $0 } == [.sessionEnded, .sessionEnded])
        await link.close()
        link.yield(.audio(pcm))
        link.yieldConversation(.assistantTranscript("Too late"))
        link.sendAudio(pcm)
        link.endAudioStream()
        #expect(closed.withLock { $0 } == [.sessionEnded, .sessionEnded])
        #expect(sent.withLock { $0 } == [pcm])
        #expect(ends.withLock { $0 } == 1)
        var events = link.events.makeAsyncIterator()
        #expect(await events.next() == .ready)
        #expect(await events.next() == .closed(.sessionEnded))
        #expect(await events.next() == nil)
        var conversation = link.conversation.makeAsyncIterator()
        #expect(await conversation.next() == .userTranscript("Hello"))
        #expect(await conversation.next() == nil)
    }

    @Test(arguments: VoiceFixtureDialect.allCases)
    fileprivate func audioFlushesUserTranscriptAndLateInputWaitsForNextResponse(dialect: VoiceFixtureDialect) async throws {
        try await withVoiceFixture(dialect) { fixture in
            let link = try await fixture.attach()
            let control = VoiceEventLog()
            let reader = control.observe(link)
            defer { reader.cancel() }
            let conversation = VoiceConversationLog()
            let conversationReader = conversation.observe(link)
            defer { conversationReader.cancel() }
            try await control.waitFor(.ready)
            let socket = try await fixture.socket()
            await socket.emit(dialect.responseStarted)
            await socket.emit(try dialect.inputTranscript("  First "))
            await socket.emit(try dialect.inputTranscript("question.  "))
            let playback = Data([4, 0])
            await socket.emit(try dialect.audio(playback))
            try await control.waitFor(.audio(playback))
            try await conversation.waitFor(.userTranscript("First question."))

            await socket.emit(try dialect.outputTranscript("First answer."))
            await socket.emit(try dialect.inputTranscript("  Second "))
            await socket.emit(try dialect.outputTranscript(" Still the first answer."))
            await socket.emit(dialect.turnComplete)
            await socket.emit(dialect.responseStarted)
            await socket.emit(try dialect.inputTranscript("question.  "))
            await socket.emit(try dialect.outputTranscript("Second answer."))
            await socket.emit(dialect.turnComplete)
            await socket.emit(try dialect.inputTranscript(" \n "))
            await socket.emit(dialect.interrupted)
            try await control.waitFor(.interrupted)
            try await waitForVoiceFixture { conversation.events.count >= 8 }
            #expect(conversation.events == [
                .userTranscript("First question."), .assistantTranscript("First answer."),
                .assistantTranscript(" Still the first answer."), .responseEnded(toolsPending: false),
                .userTranscript("Second question."), .assistantTranscript("Second answer."),
                .responseEnded(toolsPending: false), .responseEnded(toolsPending: false)
            ])
        }
    }

    @Test(arguments: VoiceFixtureDialect.allCases)
    fileprivate func audioFlowsInOrderOnlyAfterReady(dialect: VoiceFixtureDialect) async throws {
        try await withVoiceFixture(dialect, automaticReady: false) { fixture in
            let authorizationID = UUID()
            let link = try await fixture.attach(authorizationID)
            let log = VoiceEventLog()
            let reader = log.observe(link)
            defer { reader.cancel() }
            let socket = try await fixture.socket()
            try await socket.waitForConfiguration()
            link.sendAudio(Data([99, 0]))
            link.endAudioStream()
            await socket.emit(dialect.ready)
            try await log.waitFor(.ready)
            #expect(link.id == authorizationID)
            #expect(link.providerDisplayName == dialect.entry.displayName)
            #expect(link.modelDisplayName == "fixture-voice-live")

            let first = Data([1, 0])
            let second = Data([2, 0])
            link.sendAudio(first)
            link.endAudioStream()
            link.sendAudio(second)
            try await waitForVoiceFixture { await socket.audioInput.contains(.audio(second)) }
            let input: [VoiceInputRecord] = dialect == .gemini ? [.audio(first), .end, .audio(second)] : [.audio(first), .audio(second)]
            #expect(await socket.audioInput == input)

            let playback = Data([3, 0])
            await socket.emit(dialect.responseStarted)
            await socket.emit(try dialect.audio(playback))
            await socket.emit(dialect.turnComplete)
            try await log.waitFor(.turnComplete)
            #expect(log.events.contains(.audio(playback)))
        }
    }

    @Test(arguments: VoiceFixtureDialect.allCases)
    fileprivate func voiceTranscriptAndSerialToolRound(dialect: VoiceFixtureDialect) async throws {
        try await withVoiceFixture(dialect) { fixture in
            let authorizationID = UUID()
            let link = try await fixture.attach(authorizationID)
            let log = VoiceEventLog()
            let reader = log.observe(link)
            defer { reader.cancel() }
            let conversation = VoiceConversationLog()
            let conversationReader = conversation.observe(link)
            defer { conversationReader.cancel() }
            try await log.waitFor(.ready)
            let socket = try await fixture.socket()
            await socket.emit(dialect.userSpoke)
            await socket.emit(try dialect.inputTranscript("  Ask a tool. "))
            await socket.emit(dialect.responseStarted)
            fixture.probe.hold(true)
            defer { fixture.probe.hold(false) }
            await socket.emit(try dialect.tool("first"))
            try await waitForVoiceFixture { fixture.probe.callIDs == ["first"] }
            await socket.emit(try dialect.tool("second"))
            if dialect == .openAI { await socket.emit(dialect.turnComplete) }
            let barrier = Data([3, 0])
            await socket.emit(try dialect.audio(barrier))
            try await log.waitFor(.audio(barrier))
            #expect(fixture.probe.callIDs == ["first"])
            #expect(await socket.toolAndContinuationOrder.isEmpty)

            fixture.probe.hold(false)
            let expected = dialect == .openAI ? ["first", "second", "response.create"] : ["first", "second"]
            try await waitForVoiceFixture { await socket.toolAndContinuationOrder.count >= expected.count }
            #expect(await socket.toolAndContinuationOrder == expected)
            #expect(fixture.probe.turnIDs == [authorizationID, authorizationID])
            await socket.emit(dialect.responseStarted)
            await socket.emit(try dialect.outputTranscript("  Here is"))
            await socket.emit(try dialect.outputTranscript(" the result.  "))
            await socket.emit(dialect.turnComplete)
            try await conversation.waitFor(.responseEnded(toolsPending: false))
            try await log.waitFor(.turnComplete)
            let events = conversation.events
            try #require(events.count == 8)
            #expect(events.first == .userTranscript("Ask a tool."))
            try expectVoiceTool(start: events[1], completion: events[2], id: "first")
            try expectVoiceTool(start: events[3], completion: events[4], id: "second")
            #expect(Array(events.dropFirst(5)) == [
                .assistantTranscript("  Here is"), .assistantTranscript(" the result.  "),
                .responseEnded(toolsPending: false)
            ])
            #expect(log.events.contains(.userSpoke))
            let snapshot = try #require(await fixture.client.snapshotSession(id: voiceFixtureSession))
            #expect(snapshot.history == [
                AgentRuntimeMessage(role: .user, content: "Ask a tool."),
                AgentRuntimeMessage(role: .assistant, content: "Here is the result.")
            ])

            await socket.emit(try dialect.inputTranscript("  Changed my mind.  "))
            await socket.emit(dialect.interrupted)
            try await log.waitFor(.interrupted)
            try await waitForVoiceFixture { conversation.events.count >= 10 }
            #expect(Array(conversation.events.suffix(2)) == [
                .userTranscript("Changed my mind."), .responseEnded(toolsPending: false)
            ])
            #expect(await fixture.client.snapshotSession(id: voiceFixtureSession)?.history.map(\.content) == [
                "Ask a tool.", "Here is the result.", "Changed my mind."
            ])
        }
    }

    @Test(arguments: VoiceFixtureDialect.allCases)
    fileprivate func textTurnPlaysAudioWithoutRecordingVoiceTurn(dialect: VoiceFixtureDialect) async throws {
        try await withVoiceFixture(dialect) { fixture in
            let link = try await fixture.attach()
            let log = VoiceEventLog()
            let reader = log.observe(link)
            defer { reader.cancel() }
            try await log.waitFor(.ready)
            let socket = try await fixture.socket()
            let text = Task {
                try await fixture.client.sendPrompt(sessionID: voiceFixtureSession, prompt: "Text question", attachments: []) { _ in }
            }
            defer { text.cancel() }
            try await waitForVoiceFixture { await socket.sawPrompt }
            let playback = Data([8, 0])
            await socket.emit(dialect.responseStarted)
            await socket.emit(try dialect.audio(playback))
            await socket.emit(try dialect.outputTranscript("Text answer"))
            await socket.emit(dialect.turnComplete)
            #expect(try await text.value.text == "Text answer")
            await link.close()
            try await log.waitFor(.closed(.detached))
            #expect(log.events.contains(.audio(playback)))
            #expect(log.events.contains(.turnComplete))
            var conversation = link.conversation.makeAsyncIterator()
            #expect(await conversation.next() == nil)
            #expect(await fixture.client.snapshotSession(id: voiceFixtureSession)?.history.map(\.content) == [
                "Text question", "Text answer"
            ])
        }
    }

    @Test(arguments: VoiceFixtureDialect.allCases)
    fileprivate func replacingAttachmentKeepsReadySocketAndShutdownEndsLink(dialect: VoiceFixtureDialect) async throws {
        try await withVoiceFixture(dialect) { fixture in
            let authorizationID = UUID()
            let original = try await fixture.attach(authorizationID)
            let oldLog = VoiceEventLog()
            let oldReader = oldLog.observe(original)
            defer { oldReader.cancel() }
            try await oldLog.waitFor(.ready)
            let replacement = try await fixture.attach(authorizationID)
            let newLog = VoiceEventLog()
            let newReader = newLog.observe(replacement)
            defer { newReader.cancel() }
            #expect(!original.isOpen)
            try await oldLog.waitFor(.closed(.detached))
            try await newLog.waitFor(.ready)
            #expect(await fixture.server.socketCount == 1)
            await fixture.client.shutdown()
            #expect(!replacement.isOpen)
            try await newLog.waitFor(.closed(.sessionEnded))
        }
    }

    @Test(arguments: VoiceFixtureDialect.allCases)
    fileprivate func recoverableDropAnnouncesReadyAgain(dialect: VoiceFixtureDialect) async throws {
        try await withVoiceFixture(dialect) { fixture in
            let link = try await fixture.attach()
            let log = VoiceEventLog()
            let reader = log.observe(link)
            defer { reader.cancel() }
            try await log.waitFor(.ready)
            let old = try await fixture.socket()
            await old.emit(try dialect.inputTranscript("Voice question"))
            await old.emit(try dialect.outputTranscript("Voice answer"))
            if dialect == .gemini { await old.emit(voiceResumptionHandle) }
            await old.emit(dialect.turnComplete)
            try await log.waitFor(.turnComplete)
            await old.drop(.network)
            try await waitForVoiceFixture { log.events.filter { $0 == .ready }.count == 2 }
            let fresh = try await fixture.socket(index: 1)
            let setup = try await fresh.configuration()
            #expect(link.isOpen)
            if dialect == .gemini {
                #expect(setup.handle == "voice-resume-token")
                #expect(setup.instructions?.contains("Conversation so far") == false)
            } else {
                #expect(setup.instructions?.hasSuffix("User: Voice question\nAssistant: Voice answer") == true)
            }
            await fixture.client.closeSession(id: voiceFixtureSession)
            #expect(!link.isOpen)
            try await log.waitFor(.closed(.sessionEnded))
        }
    }

    @Test(arguments: VoiceFixtureDialect.allCases)
    fileprivate func optionChangeReopensWithoutWaitingForResponse(dialect: VoiceFixtureDialect) async throws {
        try await withVoiceFixture(dialect) { fixture in
            let link = try await fixture.attach()
            let log = VoiceEventLog()
            let reader = log.observe(link)
            defer { reader.cancel() }
            try await log.waitFor(.ready)
            let old = try await fixture.socket()
            let pcm = Data([1, 0])
            await old.emit(dialect.responseStarted)
            await old.emit(try dialect.audio(pcm))
            try await log.waitFor(.audio(pcm))
            await fixture.client.updateSessionOptions(
                id: voiceFixtureSession, systemPrompt: "New instructions.", allowedToolNames: [voiceFixtureTool],
                thinkingSelection: nil, preserveThinking: false
            )
            try await waitForVoiceFixture { log.events.filter { $0 == .ready }.count == 2 }
            #expect(link.isOpen)
            #expect(await old.isClosed)
            // The answer of the replaced socket ends before the new one is
            // ready, so the audio already queued plays and the microphone
            // comes back.
            #expect(log.events == [.ready, .audio(pcm), .turnComplete, .ready])
            let fresh = try await fixture.socket(index: 1)
            let setup = try await fresh.configuration()
            #expect(setup.instructions?.hasPrefix("New instructions.\n\n") == true)
            #expect(setup.handle == nil)
        }
    }

    @Test(arguments: VoiceFixtureDialect.allCases)
    fileprivate func dropDuringAnswerEndsTheVoiceTurn(dialect: VoiceFixtureDialect) async throws {
        try await withVoiceFixture(dialect) { fixture in
            let link = try await fixture.attach()
            let log = VoiceEventLog()
            let reader = log.observe(link)
            defer { reader.cancel() }
            let conversation = VoiceConversationLog()
            let conversationReader = conversation.observe(link)
            defer { conversationReader.cancel() }
            try await log.waitFor(.ready)
            let old = try await fixture.socket()
            await old.emit(try dialect.inputTranscript("Partial question"))
            await old.emit(dialect.responseStarted)
            await old.emit(try dialect.outputTranscript("Partial"))
            let pcm = Data([2, 0])
            await old.emit(try dialect.audio(pcm))
            try await log.waitFor(.audio(pcm))

            await old.drop(.network)
            try await waitForVoiceFixture { log.events.filter { $0 == .ready }.count == 2 }
            #expect(link.isOpen)
            #expect(log.events == [.ready, .audio(pcm), .turnComplete, .ready])
            try await conversation.waitFor(.responseEnded(toolsPending: false))
            #expect(conversation.events == [
                .userTranscript("Partial question"), .assistantTranscript("Partial"), .responseEnded(toolsPending: false)
            ])
            // What was said joins the history the new socket starts from.
            #expect(await fixture.client.snapshotSession(id: voiceFixtureSession)?.history.map(\.content) == [
                "Partial question", "Partial"
            ])
            let setup = try await fixture.socket(index: 1).configuration()
            #expect(setup.instructions?.hasSuffix("User: Partial question\nAssistant: Partial") == true)
        }
    }

    @Test
    func escCancelsTheVoiceAnswerAndTruncatesWhatWasNotHeard() async throws {
        try await withVoiceFixture(.openAI) { fixture in
            let dialect = fixture.dialect
            let link = try await fixture.attach()
            let log = VoiceEventLog()
            let reader = log.observe(link)
            defer { reader.cancel() }
            try await log.waitFor(.ready)
            let socket = try await fixture.socket()
            await socket.emit(dialect.responseStarted)
            // 100 ms of 24 kHz PCM16 in two chunks of the same item.
            let first = Data(repeating: 1, count: 2_400)
            let second = Data(repeating: 2, count: 2_400)
            await socket.emit(try dialect.audio(first, item: "item_1"))
            await socket.emit(try dialect.audio(second, item: "item_1"))
            try await log.waitFor(.audio(second))

            // Half of it was heard when Esc stopped the playback.
            link.playbackWasCut(RealtimeVoicePlaybackCut(heardAudioBytes: 2_400, cancelsResponse: true))
            try await waitForVoiceFixture { await socket.controlMessages.count == 2 }
            #expect(await socket.controlMessages == [
                "response.cancel",
                "conversation.item.truncate item_1 0 50"
            ])

            // The item is cut once; the cancelled response ends as interrupted.
            link.playbackWasCut(RealtimeVoicePlaybackCut(heardAudioBytes: 4_800, cancelsResponse: false))
            await socket.emit(#"{"type":"response.done","response":{"status":"cancelled"}}"#)
            try await log.waitFor(.interrupted)
            let barrier = Data([9, 0])
            link.sendAudio(barrier)
            try await waitForVoiceFixture { await socket.audioInput.contains(.audio(barrier)) }
            #expect(await socket.controlMessages.count == 2)
        }
    }

    @Test
    func speechAfterTheAnswerTruncatesWithoutCancelling() async throws {
        try await withVoiceFixture(.openAI) { fixture in
            let dialect = fixture.dialect
            let link = try await fixture.attach()
            let log = VoiceEventLog()
            let reader = log.observe(link)
            defer { reader.cancel() }
            try await log.waitFor(.ready)
            let socket = try await fixture.socket()
            await socket.emit(dialect.responseStarted)
            let pcm = Data(repeating: 3, count: 4_800)
            await socket.emit(try dialect.audio(pcm, item: "item_2"))
            await socket.emit(dialect.turnComplete)
            await socket.emit(dialect.userSpoke)
            try await log.waitFor(.userSpoke)

            // Nothing is generating any more: even Esc cancels nothing, and
            // the answer is cut where it stopped being heard.
            link.playbackWasCut(RealtimeVoicePlaybackCut(heardAudioBytes: 960, cancelsResponse: true))
            try await waitForVoiceFixture { await !socket.controlMessages.isEmpty }
            let barrier = Data([9, 0])
            link.sendAudio(barrier)
            try await waitForVoiceFixture { await socket.audioInput.contains(.audio(barrier)) }
            #expect(await socket.controlMessages == ["conversation.item.truncate item_2 0 20"])
        }
    }

    @Test
    func geminiPlaybackCutSendsNothing() async throws {
        try await withVoiceFixture(.gemini) { fixture in
            let dialect = fixture.dialect
            let link = try await fixture.attach()
            let log = VoiceEventLog()
            let reader = log.observe(link)
            defer { reader.cancel() }
            try await log.waitFor(.ready)
            let socket = try await fixture.socket()
            let pcm = Data(repeating: 4, count: 4_800)
            await socket.emit(try dialect.audio(pcm))
            try await log.waitFor(.audio(pcm))

            // Gemini keeps only what it sent and has no cancellation.
            link.playbackWasCut(RealtimeVoicePlaybackCut(heardAudioBytes: 0, cancelsResponse: true))
            let barrier = Data([9, 0])
            link.sendAudio(barrier)
            try await waitForVoiceFixture { await socket.audioInput.contains(.audio(barrier)) }
            #expect(await socket.controlMessages.isEmpty)
            // The setup and the barrier: nothing else went out.
            #expect(await socket.sentCount == 2)
        }
    }

    @Test
    func voiceToolWaitsForTheHookAfterPresentingItsStart() async throws {
        try await withVoiceFixture(.openAI) { fixture in
            let hook = VoiceToolHook()
            let link = try await fixture.attach(onToolWillExecute: hook.run)
            let log = VoiceEventLog()
            let reader = log.observe(link)
            defer { reader.cancel() }
            let conversation = VoiceConversationLog()
            let conversationReader = conversation.observe(link)
            defer { conversationReader.cancel() }
            try await log.waitFor(.ready)
            let socket = try await fixture.socket()
            await socket.emit(fixture.dialect.responseStarted)
            await socket.emit(try fixture.dialect.tool("first"))

            try await waitForVoiceFixture { hook.calls == ["first \(voiceFixtureTool)"] }
            try await waitForVoiceFixture {
                conversation.events.contains { if case let .toolStarted(call) = $0 { call.id == "first" } else { false } }
            }
            // The hook still runs: the tool did not start.
            #expect(fixture.probe.callIDs.isEmpty)

            hook.release()
            try await waitForVoiceFixture { await socket.toolAndContinuationOrder == ["first"] }
            #expect(fixture.probe.callIDs == ["first"])
            #expect(hook.calls == ["first \(voiceFixtureTool)"])
        }
    }

    @Test(arguments: VoiceFixtureDialect.allCases)
    fileprivate func textPromptDuringVoiceAnswerFailsClearly(dialect: VoiceFixtureDialect) async throws {
        let timing = RealtimeClientTiming(activeResponseTimeout: .milliseconds(100))
        try await withVoiceFixture(dialect, timing: timing) { fixture in
            let link = try await fixture.attach()
            let log = VoiceEventLog()
            let reader = log.observe(link)
            defer { reader.cancel() }
            try await log.waitFor(.ready)
            let socket = try await fixture.socket()
            await socket.emit(dialect.responseStarted)
            let pcm = Data([5, 0])
            await socket.emit(try dialect.audio(pcm))
            try await log.waitFor(.audio(pcm))

            // The voice answer never ends while the prompt waits for it.
            do {
                _ = try await fixture.client.sendPrompt(
                    sessionID: voiceFixtureSession, prompt: "Typed question", attachments: []
                ) { _ in }
                Issue.record("Expected the voice answer to keep the prompt out")
            } catch let error as RealtimeGenerationClientError {
                #expect(error == .voiceResponseInProgress)
            }
            #expect(!(await socket.sawPrompt))
            #expect(await fixture.server.socketCount == 1)
            #expect(link.isOpen)
            #expect(await fixture.client.snapshotSession(id: voiceFixtureSession)?.history.isEmpty == true)
        }
    }

    @Test(arguments: VoiceFixtureDialect.allCases)
    fileprivate func textPromptAfterAbandonedVoiceAnswerUsesAFreshSocket(dialect: VoiceFixtureDialect) async throws {
        let timing = RealtimeClientTiming(activeResponseTimeout: .milliseconds(100))
        try await withVoiceFixture(dialect, timing: timing) { fixture in
            let link = try await fixture.attach()
            let log = VoiceEventLog()
            let reader = log.observe(link)
            defer { reader.cancel() }
            try await log.waitFor(.ready)
            let old = try await fixture.socket()
            await old.emit(dialect.responseStarted)
            let pcm = Data([6, 0])
            await old.emit(try dialect.audio(pcm))
            try await log.waitFor(.audio(pcm))
            // Nobody listens to that answer any more.
            await link.close()

            let text = Task {
                try await fixture.client.sendPrompt(sessionID: voiceFixtureSession, prompt: "Typed question", attachments: []) { _ in }
            }
            defer { text.cancel() }
            let fresh = try await fixture.socket(index: 1)
            try await waitForVoiceFixture { await fresh.sawPrompt }
            #expect(await old.isClosed)
            #expect(!(await old.sawPrompt))
            await fresh.emit(dialect.responseStarted)
            await fresh.emit(try dialect.outputTranscript("Typed answer"))
            await fresh.emit(dialect.turnComplete)
            #expect(try await text.value.text == "Typed answer")
        }
    }

    @Test
    func geminiGoAwayWaitsForVoiceResponse() async throws {
        try await withVoiceFixture(.gemini) { fixture in
            let link = try await fixture.attach()
            let log = VoiceEventLog()
            let reader = log.observe(link)
            defer { reader.cancel() }
            try await log.waitFor(.ready)
            let old = try await fixture.socket()
            await old.emit(try fixture.dialect.outputTranscript("Working"))
            await old.emit(voiceResumptionHandle)
            await old.emit(#"{"goAway":{"timeLeft":"20s"}}"#)
            let playback = Data([9, 0])
            await old.emit(try fixture.dialect.audio(playback))
            try await log.waitFor(.audio(playback))
            #expect(await fixture.server.socketCount == 1)
            await old.emit(fixture.dialect.turnComplete)
            try await log.waitFor(.turnComplete)
            try await waitForVoiceFixture { log.events.filter { $0 == .ready }.count == 2 }
            let fresh = try await fixture.socket(index: 1)
            let setup = try await fresh.configuration()
            #expect(setup.handle == "voice-resume-token")
        }
    }

    @Test
    func geminiToolResultSurvivesTurnEndDuringExecution() async throws {
        try await withVoiceFixture(.gemini) { fixture in
            let dialect = fixture.dialect
            let link = try await fixture.attach()
            let log = VoiceEventLog()
            let reader = log.observe(link)
            defer { reader.cancel() }
            let conversation = VoiceConversationLog()
            let conversationReader = conversation.observe(link)
            defer { conversationReader.cancel() }
            try await log.waitFor(.ready)
            let socket = try await fixture.socket()
            await socket.emit(try dialect.inputTranscript("Check my mail."))
            await socket.emit(try dialect.outputTranscript("Checking now."))
            fixture.probe.hold(true)
            defer { fixture.probe.hold(false) }
            await socket.emit(try dialect.tool("mail"))
            try await waitForVoiceFixture { fixture.probe.callIDs == ["mail"] }
            // Gemini Live completes the turn right after the toolCall, before the result exists.
            await socket.emit(dialect.turnComplete)
            try await conversation.waitFor(.responseEnded(toolsPending: true))
            fixture.probe.hold(false)
            try await waitForVoiceFixture { await socket.toolAndContinuationOrder == ["mail"] }

            // A barge-in while a tool runs keeps the call answerable too.
            fixture.probe.hold(true)
            await socket.emit(try dialect.tool("photos"))
            try await waitForVoiceFixture { fixture.probe.callIDs == ["mail", "photos"] }
            await socket.emit(try dialect.inputTranscript("Still there?"))
            await socket.emit(dialect.interrupted)
            try await log.waitFor(.interrupted)
            try await waitForVoiceFixture {
                conversation.events.count { $0 == .responseEnded(toolsPending: true) } == 2
            }
            fixture.probe.hold(false)
            try await waitForVoiceFixture { await socket.toolAndContinuationOrder == ["mail", "photos"] }

            await socket.emit(try dialect.outputTranscript("One new message."))
            await socket.emit(dialect.turnComplete)
            try await conversation.waitFor(.responseEnded(toolsPending: false))
            let events = conversation.events
            try #require(events.count == 11)
            #expect(Array(events.prefix(2)) == [.userTranscript("Check my mail."), .assistantTranscript("Checking now.")])
            #expect(events[3] == .responseEnded(toolsPending: true))
            try expectVoiceTool(start: events[2], completion: events[4], id: "mail")
            #expect(events[6] == .responseEnded(toolsPending: true))
            try expectVoiceTool(start: events[5], completion: events[7], id: "photos")
            #expect(Array(events.suffix(3)) == [
                .userTranscript("Still there?"), .assistantTranscript("One new message."), .responseEnded(toolsPending: false)
            ])
        }
    }

    @Test(arguments: VoiceFixtureDialect.allCases)
    fileprivate func nonrecoverableFailureClosesWithAttributedMessage(dialect: VoiceFixtureDialect) async throws {
        try await withVoiceFixture(dialect) { fixture in
            let link = try await fixture.attach()
            let log = VoiceEventLog()
            let reader = log.observe(link)
            defer { reader.cancel() }
            try await log.waitFor(.ready)
            let socket = try await fixture.socket()
            await socket.emit(dialect.providerFailure)
            let message = RealtimeFailure(.providerError).attributed(to: dialect.entry.displayName).localizedDescription
            try await log.waitFor(.closed(.failed(message)))
            #expect(!link.isOpen)
            #expect(await fixture.server.socketCount == 1)
        }
    }

    // MARK: - Thinking

    @Test
    func geminiUtteranceKeepsTheVoiceTurnOpenUntilTheInteractionEnds() async throws {
        try await withVoiceFixture(.gemini) { fixture in
            let dialect = fixture.dialect
            let link = try await fixture.attach()
            let log = VoiceEventLog()
            let reader = log.observe(link)
            defer { reader.cancel() }
            let conversation = VoiceConversationLog()
            let conversationReader = conversation.observe(link)
            defer { conversationReader.cancel() }
            try await log.waitFor(.ready)
            let socket = try await fixture.socket()
            await socket.emit(try dialect.inputTranscript("What is the weather?"))
            await socket.emit(try voiceThought("Checking the forecast."))
            let first = Data([1, 0])
            await socket.emit(try dialect.audio(first))
            await socket.emit(try dialect.outputTranscript("Let me look."))
            // The model goes on reasoning in the background: the utterance is
            // a playback boundary, but the turn stays open.
            await socket.emit(voiceUtteranceComplete)
            try await conversation.waitFor(.responseEnded(toolsPending: true))
            try await log.waitFor(.turnComplete)
            #expect(!conversation.events.contains(.responseEnded(toolsPending: false)))

            let second = Data([2, 0])
            await socket.emit(try dialect.audio(second))
            await socket.emit(try dialect.outputTranscript("It is sunny."))
            await socket.emit(voiceInteractionComplete)
            try await conversation.waitFor(.responseEnded(toolsPending: false))
            try await waitForVoiceFixture { log.events.count { $0 == .turnComplete } == 2 }

            // The conversation separates the utterances; the history records
            // each one apart, and never the reasoning.
            #expect(conversation.events == [
                .userTranscript("What is the weather?"),
                .assistantThought("Checking the forecast."),
                .assistantTranscript("Let me look."),
                .responseEnded(toolsPending: true),
                .assistantTranscript("\n\nIt is sunny."),
                .responseEnded(toolsPending: false)
            ])
            #expect(log.events == [.ready, .audio(first), .turnComplete, .audio(second), .turnComplete])
            #expect(await fixture.client.snapshotSession(id: voiceFixtureSession)?.history == [
                AgentRuntimeMessage(role: .user, content: "What is the weather?"),
                AgentRuntimeMessage(role: .assistant, content: "Let me look."),
                AgentRuntimeMessage(role: .assistant, content: "It is sunny.")
            ])
        }
    }

    @Test
    func geminiReasoningIsAnAssistantThought() async throws {
        try await withVoiceFixture(.gemini) { fixture in
            let link = try await fixture.attach()
            let log = VoiceEventLog()
            let reader = log.observe(link)
            defer { reader.cancel() }
            let conversation = VoiceConversationLog()
            let conversationReader = conversation.observe(link)
            defer { conversationReader.cancel() }
            try await log.waitFor(.ready)
            let socket = try await fixture.socket()
            await socket.emit(try voiceThought("Weighing "))
            await socket.emit(try voiceThought("the options."))
            await socket.emit(voiceInteractionComplete)
            try await conversation.waitFor(.responseEnded(toolsPending: false))

            #expect(conversation.events == [
                .assistantThought("Weighing "), .assistantThought("the options."), .responseEnded(toolsPending: false)
            ])
            #expect(await fixture.client.snapshotSession(id: voiceFixtureSession)?.history.isEmpty == true)
        }
    }

    @Test
    func geminiTextPromptWaitsForTheVoiceInteractionInProgress() async throws {
        let timing = RealtimeClientTiming(activeResponseTimeout: .milliseconds(100))
        try await withVoiceFixture(.gemini, timing: timing) { fixture in
            let dialect = fixture.dialect
            let link = try await fixture.attach()
            let log = VoiceEventLog()
            let reader = log.observe(link)
            defer { reader.cancel() }
            let conversation = VoiceConversationLog()
            let conversationReader = conversation.observe(link)
            defer { conversationReader.cancel() }
            try await log.waitFor(.ready)
            let socket = try await fixture.socket()
            await socket.emit(try dialect.outputTranscript("Let me think."))
            await socket.emit(voiceUtteranceComplete)
            try await conversation.waitFor(.responseEnded(toolsPending: true))

            // The model reasons in the background: its response is still
            // active, so the prompt never reaches it.
            do {
                _ = try await fixture.client.sendPrompt(
                    sessionID: voiceFixtureSession, prompt: "Typed question", attachments: []
                ) { _ in }
                Issue.record("Expected the interaction in progress to keep the prompt out")
            } catch let error as RealtimeGenerationClientError {
                #expect(error == .voiceResponseInProgress)
            }
            #expect(!(await socket.sawPrompt))

            // Once the interaction ends, the prompt goes out on the same socket.
            await socket.emit(try dialect.outputTranscript("Here it is."))
            await socket.emit(voiceInteractionComplete)
            try await conversation.waitFor(.responseEnded(toolsPending: false))
            let text = Task {
                try await fixture.client.sendPrompt(
                    sessionID: voiceFixtureSession, prompt: "Typed question", attachments: []
                ) { _ in }
            }
            defer { text.cancel() }
            try await waitForVoiceFixture { await socket.sawPrompt }
            await socket.emit(try dialect.outputTranscript("Typed answer"))
            await socket.emit(voiceInteractionComplete)
            #expect(try await text.value.text == "Typed answer")
            #expect(await fixture.server.socketCount == 1)
            #expect(await fixture.client.snapshotSession(id: voiceFixtureSession)?.history.map(\.content) == [
                "Let me think.", "Here it is.", "Typed question", "Typed answer"
            ])
        }
    }

    @Test
    func geminiGoAwayWaitsForTheVoiceInteractionInProgress() async throws {
        try await withVoiceFixture(.gemini) { fixture in
            let dialect = fixture.dialect
            let link = try await fixture.attach()
            let log = VoiceEventLog()
            let reader = log.observe(link)
            defer { reader.cancel() }
            let conversation = VoiceConversationLog()
            let conversationReader = conversation.observe(link)
            defer { conversationReader.cancel() }
            try await log.waitFor(.ready)
            let old = try await fixture.socket()
            await old.emit(try dialect.outputTranscript("Let me think."))
            await old.emit(voiceResumptionHandle)
            await old.emit(voiceUtteranceComplete)
            await old.emit(#"{"goAway":{"timeLeft":"20s"}}"#)
            await old.emit(try voiceThought("Still reasoning."))
            try await conversation.waitFor(.assistantThought("Still reasoning."))
            // The socket stays until the interaction ends.
            #expect(await fixture.server.socketCount == 1)
            #expect(!(await old.isClosed))

            await old.emit(try dialect.outputTranscript("Done."))
            await old.emit(voiceInteractionComplete)
            try await conversation.waitFor(.responseEnded(toolsPending: false))
            try await waitForVoiceFixture { log.events.count { $0 == .ready } == 2 }
            #expect(await old.isClosed)
            let setup = try await fixture.socket(index: 1).configuration()
            #expect(setup.handle == "voice-resume-token")
            #expect(link.isOpen)
        }
    }

    @Test(arguments: VoiceFixtureDialect.allCases)
    fileprivate func thinkingChangeRealignsTheOpenVoiceConnection(dialect: VoiceFixtureDialect) async throws {
        try await withVoiceFixture(dialect) { fixture in
            let link = try await fixture.attach()
            let log = VoiceEventLog()
            let reader = log.observe(link)
            defer { reader.cancel() }
            try await log.waitFor(.ready)
            let old = try await fixture.socket()
            #expect(try await old.configuration().thinkingLevel == nil)
            await fixture.client.updateSessionOptions(
                id: voiceFixtureSession, systemPrompt: "Speak naturally.", allowedToolNames: [voiceFixtureTool],
                thinkingSelection: .low, preserveThinking: false
            )
            if dialect == .gemini {
                try await waitForVoiceFixture { log.events.count { $0 == .ready } == 2 }
                #expect(link.isOpen)
                #expect(await old.isClosed)
                let setup = try await fixture.socket(index: 1).configuration()
                #expect(setup.thinkingLevel == "LOW")
                #expect(setup.includesThoughts == true)
                #expect(setup.toolBehaviors == ["NON_BLOCKING"])
                #expect(setup.handle == nil)
            } else {
                // No thinking level: the next prompt finds the same socket.
                let text = Task {
                    try await fixture.client.sendPrompt(
                        sessionID: voiceFixtureSession, prompt: "Text question", attachments: []
                    ) { _ in }
                }
                defer { text.cancel() }
                try await waitForVoiceFixture { await old.sawPrompt }
                await old.emit(dialect.responseStarted)
                await old.emit(dialect.turnComplete)
                _ = try await text.value
                #expect(await fixture.server.socketCount == 1)
                #expect(await !old.isClosed)
            }
        }
    }
}

private let voiceFixtureSession = "voice-fixture-session"
private let voiceFixtureTool = "voice.echo"
private let voiceToolWireName = "tool_voice_echo"
private let voiceResumptionHandle = #"{"sessionResumptionUpdate":{"resumable":true,"newHandle":"voice-resume-token"}}"#
private let voiceUtteranceComplete = #"{"serverContent":{"turnComplete":true,"interactionStatus":"IN_PROGRESS"}}"#
private let voiceInteractionComplete = #"{"serverContent":{"turnComplete":true,"interactionStatus":"IDLE"}}"#

/// A Gemini Live reasoning summary.
private func voiceThought(_ text: String) throws -> String {
    try RealtimeWireJSON.encode(["serverContent": ["modelTurn": ["parts": [["text": text, "thought": true]]]]])
}

fileprivate enum VoiceFixtureDialect: CaseIterable, Sendable {
    case gemini, openAI

    var entry: RealtimeProviderEntry { RealtimeModelRegistry.entries[self == .gemini ? 0 : 1] }
    var greeting: String? { self == .openAI ? #"{"type":"session.created"}"# : nil }
    var ready: String { self == .gemini ? #"{"setupComplete":{}}"# : #"{"type":"session.updated"}"# }
    var responseStarted: String? { self == .openAI ? #"{"type":"response.created"}"# : nil }
    var turnComplete: String {
        self == .gemini ? #"{"serverContent":{"turnComplete":true}}"# : #"{"type":"response.done"}"#
    }
    var interrupted: String {
        self == .gemini
            ? #"{"serverContent":{"interrupted":true}}"#
            : #"{"type":"response.done","response":{"status":"cancelled"}}"#
    }
    var userSpoke: String {
        self == .gemini
            ? #"{"voiceActivity":{"type":"ACTIVITY_START"}}"#
            : #"{"type":"input_audio_buffer.speech_started"}"#
    }
    var providerFailure: String {
        let error = ["message": "Untrusted error with key secret and URL wss://voice.invalid/private"]
        return self == .gemini
            ? #"{"error":{"message":"\#(error["message"]!)"}}"#
            : #"{"type":"error","error":{"message":"\#(error["message"]!)"}}"#
    }

    func inputTranscript(_ text: String) throws -> String {
        switch self {
        case .gemini: try RealtimeWireJSON.encode(["serverContent": ["inputTranscription": ["text": text]]])
        case .openAI:
            try RealtimeWireJSON.encode(["type": "conversation.item.input_audio_transcription.completed", "transcript": text])
        }
    }

    func outputTranscript(_ text: String) throws -> String {
        switch self {
        case .gemini: try RealtimeWireJSON.encode(["serverContent": ["outputTranscription": ["text": text]]])
        case .openAI: try RealtimeWireJSON.encode(["type": "response.output_audio_transcript.delta", "delta": text])
        }
    }

    func audio(_ data: Data) throws -> String {
        let encoded = data.base64EncodedString()
        switch self {
        case .gemini:
            return try RealtimeWireJSON.encode(["serverContent": ["modelTurn": ["parts": [["inlineData": ["data": encoded]]]]]])
        case .openAI: return try RealtimeWireJSON.encode(["type": "response.output_audio.delta", "delta": encoded])
        }
    }

    /// OpenAI audio of an output item, as the server tags it.
    func audio(_ data: Data, item: String) throws -> String {
        try RealtimeWireJSON.encode([
            "type": "response.output_audio.delta", "item_id": item, "content_index": 0,
            "delta": data.base64EncodedString()
        ])
    }

    func tool(_ id: String) throws -> String {
        switch self {
        case .gemini: try RealtimeWireJSON.encode(["toolCall": ["functionCalls": [["name": voiceToolWireName, "id": id]]]])
        case .openAI:
            try RealtimeWireJSON.encode([
                "type": "response.function_call_arguments.done", "call_id": id, "name": voiceToolWireName, "arguments": "{}"
            ])
        }
    }
}

private func waitForVoiceFixture(
    isolation: isolated (any Actor)? = #isolation,
    _ condition: () async -> Bool
) async throws {
    let deadline = ContinuousClock.now + .seconds(30)
    while !(await condition()) {
        try #require(ContinuousClock.now < deadline, "Timed out waiting for the scripted voice session")
        try await Task.sleep(for: .milliseconds(5))
    }
}

private final class VoiceEventLog: Sendable {
    private let received = Mutex<[RealtimeVoiceEvent]>([])
    var events: [RealtimeVoiceEvent] { received.withLock { $0 } }

    func observe(_ link: RealtimeVoiceLink) -> Task<Void, Never> {
        Task {
            for await event in link.events { received.withLock { $0.append(event) } }
        }
    }

    func waitFor(_ event: RealtimeVoiceEvent) async throws {
        try await waitForVoiceFixture { self.events.contains(event) }
    }
}

private final class VoiceConversationLog: Sendable {
    private let received = Mutex<[RealtimeVoiceConversationEvent]>([])
    var events: [RealtimeVoiceConversationEvent] { received.withLock { $0 } }

    func observe(_ link: RealtimeVoiceLink) -> Task<Void, Never> {
        Task {
            for await event in link.conversation { received.withLock { $0.append(event) } }
        }
    }

    func waitFor(_ event: RealtimeVoiceConversationEvent) async throws {
        try await waitForVoiceFixture { self.events.contains(event) }
    }
}

private func expectVoiceTool(
    start: RealtimeVoiceConversationEvent, completion: RealtimeVoiceConversationEvent, id: String
) throws {
    guard case let .toolStarted(call) = start,
          case let .toolCompleted(completedCall, result) = completion else {
        Issue.record("Expected start and completion for voice tool \(id)")
        return
    }
    #expect(call == completedCall)
    #expect(call.id == id)
    #expect(call.name == voiceFixtureTool)
    #expect(call.argumentsObject.isEmpty)
    #expect(result.status == .completed)
    #expect(result.modelOutput == "voice output \(id)")
}

private final class VoiceToolProbe: Sendable {
    private let state = Mutex((held: false, calls: [(String, UUID?)]()))
    var callIDs: [String] { state.withLock { $0.calls.map(\.0) } }
    var turnIDs: [UUID?] { state.withLock { $0.calls.map(\.1) } }
    func hold(_ held: Bool) { state.withLock { $0.held = held } }

    func execute(_ call: AgentToolCall) async throws -> String {
        state.withLock { $0.calls.append((call.id, AgentToolAuthorizationContext.turnID)) }
        try await waitForVoiceFixture { self.state.withLock { !$0.held } }
        return "voice output \(call.id)"
    }
}

/// An `onToolWillExecute` hook that records its calls and holds them until
/// released.
private final class VoiceToolHook: Sendable {
    private let state = Mutex((released: false, calls: [String]()))
    var calls: [String] { state.withLock { $0.calls } }
    func release() { state.withLock { $0.released = true } }

    @Sendable func run(_ call: DirectAgentToolCall) async {
        state.withLock { $0.calls.append("\(call.id) \(call.name)") }
        try? await waitForVoiceFixture { self.state.withLock { $0.released } }
    }
}

private struct VoiceFixture: Sendable {
    let dialect: VoiceFixtureDialect
    let client: RealtimeGenerationClient
    let server: VoiceScriptServer
    let probe: VoiceToolProbe

    func attach(
        _ authorizationID: UUID = UUID(),
        onToolWillExecute: (@Sendable (DirectAgentToolCall) async -> Void)? = nil
    ) async throws -> RealtimeVoiceLink {
        try await client.attachVoice(
            sessionID: voiceFixtureSession, authorizationTurnID: authorizationID, onToolWillExecute: onToolWillExecute
        )
    }

    func socket(index: Int = 0) async throws -> VoiceScriptSocket {
        try await waitForVoiceFixture { await server.socketCount > index }
        return try #require(await server.socket(at: index))
    }
}

private func withVoiceFixture(
    _ dialect: VoiceFixtureDialect,
    automaticReady: Bool = true,
    timing: RealtimeClientTiming = .production,
    _ body: (VoiceFixture) async throws -> Void
) async throws {
    let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: workspace) }
    let server = VoiceScriptServer(dialect: dialect, automaticReady: automaticReady)
    let probe = VoiceToolProbe()
    let client = RealtimeGenerationClient(
        configuration: AgentRuntimeConfiguration(
            modelID: "fixture-voice-live", workingDirectory: workspace, maxToolRounds: 8, toolAuthorizationHandler: nil
        ),
        match: RealtimeModelMatch(
            entry: dialect.entry, modelID: "fixture-voice-live", endpoint: URL(string: "wss://voice.invalid/realtime")!,
            headers: [], providerDisplayName: dialect.entry.displayName
        ),
        swiftFeatureRuntime: SwiftFeatureRuntime(features: []),
        socketFactory: { await server.connect() },
        timing: timing
    )
    await client.updateToolProviders([
        AgentToolProvider(
            tools: [ToolDescriptor(name: voiceFixtureTool, description: "Fixture voice tool", inputSchema: #"{"type":"object"}"#)],
            executor: probe.execute
        )
    ], sessionID: voiceFixtureSession)
    await client.createSession(
        id: voiceFixtureSession, cwd: workspace.path, systemPrompt: "Speak naturally.", allowedToolNames: [voiceFixtureTool]
    )
    do {
        try await body(VoiceFixture(dialect: dialect, client: client, server: server, probe: probe))
    } catch {
        await client.shutdown()
        throw error
    }
    await client.shutdown()
}

private actor VoiceScriptServer {
    let dialect: VoiceFixtureDialect
    let automaticReady: Bool
    var sockets: [VoiceScriptSocket] = []

    init(dialect: VoiceFixtureDialect, automaticReady: Bool) {
        self.dialect = dialect
        self.automaticReady = automaticReady
    }

    var socketCount: Int { sockets.count }
    func socket(at index: Int) -> VoiceScriptSocket? { sockets.indices.contains(index) ? sockets[index] : nil }

    func connect() -> VoiceScriptSocket {
        let socket = VoiceScriptSocket(dialect: dialect, automaticReady: automaticReady)
        sockets.append(socket)
        return socket
    }
}

private enum VoiceInputRecord: Sendable, Equatable {
    case audio(Data)
    case end
}

// Like the text fixture, this socket scripts complete messages and can park a single reader.
private actor VoiceScriptSocket: RealtimeSocket {
    struct Configuration: Sendable {
        let instructions: String?
        let handle: String?
        /// `thinkingConfig.thinkingLevel` and `thinkingConfig.includeThoughts`.
        var thinkingLevel: String?
        var includesThoughts: Bool?
        /// The `behavior` of each tool declaration, in order.
        var toolBehaviors: [String?] = []
    }

    private let dialect: VoiceFixtureDialect
    private let automaticReady: Bool
    private var sent: [String] = []
    private var incoming: [String]
    private var reader: CheckedContinuation<String?, any Error>?
    private var failure: RealtimeFailure?
    private(set) var isClosed = false

    init(dialect: VoiceFixtureDialect, automaticReady: Bool) {
        self.dialect = dialect
        self.automaticReady = automaticReady
        incoming = dialect.greeting.map { [$0] } ?? []
    }

    func send(_ text: String) throws {
        sent.append(text)
        let message = try RealtimeWireJSON.decodeObject(text)
        if automaticReady, message["setup"] != nil || message["type"] as? String == "session.update" {
            emit(dialect.ready)
        }
    }

    func receive() async throws -> String? {
        if !incoming.isEmpty { return incoming.removeFirst() }
        if let failure { throw failure }
        if isClosed { return nil }
        return try await withCheckedThrowingContinuation { reader = $0 }
    }

    func close() {
        isClosed = true
        incoming.removeAll()
        reader?.resume(returning: nil)
        reader = nil
    }

    func emit(_ text: String?) {
        guard let text, !isClosed, failure == nil else { return }
        if let reader {
            self.reader = nil
            reader.resume(returning: text)
        } else {
            incoming.append(text)
        }
    }

    func drop(_ cause: RealtimeFailure.Cause) {
        let failure = RealtimeFailure(cause)
        self.failure = failure
        reader?.resume(throwing: failure)
        reader = nil
    }

    private var messages: [[String: Any]] { sent.compactMap { try? RealtimeWireJSON.decodeObject($0) } }

    var sentCount: Int { sent.count }

    var audioInput: [VoiceInputRecord] {
        messages.compactMap { message in
            if let input = message["realtimeInput"] as? [String: Any] {
                if input["audioStreamEnd"] as? Bool == true { return .end }
                return ((input["audio"] as? [String: Any])?["data"] as? String)
                    .flatMap { Data(base64Encoded: $0) }.map(VoiceInputRecord.audio)
            }
            guard message["type"] as? String == "input_audio_buffer.append" else { return nil }
            return (message["audio"] as? String).flatMap { Data(base64Encoded: $0) }.map(VoiceInputRecord.audio)
        }
    }

    var toolAndContinuationOrder: [String] {
        messages.flatMap { message -> [String] in
            if message["type"] as? String == "response.create" { return ["response.create"] }
            if let callID = (message["item"] as? [String: Any])?["call_id"] as? String { return [callID] }
            let response = message["toolResponse"] as? [String: Any]
            return (response?["functionResponses"] as? [[String: Any]])?.compactMap { $0["id"] as? String } ?? []
        }
    }

    var sawPrompt: Bool {
        if dialect == .openAI { return messages.contains { $0["type"] as? String == "response.create" } }
        return messages.contains { ($0["realtimeInput"] as? [String: Any])?["text"] != nil }
    }

    /// The cancellations and truncations sent, in order; a truncation as
    /// "type item_id content_index audio_end_ms".
    var controlMessages: [String] {
        messages.compactMap { message in
            guard let type = message["type"] as? String else { return nil }
            switch type {
            case "response.cancel": return type
            case "conversation.item.truncate":
                let item = message["item_id"] as? String ?? ""
                let index = (message["content_index"] as? NSNumber)?.intValue ?? -1
                let end = (message["audio_end_ms"] as? NSNumber)?.intValue ?? -1
                return "\(type) \(item) \(index) \(end)"
            default: return nil
            }
        }
    }

    func waitForConfiguration() async throws {
        try await waitForVoiceFixture { !self.sent.isEmpty }
    }

    func configuration() async throws -> Configuration {
        try await waitForConfiguration()
        let message = try #require(messages.first)
        if let setup = message["setup"] as? [String: Any] {
            let system = setup["systemInstruction"] as? [String: Any]
            let thinking = (setup["generationConfig"] as? [String: Any])?["thinkingConfig"] as? [String: Any]
            let tools = (setup["tools"] as? [[String: Any]])?.first?["functionDeclarations"] as? [[String: Any]]
            return Configuration(
                instructions: (system?["parts"] as? [[String: Any]])?.first?["text"] as? String,
                handle: (setup["sessionResumption"] as? [String: Any])?["handle"] as? String,
                thinkingLevel: thinking?["thinkingLevel"] as? String,
                includesThoughts: thinking?["includeThoughts"] as? Bool,
                toolBehaviors: tools?.map { $0["behavior"] as? String } ?? []
            )
        }
        return Configuration(instructions: (message["session"] as? [String: Any])?["instructions"] as? String, handle: nil)
    }
}
