//
//  ThinkingMarkdownStreamingTests.swift
//  ZenCODE
//

import Testing
import ZenCODERuntime
@testable import ZenCODECore

struct ThinkingMarkdownStreamingTests {
    @Test
    func reasoningIsVisibleWhileEachSummaryIsStillGrowing() async {
        let chat = TerminalChatRenderCoordinator(
            stdinIsTerminal: false,
            standardOutput: nil,
            standardError: nil,
            standardOutputIsTerminal: true,
            standardErrorIsTerminal: true,
            cursorTopology: .separate,
            capturesWrites: true,
            streamingFlushDelay: nil,
            columnWidthProvider: { 60 }
        )
        func visible() async -> String {
            // Flush only the write coalescer, not the Markdown formatter.
            await chat.flushPendingStreamingWrites()
            let events = await chat.capturedWriteEvents()
            return TerminalANSIText.stripANSI(events.filter { $0.channel == .standardError }.map(\.text).joined())
        }

        let title = TerminalTranscriptRendering.thinkingTitle + "\n"
        await chat.writeThought("**Preparing")
        #expect(await visible() == title + "Preparing")
        await chat.writeThought(" tests**")
        #expect(await visible() == title + "Preparing tests")
        await chat.writeThought("**Checking")
        #expect(await visible() == title + "Preparing tests\nChecking")
        await chat.writeThought(" results**")
        #expect(await visible() == title + "Preparing tests\nChecking results")
        await chat.finishThoughtOutput()
        #expect(await visible() == title + "Preparing tests\nChecking results\n\n")
    }

    @Test
    func splitDelimitersDoNotLeakOrDuplicateATitle() {
        let summaries = "**First step****Second step****Third step**"
        for split in summaries.indices {
            var formatter = TerminalMarkdownStreamFormatter(isEnabled: true, removesUnbalancedStrongMarkers: true)
            let head = formatter.consume(String(summaries[..<split]))
            let rest = formatter.consume(String(summaries[split...]))
            #expect(TerminalANSIText.stripANSI(head + rest) == "First step\nSecond step\nThird step")
            #expect(formatter.finish().isEmpty)
        }
    }

    @Test
    func reasoningCanResumeOrdinaryMarkdownAfterATitle() {
        var formatter = TerminalMarkdownStreamFormatter(isEnabled: true, removesUnbalancedStrongMarkers: true)
        let pieces = ["**Reading", " `*.swift`**", " and *checking* files.\n", "**Next**", "\nDone."]
        var rendered = ""
        for piece in pieces { rendered += formatter.consume(piece) }
        rendered += formatter.finish()
        #expect(TerminalANSIText.stripANSI(rendered) == "Reading *.swift and checking files.\nNext\nDone.")
    }

    @Test
    func titleWithInlineCodeStreamsOnceTheCodeAndTitleAreClosed() {
        var formatter = TerminalMarkdownStreamFormatter(isEnabled: true, removesUnbalancedStrongMarkers: true)
        var live = formatter.consume("**Reading ")
        live += formatter.consume("`**")
        live += formatter.consume("/*.swift`**")
        #expect(TerminalANSIText.stripANSI(live) == "Reading **/*.swift")
        live += formatter.consume("**Next**")
        #expect(TerminalANSIText.stripANSI(live) == "Reading **/*.swift\nNext")
        #expect(formatter.finish().isEmpty)
    }

    @Test
    func titlesWithIdentifiersAndCodeStreamTogether() {
        var formatter = TerminalMarkdownStreamFormatter(isEnabled: true, removesUnbalancedStrongMarkers: true)
        let first = formatter.consume("**Reading file_name")
        let remainder = formatter.consume("****Running `swift test`**")
        #expect(TerminalANSIText.stripANSI(first + remainder) == "Reading file_name\nRunning swift test")
        #expect(formatter.finish().isEmpty)
    }

    @Test(arguments: ["**/*.swift", "**.json", "2 ** 3"])
    func literalAsterisksSurviveSingleCharacterDeltas(_ source: String) {
        var formatter = TerminalMarkdownStreamFormatter(isEnabled: true, removesUnbalancedStrongMarkers: true)
        var rendered = ""
        for character in source { rendered += formatter.consume(String(character)) }
        rendered += formatter.finish()
        #expect(TerminalANSIText.stripANSI(rendered) == source)
    }

    @Test
    func titlesDoNotChangeFencedCodeOrAssistantMarkdown() {
        let glued = "**First****Second**"
        var thought = TerminalMarkdownStreamFormatter(isEnabled: true, removesUnbalancedStrongMarkers: true)
        var code = thought.consume("~~~\n")
        code += thought.consume(glued)
        code += thought.consume("\n~~~\n")
        code += thought.finish()
        #expect(TerminalANSIText.stripANSI(code).contains(glued))

        var assistant = TerminalMarkdownStreamFormatter(isEnabled: true)
        let body = assistant.consume(glued) + assistant.finish()
        #expect(TerminalANSIText.stripANSI(body) == "First****Second")
    }
}
