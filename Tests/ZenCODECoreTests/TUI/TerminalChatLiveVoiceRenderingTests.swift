//
//  TerminalChatLiveVoiceRenderingTests.swift
//  ZenCODECoreTests
//
//  The terminal renders a live voice turn like a chat turn: the transcript of
//  the user as a typed prompt, the speech of the model as an assistant block,
//  the tools as the standard cards. It is not a turn of the terminal: nothing
//  generates, and nothing of it is read aloud a second time. Having no turn
//  result, it writes the plan it completed and its file-change summary through
//  calls of its own, once, in the format of a typed turn (which writes them
//  from its result, and never twice).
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

    /// The first words of the file-change summary of a turn.
    private static let summaryHeader = "🪬 Summary"

    /// The changes of a turn that created `notes.txt`.
    private static let summary = TurnFileChangeSummary(entries: [
        TurnFileChangeSummary.Entry(
            path: "notes.txt", additions: 1, deletions: 0, status: .added,
            isBinary: false, existedBefore: false, beforeDataBase64: nil, patch: nil
        ),
    ])

    /// An approved plan whose only point is completed.
    private static let completedPlan = TerminalSessionPlan(
        id: "plan-done",
        originalGoal: "Write the report",
        consolidatedText: "Write the report.",
        isApproved: true,
        points: [TerminalSessionPlanPoint(
            id: "plan-done-1", text: "Write the report", status: .completed, hasExplicitDependencies: true
        )]
    )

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

    @Test("the reasoning of a live voice turn is written as thinking, before its answer")
    func voiceTurnWritesItsReasoningAsThinking() async throws {
        let fixture = try Fixture(renderer: makeRenderer(standardErrorIsTerminal: false))
        defer { fixture.cleanUp() }

        await fixture.presenter.turnWillStart(await fixture.voiceRequest("What is the weather?"))
        await fixture.presenter.presentThought("Checking the forecast.")
        await fixture.presenter.presentAssistantContent("It is sunny.")
        await fixture.finishVoiceTurn(answer: "It is sunny.")

        let text = await fixture.renderer.capturedPlainText()
        let prompt = try #require(text.range(of: "> What is the weather?"))
        let title = try #require(text.range(of: "thinking…"))
        let thought = try #require(text.range(of: "Checking the forecast."))
        let answer = try #require(text.range(of: "It is sunny."))
        #expect(prompt.upperBound <= title.lowerBound)
        #expect(title.upperBound <= thought.lowerBound)
        #expect(thought.upperBound <= answer.lowerBound)
        #expect(text.components(separatedBy: "Checking the forecast.").count == 2)
        #expect(text.components(separatedBy: "It is sunny.").count == 2)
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
        let own = TerminalAssistantResponseBuffer(presentation: .streamed)
        _ = await own.append("typed block")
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
        #expect(await own.closeBlock().text == "typed block")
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

    @Test("a turn of the terminal still streams through its own buffer")
    func ownTurnStillUsesItsBuffer() async throws {
        let fixture = try Fixture(renderer: makeRenderer(standardErrorIsTerminal: false))
        defer { fixture.cleanUp() }
        let own = TerminalAssistantResponseBuffer(presentation: .streamed)
        fixture.terminal.activeAssistantOutput = own

        await fixture.presenter.turnWillStart(await fixture.typedRequest())
        await fixture.presenter.presentAssistantContent("typed answer")

        #expect(await own.closeBlock().text == "typed answer")
        #expect(fixture.presenter.liveVoiceTurn == nil)
        // Unlike a voice turn's block, it is written as it streams.
        await fixture.renderer.flushChatOutput()
        let text = await fixture.renderer.capturedPlainText()
        #expect(text.contains("typed answer"))
    }

    @Test("a turn of the terminal that starts drops a voice turn left open")
    func ownTurnDropsAStaleVoiceTurn() async throws {
        let fixture = try Fixture(renderer: makeRenderer(standardErrorIsTerminal: false))
        defer { fixture.cleanUp() }
        let own = TerminalAssistantResponseBuffer(presentation: .streamed)

        await fixture.presenter.turnWillStart(await fixture.voiceRequest("Voice"))
        await fixture.presenter.presentAssistantContent("stale voice words")
        fixture.terminal.activeAssistantOutput = own
        await fixture.presenter.turnWillStart(await fixture.typedRequest())
        await fixture.presenter.presentAssistantContent("typed answer")

        #expect(fixture.presenter.liveVoiceTurn == nil)
        #expect(await own.closeBlock().text == "typed answer")
        await fixture.renderer.flushChatOutput()
        let text = await fixture.renderer.capturedPlainText()
        #expect(!text.contains("stale voice words"))
        #expect(text.contains("typed answer"))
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
        fixture.terminal.activeAssistantOutput = TerminalAssistantResponseBuffer(presentation: .streamed)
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

    // MARK: Plan and file changes at the end of the turn

    @Test("a live voice turn writes its file-change summary once, as a typed turn does")
    func voiceTurnWritesItsFileChangeSummaryOnce() async throws {
        let voice = try Fixture(renderer: makeRenderer(standardErrorIsTerminal: false))
        defer { voice.cleanUp() }
        let typed = try Fixture(renderer: makeRenderer(standardErrorIsTerminal: false))
        defer { typed.cleanUp() }

        await voice.presenter.turnWillStart(await voice.voiceRequest("Change the file"))
        await voice.presenter.presentAssistantContent("The file is changed.")
        await voice.finishVoiceTurn(answer: "The file is changed.", summary: Self.summary)
        await typed.finishTypedTurn(answer: "The file is changed.", summary: Self.summary)

        let voiceText = await voice.renderer.capturedPlainText()
        let typedText = await typed.renderer.capturedPlainText()
        #expect(voiceText.components(separatedBy: Self.summaryHeader).count == 2)
        let answer = try #require(voiceText.range(of: "The file is changed."))
        let section = try #require(voiceText.range(of: Self.summaryHeader))
        #expect(answer.upperBound <= section.lowerBound)
        // The same section as the one a typed turn closes with.
        let typedSection = try #require(typedText.range(of: Self.summaryHeader))
        #expect(voiceText[section.lowerBound...] == typedText[typedSection.lowerBound...])
        #expect(voiceText[section.lowerBound...].contains("added notes.txt  +1 -0"))
        #expect(voiceText[section.lowerBound...].contains("Use /undo to revert"))
    }

    @Test("a typed turn writes its file-change summary once: the presenter leaves it to the result")
    func typedTurnWritesItsFileChangeSummaryOnce() async throws {
        let fixture = try Fixture(renderer: makeRenderer(standardErrorIsTerminal: false))
        defer { fixture.cleanUp() }

        await fixture.presenter.turnWillStart(await fixture.typedRequest())
        await fixture.presenter.turnWillFinish()
        // The call the controller makes for every turn writes nothing.
        await fixture.presenter.presentFileChangeSummary(Self.summary)
        #expect(!(await fixture.renderer.capturedPlainText()).contains(Self.summaryHeader))

        await fixture.finishTypedTurn(answer: "Done it.", summary: Self.summary)
        let text = await fixture.renderer.capturedPlainText()
        #expect(text.components(separatedBy: Self.summaryHeader).count == 2)
    }

    @Test("a live voice turn without file changes writes no summary")
    func voiceTurnWithoutChangesWritesNoSummary() async throws {
        let fixture = try Fixture(renderer: makeRenderer(standardErrorIsTerminal: false))
        defer { fixture.cleanUp() }

        await fixture.presenter.turnWillStart(await fixture.voiceRequest("Hello"))
        await fixture.presenter.presentAssistantContent("Hi.")
        await fixture.finishVoiceTurn(answer: "Hi.")

        #expect(!(await fixture.renderer.capturedPlainText()).contains("Summary"))
    }

    @Test("a live voice turn that completes the plan writes the table before the answer, in the format of a typed turn")
    func voiceTurnWritesTheCompletedPlanTable() async throws {
        let voice = try Fixture(renderer: makeRenderer(standardErrorIsTerminal: false))
        defer { voice.cleanUp() }
        let typed = try Fixture(renderer: makeRenderer(standardErrorIsTerminal: false))
        defer { typed.cleanUp() }

        await voice.presenter.turnWillStart(await voice.voiceRequest("Finish the plan"))
        await voice.presenter.presentAssistantContent("All points are done.")
        await voice.finishVoiceTurn(answer: "All points are done.", completedPlan: Self.completedPlan)
        await typed.finishTypedTurn(answer: "All points are done.", completedPlan: Self.completedPlan)

        let voiceText = await voice.renderer.capturedPlainText()
        let typedText = await typed.renderer.capturedPlainText()
        #expect(voiceText.components(separatedBy: "Plan status").count == 2)
        let prompt = try #require(voiceText.range(of: "> Finish the plan"))
        let table = try #require(voiceText.range(of: "Plan status"))
        let answer = try #require(voiceText.range(of: "All points are done."))
        #expect(prompt.upperBound <= table.lowerBound)
        #expect(table.upperBound <= answer.lowerBound)
        #expect(voiceText.contains("Write the report"))
        #expect(voiceText.contains("completed"))
        // The same table as the one a typed turn writes before an answer
        // that did not stream.
        let typedTable = try #require(typedText.range(of: "Plan status"))
        let typedAnswer = try #require(typedText.range(of: "All points are done."))
        #expect(
            voiceText[table.lowerBound..<answer.lowerBound]
                == typedText[typedTable.lowerBound..<typedAnswer.lowerBound]
        )
    }

    @Test("a live voice turn that completes no plan writes no table")
    func voiceTurnWithoutACompletedPlanWritesNoTable() async throws {
        let fixture = try Fixture(renderer: makeRenderer(standardErrorIsTerminal: false))
        defer { fixture.cleanUp() }

        await fixture.presenter.turnWillStart(await fixture.voiceRequest("Hello"))
        await fixture.presenter.presentAssistantContent("Hi.")
        await fixture.finishVoiceTurn(answer: "Hi.")

        #expect(!(await fixture.renderer.capturedPlainText()).contains("Plan status"))
    }

    @Test("the voice turn of the controller that completes the plan and changes a file shows the table and the summary once")
    func controllerVoiceTurnShowsThePlanTableAndTheSummary() async throws {
        let renderer = makeRenderer(standardErrorIsTerminal: false)
        try await withHarness { harness in
            let fixture = try Fixture(renderer: renderer)
            defer { fixture.cleanUp() }
            let controller = ChatSessionController(
                sessionID: harness.sessionID,
                managementRuntime: harness.runtime,
                environment: harness.controller.environment,
                workingDirectory: harness.workspace,
                presenter: fixture.presenter,
                host: harness.host,
                authorizer: harness.authorizer
            )
            controller.stateStore.withLock { state in
                state.commandState.activePlan = TerminalSessionPlan(
                    id: "plan-voice",
                    originalGoal: "Write the notes",
                    consolidatedText: "Write the notes.",
                    isApproved: true,
                    points: [TerminalSessionPlanPoint(
                        id: "plan-voice-1", text: "Write the notes", hasExplicitDependencies: true
                    )]
                )
            }
            let link = RealtimeVoiceLink(
                providerDisplayName: "Fixture", modelDisplayName: "fixture-live",
                sendAudio: { _ in }, endAudioStream: {}
            )
            await harness.runtime.setNextRealtimeVoiceLink(link)
            #expect(try await controller.attachRealtimeVoice() === link)
            let hook = try #require(await harness.runtime.realtimeVoiceToolWillExecute)

            let write = DirectAgentToolCall(
                id: "voice-write", name: "local.write",
                argumentsObject: ["path": "notes.txt", "content": "hello\n"], argumentsJSON: "{}"
            )
            let progress = DirectAgentToolCall(
                id: "voice-todo", name: "todo.write",
                argumentsObject: [
                    "mode": "upsert",
                    "todos": [[
                        "id": "plan-voice-1", "content": "Write the notes",
                        "status": "completed", "dependsOn": [String](),
                    ]],
                ],
                argumentsJSON: "{}"
            )
            link.yieldConversation(.userTranscript("Write the notes"))
            link.yieldConversation(.toolStarted(write))
            await hook(write)
            try Data("hello\n".utf8).write(to: harness.workspace.appendingPathComponent("notes.txt"))
            link.yieldConversation(.toolCompleted(write, DirectAgentToolResult(
                output: "Wrote notes.txt", summary: "Wrote notes.txt",
                fileChanges: [OperationFileChange(path: "notes.txt", oldText: nil, newText: "hello\n")]
            )))
            link.yieldConversation(.toolStarted(progress))
            link.yieldConversation(.toolCompleted(progress, DirectAgentToolResult(output: "updated", summary: "updated")))
            link.yieldConversation(.assistantTranscript("The notes are written."))
            link.yieldConversation(.responseEnded(toolsPending: false))

            let deadline = ContinuousClock.now + .seconds(30)
            while await !renderer.capturedPlainText().contains(Self.summaryHeader) {
                try #require(ContinuousClock.now < deadline, "Timed out waiting for the voice turn summary")
                try await Task.sleep(for: .milliseconds(5))
            }
            let text = await renderer.capturedPlainText()
            #expect(text.components(separatedBy: "Plan status").count == 2)
            #expect(text.components(separatedBy: Self.summaryHeader).count == 2)
            let table = try #require(text.range(of: "Plan status"))
            let answer = try #require(text.range(of: "The notes are written."))
            let section = try #require(text.range(of: Self.summaryHeader))
            #expect(table.upperBound <= answer.lowerBound)
            #expect(answer.upperBound <= section.lowerBound)
            #expect(text[section.lowerBound...].contains("added notes.txt  +1 -0"))
            #expect(fixture.presenter.liveVoiceTurn == nil)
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
        #expect(fixture.terminal.activeAssistantOutput?.presentation == .streamed)
        let state = await fixture.terminal.statusBar.state
        #expect(state.isProcessing)
    }
}

// MARK: - Fixture

extension TerminalChatLiveVoiceRenderingTests {
    /// A terminal over a capture-only renderer, and the presenter the slot
    /// hands the controller's calls to. Shared with
    /// ``TerminalStreamedAssistantResponseTests``.
    @ChatSessionActor
    struct Fixture {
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

        /// The close of a voice turn, in the order the controller presents it:
        /// the plan the turn completed before the final response, and the
        /// file-change summary after the end of the turn, through the call
        /// every turn receives and the one of a voice turn.
        func finishVoiceTurn(
            answer: String,
            completedPlan: TerminalSessionPlan? = nil,
            summary: TurnFileChangeSummary? = nil
        ) async {
            await presenter.presentTurnEnded(.completed)
            await presenter.modelTurnDidReturn()
            if let completedPlan {
                await presenter.presentLiveVoiceCompletedPlan(completedPlan)
            }
            await presenter.presentFinalResponse(
                DirectAgentResponse(text: answer, stopReason: "stop", modelID: "fixture-live")
            )
            await presenter.turnWillFinish()
            if let summary {
                await presenter.presentFileChangeSummary(summary)
                await presenter.presentLiveVoiceFileChangeSummary(summary)
            }
        }

        /// The end of a turn of the terminal that returned `answer` without
        /// streaming it, as the input loop presents it from the turn's
        /// result.
        func finishTypedTurn(
            answer: String,
            completedPlan: TerminalSessionPlan? = nil,
            summary: TurnFileChangeSummary? = nil
        ) async {
            await terminal.finishPromptResult(.success(TerminalChatGenerationSuccess(
                response: DirectAgentResponse(text: answer, stopReason: "stop", modelID: "fixture-model"),
                origin: .local,
                fileChangeSummary: summary,
                automaticallyCompletedPlan: completedPlan,
                finalAssistantContent: answer,
                isFinalAssistantContentPresented: false
            )))
        }
    }

    /// A voice controller that records nothing: it only makes voice mode
    /// available, so a comment offered to it would reach the FIFO.
    actor FakeVoiceController: VoiceModeController {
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
