//
//  TerminalStreamedAssistantResponseTests.swift
//  ZenCODECoreTests
//
//  The answer of a turn of the terminal shows while it is generated, as the
//  thinking does: each delta is written at once, each block trimmed as the
//  final answer was. The end of the turn does not write it again: it writes
//  `Done.` when the last block is empty, and the response's text when nothing
//  streamed. The voice still reads each commentary block whole.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@ChatSessionActor
@Suite("Terminal streamed assistant response")
struct TerminalStreamedAssistantResponseTests: RenderCoordinatorTestSupport {
    private typealias Fixture = TerminalChatLiveVoiceRenderingTests.Fixture

    private let result = DirectAgentToolResult(output: "contents", summary: "read note")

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

    /// Two captured terminals with a cursor each: standard output holds the
    /// assistant bubbles alone, exactly as they are drawn.
    private func makeTerminalRenderer() -> TerminalChatRenderCoordinator {
        makeRenderer(
            standardErrorIsTerminal: true,
            standardOutputIsTerminal: true,
            cursorTopology: .separate
        )
    }

    /// Opens a turn of the terminal, with the streamed buffer it writes to.
    private func beginTypedTurn(in fixture: Fixture) async {
        fixture.terminal.activeAssistantOutput = TerminalAssistantResponseBuffer(presentation: .streamed)
        await fixture.presenter.turnWillStart(await fixture.typedRequest())
    }

    /// Ends the turn with `responseText` as the runtime's response, as the
    /// input loop does: the result is read from the turn's buffer, then
    /// presented.
    private func finishTurn(
        in fixture: Fixture,
        responseText: String,
        completedPlan: TerminalSessionPlan? = nil
    ) async {
        let response = DirectAgentResponse(text: responseText, stopReason: "stop", modelID: "fixture-model")
        let result = await fixture.terminal.generationResult(for: ChatTurnEnding(
            outcome: .completed(response),
            automaticallyCompletedPlan: completedPlan
        ))
        await fixture.terminal.finishPromptResult(result)
    }

    private func standardOutput(of fixture: Fixture) async -> String {
        await fixture.renderer.capturedPlainText(on: .standardOutput)
    }

    // MARK: Streaming

    @Test("the answer shows while it streams, before the turn ends")
    func answerShowsWhileItStreams() async throws {
        let fixture = try Fixture(renderer: makeTerminalRenderer())
        defer { fixture.cleanUp() }
        await beginTypedTurn(in: fixture)

        await fixture.presenter.presentAssistantContent("\n\nThe answer ")
        await fixture.renderer.flushChatOutput()
        #expect(await standardOutput(of: fixture) == "💬 The answer")

        await fixture.presenter.presentAssistantContent("is ready.\n\n")
        await fixture.renderer.flushChatOutput()
        // No blank line before the bubble, and its trailing newlines are
        // withheld.
        #expect(await standardOutput(of: fixture) == "💬 The answer is ready.")
    }

    @Test(
        "an answer that streamed shows as the final answer written whole did",
        arguments: [
            ["\n\nThe answer ", "is ready.\n\n"],
            ["Here is ", "**the** plan:\n\n", "- one\n", "- two\n", "\nDone soon.  \n"],
        ]
    )
    func streamedAnswerMatchesTheWholeAnswer(chunks: [String]) async throws {
        let streamed = try Fixture(renderer: makeTerminalRenderer())
        defer { streamed.cleanUp() }
        let whole = try Fixture(renderer: makeTerminalRenderer())
        defer { whole.cleanUp() }

        await beginTypedTurn(in: streamed)
        for chunk in chunks {
            await streamed.presenter.presentAssistantContent(chunk)
        }
        await finishTurn(in: streamed, responseText: chunks.joined())
        // The same answer, written whole at the end of the turn: nothing of
        // it streamed.
        await beginTypedTurn(in: whole)
        await finishTurn(in: whole, responseText: chunks.joined())

        let streamedText = await standardOutput(of: streamed)
        #expect(streamedText == (await standardOutput(of: whole)))
        #expect(streamedText.hasPrefix("💬 "))
        #expect(streamedText.components(separatedBy: "💬 ").count == 2)
        #expect(!streamedText.contains("Done."))
    }

    // MARK: End of the turn

    @Test("the end of the turn writes Done. when the last block is empty")
    func turnEndingOnAToolWritesDone() async throws {
        let fixture = try Fixture(renderer: makeTerminalRenderer())
        defer { fixture.cleanUp() }
        let call = exampleReadFileCall(id: "own-read")
        await beginTypedTurn(in: fixture)

        await fixture.presenter.presentAssistantContent("I'll read it.\n")
        await fixture.presenter.presentToolCallStarted(call)
        await fixture.presenter.presentToolCallCompleted(call, result: result)
        await fixture.presenter.presentToolCallSettled(call, result: result)
        // The response's text is not the answer: content streamed in the turn.
        await finishTurn(in: fixture, responseText: "I'll read it.")

        let text = await fixture.renderer.capturedPlainText()
        #expect(text.components(separatedBy: "I'll read it.").count == 2)
        #expect(text.components(separatedBy: "Done.").count == 2)
        let comment = try #require(text.range(of: "I'll read it."))
        let card = try #require(text.range(of: "Example.swift"))
        let done = try #require(text.range(of: "Done."))
        #expect(comment.upperBound <= card.lowerBound)
        #expect(card.upperBound <= done.lowerBound)
    }

    @Test(
        "the end of a turn that streamed nothing writes the response's text, or Done.",
        arguments: [("  The whole answer.\n", "The whole answer."), (" \n", "Done.")]
    )
    func turnWithoutContentWritesTheResponse(responseText: String, expected: String) async throws {
        let fixture = try Fixture(renderer: makeTerminalRenderer())
        defer { fixture.cleanUp() }
        await beginTypedTurn(in: fixture)

        await finishTurn(in: fixture, responseText: responseText)

        let text = await standardOutput(of: fixture)
        #expect(text.hasPrefix("💬 \(expected)\n"))
        #expect(text.components(separatedBy: expected).count == 2)
    }

    @Test("the table of a completed plan follows an answer that streamed")
    func completedPlanTableFollowsTheStreamedAnswer() async throws {
        let fixture = try Fixture(renderer: makeTerminalRenderer())
        defer { fixture.cleanUp() }
        await beginTypedTurn(in: fixture)

        await fixture.presenter.presentAssistantContent("All points are done.")
        await finishTurn(
            in: fixture,
            responseText: "All points are done.",
            completedPlan: Self.completedPlan
        )

        let text = await standardOutput(of: fixture)
        #expect(text.components(separatedBy: "All points are done.").count == 2)
        #expect(text.components(separatedBy: "Plan status").count == 2)
        let answer = try #require(text.range(of: "All points are done."))
        let table = try #require(text.range(of: "Plan status"))
        #expect(answer.upperBound <= table.lowerBound)
        #expect(!text.contains("Done.\n"))
    }

    // MARK: Voice mode

    @Test("the commentary offered to voice mode is the whole block, shown once")
    func commentaryOfferedToVoiceIsTheWholeBlock() async throws {
        let fixture = try Fixture(renderer: makeTerminalRenderer())
        defer { fixture.cleanUp() }
        let queue = TerminalChatEventQueue()
        fixture.terminal.voiceController = TerminalChatLiveVoiceRenderingTests.FakeVoiceController()
        fixture.terminal.voiceEventQueue = queue
        let call = exampleReadFileCall(id: "own-read")
        await beginTypedTurn(in: fixture)

        await fixture.presenter.presentAssistantContent("\nI'll ")
        await fixture.presenter.presentAssistantContent("read it.\n")
        await fixture.presenter.presentToolCallStarted(call)

        #expect(queue.bufferedEventCount == 1)
        var events = queue.events.makeAsyncIterator()
        let event = try #require(await events.next())
        guard case let .voiceCommentary(text, _, _) = event else {
            Issue.record("expected a voice commentary event")
            return
        }
        #expect(text == "\nI'll read it.\n")
        let output = await standardOutput(of: fixture)
        #expect(output.hasPrefix("💬 I'll read it.\n"))
        #expect(output.components(separatedBy: "I'll read it.").count == 2)
    }

    // MARK: Turns that move onto the terminal

    @Test("a turn adopted from Telegram streams what follows the move, and does not write it again")
    func adoptedTurnStreamsWhatFollowsTheMove() async throws {
        let fixture = try Fixture(renderer: makeTerminalRenderer())
        defer { fixture.cleanUp() }

        await fixture.presenter.turnDidMoveToChannel(ChatMovedTurn(
            request: await fixture.typedRequest(),
            liveAssistantText: "Already seen",
            liveThought: ""
        ))
        await fixture.presenter.presentAssistantContent(" and the rest.")
        await fixture.renderer.flushChatOutput()
        #expect(await standardOutput(of: fixture) == "💬 and the rest.")

        await finishTurn(in: fixture, responseText: "Already seen and the rest.")

        let text = await standardOutput(of: fixture)
        #expect(!text.contains("Already seen"))
        #expect(text.components(separatedBy: "and the rest.").count == 2)
        #expect(!text.contains("Done."))
    }

    @Test("a turn adopted from Telegram with nothing streamed after the move writes Done.")
    func adoptedTurnWithoutContentWritesDone() async throws {
        let fixture = try Fixture(renderer: makeTerminalRenderer())
        defer { fixture.cleanUp() }

        await fixture.presenter.turnDidMoveToChannel(ChatMovedTurn(
            request: await fixture.typedRequest(),
            liveAssistantText: "Already seen",
            liveThought: ""
        ))
        await finishTurn(in: fixture, responseText: "Already seen")

        let text = await standardOutput(of: fixture)
        #expect(!text.contains("Already seen"))
        #expect(text.hasPrefix("💬 Done.\n"))
    }

    @Test("the slot passing to Telegram closes the streamed block, and the catch-up repeats it as a block of its own")
    func handoverClosesTheStreamedBlock() async throws {
        let fixture = try Fixture(renderer: makeTerminalRenderer())
        defer { fixture.cleanUp() }
        await beginTypedTurn(in: fixture)
        await fixture.presenter.presentAssistantContent("Part one, ")

        // `/telegram on` while the block streams.
        await fixture.terminal.presentTelegramDriving()
        #expect(await standardOutput(of: fixture) == "💬 Part one,\n")

        // Telegram streamed the rest of the block. `/telegram off` moves the
        // turn back, then renders the catch-up with the whole block.
        await fixture.presenter.turnDidMoveToChannel(ChatMovedTurn(
            request: await fixture.typedRequest(),
            liveAssistantText: "Part one, part two",
            liveThought: ""
        ))
        await fixture.terminal.renderTelegramCatchUp(ChatTelegramCatchUp(
            sessionID: fixture.terminal.sessionID,
            entries: [],
            liveAssistantText: "Part one, part two",
            incarnationChanged: false,
            omittedOlderEntries: false
        ))
        await fixture.presenter.presentAssistantContent(" and three.")
        await finishTurn(in: fixture, responseText: "Part one, part two and three.")

        let output = await standardOutput(of: fixture)
        #expect(output.hasPrefix("💬 Part one,\n💬 Part one, part two\n💬 and three.\n"))
        #expect(!output.contains("Done."))
        let text = await fixture.renderer.capturedPlainText()
        let streamed = try #require(text.range(of: "Part one,\n"))
        let status = try #require(text.range(of: "Session driven from Telegram."))
        let title = try #require(text.range(of: "Catch-up from Telegram:"))
        let recap = try #require(text.range(of: "Part one, part two"))
        #expect(streamed.upperBound <= status.lowerBound)
        #expect(status.upperBound <= title.lowerBound)
        #expect(title.upperBound <= recap.lowerBound)
    }
}
