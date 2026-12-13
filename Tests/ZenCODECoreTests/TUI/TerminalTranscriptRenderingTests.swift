//
//  TerminalTranscriptRenderingTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 13/12/26.
//

import Foundation
import Testing
import ZenCODERuntime
@testable import ZenCODECore

/// The blocks of a transcript render the same in the main chat
/// (``TerminalChatRenderCoordinator``) and in the `/subagent` detail
/// (``TerminalChat/renderSubAgentTranscriptRows(_:toolDurations:width:standardErrorIsTerminal:)``),
/// through ``TerminalTranscriptRendering`` and ``TerminalTranscriptTextBlock``.
@Suite
struct TerminalTranscriptRenderingTests {
    private static let width = 60

    private static func detailRows(
        _ kinds: [ChatTurnEntry.Kind],
        width: Int = width,
        isTerminal: Bool = false
    ) -> [String] {
        TerminalChat.renderSubAgentTranscriptRows(
            kinds,
            width: width,
            standardErrorIsTerminal: isTerminal
        )
    }

    /// A main chat on a terminal as wide as the detail, writing nowhere and
    /// capturing what it writes, at once.
    private static func mainChat() -> TerminalChatRenderCoordinator {
        TerminalChatRenderCoordinator(
            stdinIsTerminal: false,
            standardOutput: nil,
            standardError: nil,
            standardOutputIsTerminal: true,
            standardErrorIsTerminal: true,
            cursorTopology: .separate,
            capturesWrites: true,
            streamingFlushDelay: nil,
            columnWidthProvider: { width }
        )
    }

    private static func written(
        by coordinator: TerminalChatRenderCoordinator,
        to channel: TerminalChatRenderCoordinator.OutputChannel
    ) async -> String {
        await coordinator.capturedWriteEvents()
            .filter { $0.channel == channel }
            .map(\.text)
            .joined()
            .trimmingCharacters(in: .newlines)
    }

    @Test
    func subAgentResponseOpensWithTheMarkOfTheMainChat() {
        #expect(Self.detailRows([.assistantText("Done.")]) == ["💬 Done."])
        #expect(Self.detailRows([.assistantText("\n\nDone.\n")]) == ["💬 Done."])
    }

    @Test
    func subAgentResponseRendersAsTheMainChatReplaysIt() async {
        let markdown = "The **build** passes and `swift test` is green."
        let coordinator = Self.mainChat()
        // A restored response reaches the main chat as a single delta.
        await coordinator.writeAssistantContent(markdown)
        await coordinator.finishAssistantContentFormatting()
        let mainChat = await Self.written(by: coordinator, to: .standardOutput)

        let detail = Self.detailRows([.assistantText(markdown)], isTerminal: true)

        #expect(detail.joined(separator: "\n") == mainChat)
        #expect(TerminalANSIText.stripANSI(mainChat).hasPrefix("💬 The build passes"))
    }

    @Test
    func subAgentReasoningRendersAsTheMainChatReplaysIt() async {
        let reasoning = "Checking the **tests** first."
        let coordinator = Self.mainChat()
        await coordinator.writeThought(reasoning)
        await coordinator.finishThoughtOutput()
        let mainChat = await Self.written(by: coordinator, to: .standardError)

        let detail = Self.detailRows([.thought(reasoning)], isTerminal: true)

        #expect(detail.first == TerminalTranscriptRendering.styledThinkingTitle)
        #expect(detail.joined(separator: "\n") == mainChat)
    }

    @Test
    func reasoningWithoutVisibleTextHasNoRowsInEitherSurface() async {
        let coordinator = Self.mainChat()
        await coordinator.writeThought("  \n ")
        await coordinator.finishThoughtOutput()

        #expect(await Self.written(by: coordinator, to: .standardError).isEmpty)
        #expect(Self.detailRows([.thought("  \n ")]).isEmpty)
        #expect(Self.detailRows([.assistantText(" \n")]).isEmpty)
    }

    @Test
    func subAgentPromptsUseTheBandAndTheTurnRuleOfTheMainChat() async {
        let rows = Self.detailRows(
            [
                .userPrompt(text: "first", attachments: [], origin: .local),
                .assistantText("ok"),
                .userPrompt(text: "second\nline", attachments: [], origin: .local),
            ],
            width: 12
        )
        #expect(rows == [
            "> first",
            "",
            "💬 ok",
            "",
            String(repeating: "─", count: 12),
            "> second",
            "  line",
        ])

        let coordinator = Self.mainChat()
        await coordinator.writeSubmittedPrompt("first")
        let band = TerminalTranscriptRendering.promptBandRow("> first", fill: "\u{1B}[K")
        #expect(await Self.written(by: coordinator, to: .standardError) == band)
    }

    @Test
    func everyResponseGetsExactlyOneMark() {
        var block = TerminalTranscriptTextBlock(.assistant, isTerminal: false, surface: .scrollback)
        block.isStreaming = true
        #expect(block.render(block.normalized("Hello")) == "💬 Hello")
        #expect(block.render(block.normalized(" world")) == " world")
        #expect(block.finish() == "")
        #expect(block.finish() == nil)

        block.isStreaming = true
        #expect(block.render(block.normalized("Next")) == "💬 Next")
    }

    @Test
    func aBoldSpanGluedToASentenceIsLeftWhereTheModelWroteIt() {
        let rendered = TerminalTranscriptTextBlock.rendered(
            "Done.**Next** step",
            kind: .assistant,
            isTerminal: false,
            surface: .scrollback
        )

        #expect(!rendered.contains("\n**Next**"))
        #expect(rendered.contains("Done.**Next** step"))
    }

    @Test
    func aPanelCarriesOnlyTheRenderersStyling() {
        let rows = Self.detailRows(
            [.assistantText("See [docs](https://example.com) \u{1B}[2Jnow\u{07}.")],
            isTerminal: true
        )
        let text = rows.joined(separator: "\n")

        #expect(!text.contains("\u{1B}]"))
        #expect(!text.contains("\u{1B}[2J"))
        #expect(!text.contains("\u{07}"))
        #expect(TerminalANSIText.stripANSI(text).hasPrefix("💬 See docs"))
    }
}
