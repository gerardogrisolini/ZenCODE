//
//  TerminalModelTextSafetyTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 01/01/27.
//
//  The text of a model must not drive the terminal of the main chat.
//

import Foundation
import Markdown
import Testing
@testable import ZenCODECore

@Suite(.timeLimit(.minutes(1)))
struct TerminalModelTextSafetyTests {
    @Test
    func theMainChatCarriesOnlyTheSequencesOfTheRenderer() throws {
        // OSC 52 (clipboard) written as it is and as Markdown entities, in
        // prose, emphasis, a heading, inline code, and a fenced block.
        let raw = "\u{1B}]52;c;QQ==\u{07}"
        let entity = "&#27;]52;c;QQ==&#7;"
        let response = """
        plain \(raw) then *\(entity)* and `\(raw)` 👩\u{200D}💻
        # Title \(entity)

        ```sh
        echo \(raw)
        ```

        """
        for kind in [TerminalTranscriptTextBlock.Kind.assistant, .thought] {
            var block = TerminalTranscriptTextBlock(kind, isTerminal: true, surface: .scrollback)
            block.isStreaming = true
            let streamed = block.render(block.normalized(response))
            let output = streamed + (block.finish() ?? "")
            // SGR and the erase of a code row are the renderer's own.
            let text = output.replacingOccurrences(
                of: "\u{1B}\\[([0-9;]*m|K)", with: "", options: .regularExpression
            )
            #expect(text.contains("]52;c;QQ=="))
            #expect(!text.unicodeScalars.contains("\u{1B}"))
            #expect(!text.unicodeScalars.contains("\u{07}"))
            // A joiner steers no terminal: an emoji sequence stays whole.
            #expect(text.contains("👩\u{200D}💻"))
        }

        var renderer = TerminalSwiftMarkdownRenderer(supportsHyperlinks: true, renderWidth: 80)
        let links = renderer.visit(Document(
            parsing: "[a](javascript:alert) [b](file:///etc/hosts) [c](https://example.com/&#27;&#7;x)"
        ))
        #expect(links.components(separatedBy: "\u{1B}]8;;").count == 3) // One open, one close.
        #expect(links.contains("\u{1B}]8;;https://example.com/  x\u{1B}\\"))
        #expect(!links.unicodeScalars.contains("\u{07}"))
    }
}
