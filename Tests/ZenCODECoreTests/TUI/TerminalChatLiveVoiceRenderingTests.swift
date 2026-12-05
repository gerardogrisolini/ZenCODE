//
//  TerminalChatLiveVoiceRenderingTests.swift
//  ZenCODECoreTests
//
//  The terminal renders a live voice turn like a chat turn: the transcript of
//  the user as a typed prompt, the speech of the model as an assistant block,
//  the tools as the standard cards. It is not a turn of the terminal: nothing
//  generates, and nothing of it is read aloud a second time.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@ChatSessionActor
@Suite("Terminal live voice rendering")
struct TerminalChatLiveVoiceRenderingTests: RenderCoordinatorTestSupport {
    private let result = DirectAgentToolResult(output: "contents", summary: "read note")

    // MARK: Rendering

    @Test("a live voice turn is rendered like a typed turn")
    func voiceTurnIsRenderedLikeATypedTurn() async throws {
        let fixture = try Fixture(renderer: makeRenderer(standardErrorIsTerminal: false))
        defer { fixture.cleanUp() }
        let call = exampleReadFileCall(id: "voice-read")

        await fixture.presenter.turnWillStart(await fixture.voiceRequest("Read my note"))
        await fixture.presenter.presentAssistantContent("I'll read it.")
        await fixture.presenter.presentToolCallStarted(call)
        await fixture.presenter.presentToolCallCompleted(call, result: result)
        await fixture.presenter.presentToolCallSettled(call, result: result)
        await fixture.presenter.presentAssistantContent("The note ")
        await fixture.presenter.presentAssistantContent("is ready.")
        await fixture.finishVoiceTurn(answer: "The note is ready.")

        let raw = await fixture.renderer.capturedText()
        let text = await fixture.renderer.capturedPlainText()
        // The user's words keep the style of a typed prompt.
        #expect(raw.contains("\(TerminalStyle.Prompt.background)> Read my note"))
        let prompt = try #require(text.range(of: "> Read my note"))
        let comment = try #require(text.range(of: "I'll read it."))
        let card = try #require(text.range(of: "Example.swift"))
        let answer = try #require(text.range(of: "The note is ready."))
        #expect(prompt.upperBound <= comment.lowerBound)
        #expect(comment.upperBound <= card.lowerBound)
        #expect(card.upperBound <= answer.lowerBound)
        #expect(!text.contains("Done."))
        // The answer is written once, though both the final response and the
        // end of the turn close the output.
        #expect(text.components(separatedBy: "The note is ready.").count == 2)
        #expect(fixture.presenter.liveVoiceTurn == nil)
    }

    @Test("a live voice turn that ends on a tool writes no Done")
    func voiceTurnWithoutAnswerWritesNoDone() async throws {
        let fixture = try Fixture(renderer: makeRenderer(standardErrorIsTerminal: false))
        defer { fixture.cleanUp() }
        let call = exampleReadFileCall(id: "voice-read")

        await fixture.presenter.turnWillStart(await fixture.voiceRequest("Read my note"))
        await fixture.presenter.presentToolCallStarted(call)
        await fixture.presenter.presentToolCallCompleted(call, result: result)
        await fixture.presenter.presentToolCallSettled(call, result: result)
        await fixture.finishVoiceTurn(answer: "")

        let text = await fixture.renderer.capturedPlainText()
        #expect(text.contains("Example.swift"))
        #expect(!text.contains("Done."))
        #expect(fixture.presenter.liveVoiceTurn == nil)
    }

    @Test("a blank transcript writes no prompt row")
    func blankTranscriptWritesNoPrompt() async throws {
        let fixture = try Fixture(renderer: makeRenderer(standardErrorIsTerminal: false))
        defer { fixture.cleanUp() }

        await fixture.presenter.turnWillStart(await fixture.voiceRequest(" \n "))
        await fixture.presenter.presentAssistantContent("Hello there")
        await fixture.finishVoiceTurn(answer: "Hello there")

        let raw = await fixture.renderer.capturedText()
        let text = await fixture.renderer.capturedPlainText()
        #expect(!raw.contains(TerminalStyle.Prompt.background))
        #expect(text.contains("Hello there"))
        #expect(!text.contains("> "))
    }

    @Test("a live voice turn closed by turnWillFinish alone still writes its answer once")
    func turnWillFinishAloneWritesTheAnswer() async throws {
        let fixture = try Fixture(renderer: makeRenderer(standardErrorIsTerminal: false))
        defer { fixture.cleanUp() }

        await fixture.presenter.turnWillStart(await fixture.voiceRequest("Hi"))
        await fixture.presenter.presentAssistantContent("Pending words")
        await fixture.presenter.turnWillFinish()

        let text = await fixture.renderer.capturedPlainText()
        #expect(text.components(separatedBy: "Pending words").count == 2)
        #expect(fixture.presenter.liveVoiceTurn == nil)
    }

    // MARK: Isolation from the terminal's own turns

    @Test("a live voice turn does not generate and leaves the terminal's own buffer alone")
    func voiceTurnLeavesGenerationAndOwnOutputAlone() async throws {
        let fixture = try Fixture(renderer: makeRenderer(standardErrorIsTerminal: false))
        defer { fixture.cleanUp() }
        let own = TerminalAssistantResponseBuffer()
        await own.append("typed block")
        fixture.terminal.activeAssistantOutput = own
        let call = exampleReadFileCall(id: "voice-read")

        await fixture.presenter.turnWillStart(await fixture.voiceRequest("Read my note"))
        await fixture.presenter.presentAssistantContent("Voice words")
        await fixture.presenter.presentToolCallStarted(call)
        await fixture.presenter.presentToolCallCompleted(call, result: result)
        await fixture.presenter.presentToolCallSettled(call, result: result)
        await fixture.finishVoiceTurn(answer: "")

        // The block of the turn the terminal runs is the same and untouched.
        #expect(fixture.terminal.activeAssistantOutput === own)
        #expect(await own.takePending() == "typed block")
        let text = await fixture.renderer.capturedPlainText()
        #expect(text.contains("Voice words"))
        // No request, no processing indicator, no replaced metrics.
        let state = await fixture.terminal.statusBar.state
        #expect(!state.isProcessing)
        #expect(!state.shouldReplaceMetricsOnNextUpdate)
    }

    @Test("a live voice turn without an own buffer does not create one")
    func voiceTurnLeavesNoActiveOutput() async throws {
        let fixture = try Fixture(renderer: makeRenderer(standardErrorIsTerminal: false))
        defer { fixture.cleanUp() }

        await fixture.presenter.turnWillStart(await fixture.voiceRequest("Hi"))
        await fixture.presenter.presentAssistantContent("Words")
        #expect(fixture.terminal.activeAssistantOutput == nil)
        await fixture.finishVoiceTurn(answer: "Words")

        #expect(fixture.terminal.activeAssistantOutput == nil)
    }

    @Test("a turn of the terminal still streams into its own buffer")
    func ownTurnStillUsesItsBuffer() async throws {
        let fixture = try Fixture(renderer: makeRenderer(standardErrorIsTerminal: false))
        defer { fixture.cleanUp() }
        let own = TerminalAssistantResponseBuffer()
        fixture.terminal.activeAssistantOutput = own

        await fixture.presenter.turnWillStart(await fixture.typedRequest())
        await fixture.presenter.presentAssistantContent("typed answer")

        #expect(await own.takePending() == "typed answer")
        #expect(fixture.presenter.liveVoiceTurn == nil)
        let text = await fixture.renderer.capturedPlainText()
        #expect(!text.contains("typed answer"))
    }

    @Test("a turn of the terminal that starts drops a voice turn left open")
    func ownTurnDropsAStaleVoiceTurn() async throws {
        let fixture = try Fixture(renderer: makeRenderer(standardErrorIsTerminal: false))
        defer { fixture.cleanUp() }
        let own = TerminalAssistantResponseBuffer()

        await fixture.presenter.turnWillStart(await fixture.voiceRequest("Voice"))
        await fixture.presenter.presentAssistantContent("stale voice words")
        fixture.terminal.activeAssistantOutput = own
        await fixture.presenter.turnWillStart(await fixture.typedRequest())
        await fixture.presenter.presentAssistantContent("typed answer")

        #expect(fixture.presenter.liveVoiceTurn == nil)
        #expect(await own.takePending() == "typed answer")
        let text = await fixture.renderer.capturedPlainText()
        #expect(!text.contains("stale voice words"))
    }

    @Test("a new session drops the voice turn without writing what it held")
    func sessionChangeDropsTheVoiceTurn() async throws {
        let fixture = try Fixture(renderer: makeRenderer(standardErrorIsTerminal: false))
        defer { fixture.cleanUp() }

        await fixture.presenter.turnWillStart(await fixture.voiceRequest("Voice"))
        await fixture.presenter.presentAssistantContent("old session words")
        await fixture.presenter.sessionDidChange(sessionID: "terminal-next")

        #expect(fixture.presenter.liveVoiceTurn == nil)
        // What still arrives from the old turn finds no buffer to hold it, and
        // its end closes nothing.
        await fixture.presenter.presentAssistantContent("late words")
        await fixture.presenter.presentFinalResponse(
            DirectAgentResponse(text: "late words", stopReason: "stop", modelID: "fixture-live")
        )
        await fixture.presenter.turnWillFinish()
        let text = await fixture.renderer.capturedPlainText()
        #expect(!text.contains("old session words"))
        #expect(!text.contains("late words"))
    }

    // MARK: Reading aloud

    @Test("the commentary of a live voice turn is not offered to voice mode")
    func voiceTurnCommentaryIsNotOffered() async throws {
        let fixture = try Fixture(renderer: makeRenderer(standardErrorIsTerminal: false))
        defer { fixture.cleanUp() }
        let queue = TerminalChatEventQueue()
        fixture.terminal.voiceController = FakeVoiceController()
        fixture.terminal.voiceEventQueue = queue
        let call = exampleReadFileCall(id: "voice-read")

        await fixture.presenter.turnWillStart(await fixture.voiceRequest("Read my note"))
        await fixture.presenter.presentAssistantContent("I'll read it.")
        await fixture.presenter.presentToolCallStarted(call)
        await fixture.presenter.presentToolCallCompleted(call, result: result)
        await fixture.presenter.presentToolCallSettled(call, result: result)
        await fixture.presenter.presentAssistantContent("The note is ready.")
        await fixture.finishVoiceTurn(answer: "The note is ready.")

        // The comment is on screen, but nothing reached the voice FIFO.
        let text = await fixture.renderer.capturedPlainText()
        #expect(text.contains("I'll read it."))
        #expect(queue.bufferedEventCount == 0)
    }

    @Test("the commentary of a turn of the terminal is still offered to voice mode")
    func ownTurnCommentaryIsStillOffered() async throws {
        let fixture = try Fixture(renderer: makeRenderer(standardErrorIsTerminal: false))
        defer { fixture.cleanUp() }
        let queue = TerminalChatEventQueue()
        fixture.terminal.voiceController = FakeVoiceController()
        fixture.terminal.voiceEventQueue = queue
        fixture.terminal.activeAssistantOutput = TerminalAssistantResponseBuffer()
        let call = exampleReadFileCall(id: "own-read")

        await fixture.presenter.presentAssistantContent("I'll read it.")
        await fixture.presenter.presentToolCallStarted(call)

        #expect(queue.bufferedEventCount == 1)
        var events = queue.events.makeAsyncIterator()
        let event = try #require(await events.next())
        guard case let .voiceCommentary(text, _, _) = event else {
            Issue.record("expected a voice commentary event")
            return
        }
        #expect(text == "I'll read it.")
    }

    // MARK: Through the controller

    @Test("the live voice conversation of the controller is rendered as a chat turn")
    func controllerConversationIsRenderedAsAChatTurn() async throws {
        let renderer = makeRenderer(standardErrorIsTerminal: false)
        let call = exampleReadFileCall(id: "voice-read")
        let result = result
        try await withHarness { harness in
            let fixture = try Fixture(renderer: renderer)
            defer { fixture.cleanUp() }
            // The controller of the tests presents on the terminal's presenter
            // as the slot's controller does.
            let controller = ChatSessionController(
                sessionID: harness.sessionID,
                managementRuntime: harness.runtime,
                environment: harness.controller.environment,
                workingDirectory: harness.workspace,
                presenter: fixture.presenter,
                host: harness.host,
                authorizer: harness.authorizer
            )
            let link = RealtimeVoiceLink(
                providerDisplayName: "Fixture", modelDisplayName: "fixture-live",
                sendAudio: { _ in }, endAudioStream: {}
            )
            await harness.runtime.setNextRealtimeVoiceLink(link)
            #expect(try await controller.attachRealtimeVoice() === link)

            link.yieldConversation(.userTranscript("Read my note"))
            link.yieldConversation(.assistantTranscript("I'll read it."))
            link.yieldConversation(.toolStarted(call))
            link.yieldConversation(.responseEnded(toolsPending: true))
            link.yieldConversation(.toolCompleted(call, result))
            link.yieldConversation(.assistantTranscript("The note is ready."))
            link.yieldConversation(.responseEnded(toolsPending: false))

            let deadline = ContinuousClock.now + .seconds(5)
            while await !renderer.capturedPlainText().contains("The note is ready.")
                || fixture.presenter.liveVoiceTurn != nil {
                try #require(ContinuousClock.now < deadline, "Timed out waiting for the voice turn")
                try await Task.sleep(for: .milliseconds(5))
            }
            let raw = await renderer.capturedText()
            let text = await renderer.capturedPlainText()
            #expect(raw.contains("\(TerminalStyle.Prompt.background)> Read my note"))
            #expect(text.contains("I'll read it."))
            #expect(text.contains("Example.swift"))
            #expect(!text.contains("Done."))
            #expect(text.components(separatedBy: "The note is ready.").count == 2)
            #expect(fixture.terminal.activeAssistantOutput == nil)
            #expect(fixture.presenter.liveVoiceTurn == nil)
            let state = await fixture.terminal.statusBar.state
            #expect(!state.isProcessing)
            await link.close()
        }
    }

    // MARK: Turns that move onto the terminal

    @Test("a live voice turn that moves onto the terminal does not generate")
    func movedVoiceTurnDoesNotGenerate() async throws {
        let fixture = try Fixture(renderer: makeRenderer(standardErrorIsTerminal: false))
        defer { fixture.cleanUp() }

        await fixture.presenter.turnDidMoveToChannel(ChatMovedTurn(
            request: await fixture.voiceRequest("Read my note"),
            liveAssistantText: "Already seen",
            liveThought: ""
        ))
        await fixture.presenter.presentAssistantContent("and the rest")
        await fixture.finishVoiceTurn(answer: "and the rest")

        #expect(fixture.terminal.activeAssistantOutput == nil)
        let state = await fixture.terminal.statusBar.state
        #expect(!state.isProcessing)
        #expect(!state.shouldReplaceMetricsOnNextUpdate)
        // Only what streams after the move: the catch-up wrote the rest.
        let text = await fixture.renderer.capturedPlainText()
        #expect(text.contains("and the rest"))
        #expect(!text.contains("Already seen"))
        #expect(fixture.presenter.liveVoiceTurn == nil)
    }

    @Test("a typed turn that moves onto the terminal still generates there")
    func movedTypedTurnStillGenerates() async throws {
        let fixture = try Fixture(renderer: makeRenderer(standardErrorIsTerminal: false))
        defer { fixture.cleanUp() }

        await fixture.presenter.turnWillStart(await fixture.voiceRequest("Voice"))
        await fixture.presenter.turnDidMoveToChannel(ChatMovedTurn(
            request: await fixture.typedRequest(),
            liveAssistantText: "",
            liveThought: ""
        ))

        #expect(fixture.presenter.liveVoiceTurn == nil)
        #expect(fixture.terminal.activeAssistantOutput != nil)
        let state = await fixture.terminal.statusBar.state
        #expect(state.isProcessing)
    }
}

// MARK: - Fixture

extension TerminalChatLiveVoiceRenderingTests {
    /// A terminal over a capture-only renderer, and the presenter the slot
    /// hands the controller's calls to.
    @ChatSessionActor
    private struct Fixture {
        let terminal: TerminalChat
        let renderer: TerminalChatRenderCoordinator
        private let root: URL

        var presenter: TerminalChatSessionPresenter { terminal.chatSessionPresenter }

        init(renderer: TerminalChatRenderCoordinator) throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("TerminalChatLiveVoiceRendering-\(UUID().uuidString)", isDirectory: true)
            let workingDirectory = root.appendingPathComponent("project", isDirectory: true)
            try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
            let configuration = try AgentConfiguration(
                hostedModelID: "remote-community/test",
                availableAgents: AgentProfileStore.defaultProfiles(),
                workingDirectory: workingDirectory
            )
            self.renderer = renderer
            terminal = TerminalChat(
                configuration: configuration,
                stdinIsTerminal: false,
                sessionRunner: AgentCoreSessionRunner(taskGraphStore: nil),
                telegramTransportFactory: nil,
                renderCoordinator: renderer
            )
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: root)
        }

        func typedRequest() async -> ChatTurnRequest {
            ChatTurnRequest(
                prompt: "typed",
                sessionConfiguration: await terminal.turnSessionConfiguration(for: .normal)
            )
        }

        func voiceRequest(_ transcript: String) async -> ChatTurnRequest {
            ChatTurnRequest(
                prompt: transcript,
                sessionConfiguration: await terminal.turnSessionConfiguration(for: .normal),
                isLiveVoice: true
            )
        }

        /// The close of a voice turn, in the order the controller presents it.
        func finishVoiceTurn(answer: String) async {
            await presenter.presentTurnEnded(.completed)
            await presenter.modelTurnDidReturn()
            await presenter.presentFinalResponse(
                DirectAgentResponse(text: answer, stopReason: "stop", modelID: "fixture-live")
            )
            await presenter.turnWillFinish()
        }
    }

    /// A voice controller that records nothing: it only makes voice mode
    /// available, so a comment offered to it would reach the FIFO.
    private actor FakeVoiceController: VoiceModeController {
        nonisolated let languageCode = "en"
        private(set) var isActive = true
        private(set) var isPaused = false
        private(set) var isSpeaking = false

        func start() async {}
        func stop() async {}
        func speak(_ text: String, rendering: VoiceModeSpeechRendering) async -> Bool { false }
        func interruptPlayback() async {}

        @discardableResult
        func setPaused(_ paused: Bool) async -> Bool {
            guard paused != isPaused else { return false }
            isPaused = paused
            return true
        }

        func setAwaitingShortAnswer(_ awaiting: Bool) async {}
        func discardDictation(through id: UInt64) async {}
    }
}
