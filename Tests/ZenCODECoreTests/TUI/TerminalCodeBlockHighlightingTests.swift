//
//  TerminalCodeBlockHighlightingTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/12/26.
//

import Foundation
import Testing
import ZenCODERuntime
@testable import ZenCODECore

/// The colors the terminal gives fenced code, written as `[k:word]` runs (k
/// keyword, s string, c comment, n number): the constructs that span the lines
/// of a block, rendered whole or streamed.
@Suite
struct TerminalCodeBlockHighlightingTests: TerminalHighlightingFixtures {
    private typealias Renderer = TerminalCodeBlockRenderer

    @Test
    func constructsSpanTheLinesOfABlock() {
        #expect(Self.block("let a = 1 /* open\nstill */ let b", "swift") == [
            "[k:let] a = [n:1] [c:/* open]", "[c:still */] [k:let] b"
        ])
        #expect(Self.block("x = '''doc\nmore'''\ny = 1", "python") == ["x = [s:'''doc]", "[s:more''']", "y = [n:1]"])
    }

    @Test
    func streamedBlockMatchesTheRenderedBlock() {
        let code = "let a = 1 /* open\nstill */ let b\nlet s = \"\"\"\n  text\n  \"\"\""
        var formatter = TerminalMarkdownStreamFormatter(
            isEnabled: true,
            renderWidth: 0,
            palette: Self.palette
        )
        var streamed = ""
        for character in "```swift\n\(code)\n```\n" {
            streamed += formatter.consume(String(character))
        }
        streamed += formatter.finish()
        #expect(streamed.contains(Renderer.renderBlock(code, language: "swift", palette: Self.palette)))
    }
}
