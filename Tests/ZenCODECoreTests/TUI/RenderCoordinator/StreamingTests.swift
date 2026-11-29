import Foundation
import Testing
import ToolCore
@testable import ZenCODECore

extension TerminalChatRenderCoordinatorTests {

    @Test
    func terminalThinkingShowsAllContentAcrossInterleavingWithoutLosingAssistantContent() async {
        let renderer = makeRenderer(
            standardErrorIsTerminal: true,
            standardOutputIsTerminal: true
        )
        let toolCall = presentedToolCall(
            id: "thought-interleave",
            name: "agent.wait",
            argumentsObject: [:],
            argumentsJSON: "{}"
        )

        await renderer.writeThought("first visible\nfirst hidden\n")
        // Starting a tool completes the first thought stream before the tool
        // owns the terminal rows.
        await renderer.writeToolCallStarted(toolCall)
        await renderer.writeAssistantContent("Assistant answer survives")
        await renderer.finishAssistantContent()
        await renderer.writeThought("second visible\nsecond hidden\n")
        await renderer.finishStreamingOutput()

        let events = await renderer.capturedWriteEvents()
        let stderr = events.plainText(on: .standardError)
        let stdout = events.plainText(on: .standardOutput)

        #expect(stderr.contains("🛠️  agent.wait"))
        #expect(stderr.contains("Agent ⏳"))
        #expect(!stderr.contains("thinking lines omitted"))
        #expect(stderr.contains("first hidden"))
        #expect(stderr.contains("second hidden"))
        #expect(stdout.contains("Assistant answer survives"))
    }

    @Test
    func scheduledFlushKeepsAQuietStreamResponsive() async {
        let renderer = makeRenderer(
            standardErrorIsTerminal: false,
            streamingFlushDelay: .milliseconds(5)
        )

        await renderer.writeThought("Planning")
        await renderer.waitForScheduledStreamingFlush()

        let events = await renderer.capturedWriteEvents()
        #expect(!events.isEmpty)
        #expect(events.renderedText().contains("Planning"))

        await renderer.finishStreamingOutput()
    }

    @Test
    func leadingEdgeFlushPreservesCrossChannelWriteEventOrder() async {
        let clock = StreamingClock()
        let renderer = makeRenderer(
            standardErrorIsTerminal: false,
            streamingFlushDelay: .seconds(5),
            streamingNow: { clock.now }
        )

        // Thought on stderr: the thinking title is the very first chunk of a
        // burst and is leading-edge flushed immediately so the user sees it
        // without waiting for the trailing-edge timer.
        await renderer.writeThought("Planning")
        let afterThought = await renderer.capturedWriteEvents()
        #expect(afterThought.allSatisfy { $0.channel == .standardError })
        #expect(afterThought.renderedText().contains("🤔"))

        // Cross-channel switch to assistant on stdout. writeAssistantContent
        // first finishes the pending thought (flushing the coalesced body and
        // trailing newlines to stderr), then buffers the assistant chunk.
        // The large flush delay guarantees the real timer cannot fire during
        // the assertions below.
        clock.advance(by: .milliseconds(1))
        await renderer.writeAssistantContent("Answer")
        let afterSwitch = await renderer.capturedWriteEvents()

        // The thought body was flushed to stderr by the finish.
        #expect(afterSwitch.renderedText(on: .standardError).contains("Planning"))
        // The assistant chunk on stdout is still coalesced behind the timer
        // (not yet flushed) because the thought-finish reset the idle window.
        #expect(afterSwitch.filter { $0.channel == .standardOutput }.isEmpty)

        // Flush the coalesced assistant remainder and cancel the timer.
        await renderer.finishStreamingOutput()
        let events = await renderer.capturedWriteEvents()

        // Sequence numbers are strictly monotonic across both channels.
        #expect(events.map(\.sequence) == Array(0..<UInt64(events.count)))

        // Every stderr (thought) event precedes every stdout (assistant) event.
        if let lastStderr = events.lastIndex(where: { $0.channel == .standardError }),
           let firstStdout = events.firstIndex(where: { $0.channel == .standardOutput }) {
            #expect(lastStderr < firstStdout)
        }

        // The assistant content is present on stdout after the flush.
        #expect(events.renderedText(on: .standardOutput).contains("Answer"))
    }

    @Test
    func thoughtAndAssistantDeltasShareOneOrderedStreamingState() async {
        let renderer = makeRenderer(standardErrorIsTerminal: false)

        await renderer.writeThought("Planning")
        await renderer.writeThought(" safely")
        await renderer.writeAssistantContent("Answer")
        await renderer.finishStreamingOutput()

        let events = await renderer.capturedWriteEvents()
        let combined = events.renderedText()

        #expect(combined.components(separatedBy: "🤔 thinking…").count == 2)
        #expect(combined.contains("Planning safely"))
        #expect(combined.contains("Answer"))
        #expect(!combined.contains("\n\n\n"))
        if let thought = combined.firstRange(of: "Planning safely")?.lowerBound,
           let answer = combined.firstRange(of: "Answer")?.lowerBound {
            #expect(thought < answer)
        }
    }

    @Test
    func separateTerminalTopologyClosesAssistantOutputUsingStdoutCursor() async {
        let renderer = makeRenderer(
            standardErrorIsTerminal: true,
            standardOutputIsTerminal: true,
            cursorTopology: .separate
        )

        await renderer.writeAssistantContent("Answer")
        // stderr ends a row on its own terminal, not on stdout's terminal.
        await renderer.writeError("\n")
        await renderer.finishAssistantContent()

        let stdout = await renderer.capturedText(on: .standardOutput)
        #expect(TerminalANSIText.stripANSI(stdout) == "💬 Answer\n")
    }
}
