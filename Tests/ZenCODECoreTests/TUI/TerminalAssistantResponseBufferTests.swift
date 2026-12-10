//
//  TerminalAssistantResponseBufferTests.swift
//  ZenCODECoreTests
//
//  The assistant blocks of a turn as the terminal presents them: a streamed
//  block hands each delta back to be written at once, refined so that the
//  screen shows the trim of the block's text; a held block (a live voice
//  turn's) is written whole when it closes. Either way the whole text is kept
//  for voice mode, and the last block is the turn's answer.
//

import Foundation
import Testing
@testable import ZenCODECore

@Suite("Terminal assistant response buffer")
struct TerminalAssistantResponseBufferTests {
    /// Appends `chunks` to `buffer` and returns all it handed back to write.
    private func written(_ chunks: [String], to buffer: TerminalAssistantResponseBuffer) async -> String {
        var text = ""
        for chunk in chunks {
            text += await buffer.append(chunk)
        }
        return text
    }

    // MARK: Streamed blocks

    @Test("a streamed block drops its leading whitespace")
    func leadingWhitespaceIsDropped() async {
        let buffer = TerminalAssistantResponseBuffer(presentation: .streamed)

        #expect(await buffer.append("\n\n ") == "")
        #expect(await buffer.append("\t Hello") == "Hello")
    }

    @Test("a streamed block withholds its trailing whitespace until more text follows")
    func trailingWhitespaceIsWithheld() async {
        let buffer = TerminalAssistantResponseBuffer(presentation: .streamed)

        #expect(await buffer.append("Hello \n") == "Hello")
        #expect(await buffer.append("\n") == "")
        #expect(await buffer.append("world.\n\n") == " \n\nworld.")
        // Where the block ends, the whitespace still withheld is dropped:
        // nothing of it is left to write.
        let block = await buffer.closeBlock()
        #expect(block.unwrittenText == "")
        // Voice mode reads the whole block, as it streamed.
        #expect(block.text == "Hello \n\nworld.\n\n")
    }

    @Test(
        "what a streamed block writes is the trim of its text",
        arguments: [
            ["The answer."],
            ["\n\n", "  The ", "answer", ".  \n", "\n"],
            ["Line one\r", "\nLine two\r\n", "\r\n"],
            ["```swift\n", "let x = 1\n", "```\n\n"],
            ["Hard  \n", "break"],
            [" ", "\n", "\t"],
            [],
        ]
    )
    func writtenTextIsTheTrimmedBlock(chunks: [String]) async {
        let buffer = TerminalAssistantResponseBuffer(presentation: .streamed)

        let text = await written(chunks, to: buffer)

        #expect(text == chunks.joined().trimmingCharacters(in: .whitespacesAndNewlines))
    }

    @Test("each streamed block is trimmed on its own")
    func eachBlockIsTrimmedOnItsOwn() async {
        let buffer = TerminalAssistantResponseBuffer(presentation: .streamed)

        #expect(await buffer.append("I'll read it.\n\n") == "I'll read it.")
        _ = await buffer.closeBlock()
        #expect(await buffer.append("\n\nThe note is ready.") == "The note is ready.")
    }

    // MARK: Held blocks

    @Test("a held block writes nothing until it closes, then all of it")
    func heldBlockIsWrittenWhole() async {
        let buffer = TerminalAssistantResponseBuffer(presentation: .held)

        #expect(await buffer.append("\nI'll read it. ") == "")
        let block = await buffer.closeBlock()
        #expect(block.text == "\nI'll read it. ")
        #expect(block.unwrittenText == "\nI'll read it. ")
    }

    // MARK: Final answer

    @Test("without content the final answer is the fallback, not presented")
    func fallbackWithoutContent() async {
        let buffer = TerminalAssistantResponseBuffer(presentation: .streamed)

        let answer = await buffer.finalAnswer(fallback: "Whole answer")

        #expect(answer.text == "Whole answer")
        #expect(!answer.isPresented)
    }

    @Test("a last block that streamed text is the final answer, already presented")
    func streamedLastBlockIsPresented() async {
        let buffer = TerminalAssistantResponseBuffer(presentation: .streamed)
        _ = await buffer.append("I'll read it.")
        _ = await buffer.closeBlock()
        _ = await buffer.append("The note ")
        _ = await buffer.append("is ready.\n")

        let answer = await buffer.finalAnswer(fallback: "fallback")

        #expect(answer.text == "The note is ready.\n")
        #expect(answer.isPresented)
    }

    @Test("an empty last block is an empty final answer, not presented", arguments: ["", " \n"])
    func emptyLastBlockIsNotPresented(lastBlock: String) async {
        let buffer = TerminalAssistantResponseBuffer(presentation: .streamed)
        _ = await buffer.append("I'll read it.")
        _ = await buffer.closeBlock()
        _ = await buffer.append(lastBlock)

        let answer = await buffer.finalAnswer(fallback: "fallback")

        #expect(answer.text == lastBlock)
        #expect(!answer.isPresented)
    }

    @Test("a held last block is the final answer, never presented")
    func heldLastBlockIsNotPresented() async {
        let buffer = TerminalAssistantResponseBuffer(presentation: .held)
        _ = await buffer.append("It is sunny.")

        let answer = await buffer.finalAnswer(fallback: "fallback")

        #expect(answer.text == "It is sunny.")
        #expect(!answer.isPresented)
    }

    // MARK: Turns that move onto the terminal

    @Test("after a move only what streams from then on counts, as a new block")
    func moveStartsANewBlock() async {
        let buffer = TerminalAssistantResponseBuffer(presentation: .streamed)
        #expect(await buffer.append("Already seen ") == "Already seen")

        await buffer.discardPresentedContent()

        #expect(await buffer.append(" and the rest") == "and the rest")
        let answer = await buffer.finalAnswer(fallback: "fallback")
        #expect(answer.text == " and the rest")
        #expect(answer.isPresented)
    }

    @Test("a move with nothing streamed after it ends with an empty answer")
    func moveWithoutContentEndsEmpty() async {
        let buffer = TerminalAssistantResponseBuffer(presentation: .streamed)

        await buffer.discardPresentedContent()

        let answer = await buffer.finalAnswer(fallback: "The whole response")
        #expect(answer.text == "")
        #expect(!answer.isPresented)
    }
}
