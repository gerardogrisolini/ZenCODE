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
struct TerminalCodeBlockHighlightingTests {
    private typealias Renderer = TerminalCodeBlockRenderer

    private static let palette = TerminalMarkdownPalette.dark

    private static func annotated(_ ansi: String) -> String {
        let marks: [(String, String)] = [
            (palette.syntaxKeyword, "k"), (palette.syntaxString, "s"),
            (palette.syntaxComment, "c"), (palette.syntaxNumber, "n")
        ]
        var text = ansi
        for (code, mark) in marks {
            text = text.replacingOccurrences(of: code, with: "\u{1}\(mark):")
        }
        return text.replacingOccurrences(of: Renderer.reset, with: "]")
            .replacingOccurrences(of: "\u{1}", with: "[")
    }

    /// The source rows of a rendered block, without the header and the row style.
    private static func block(_ code: String, _ language: String?) -> [String] {
        let style = "\(palette.codeForeground)\(palette.codeBackground)"
        return Renderer.renderBlock(code, language: language, palette: palette)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .dropFirst()
            .map { row in
                var row = row.replacingOccurrences(of: style, with: "")
                if row.hasSuffix(Renderer.reset) {
                    row.removeLast(Renderer.reset.count)
                }
                return annotated(row)
            }
    }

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
            supportsHyperlinks: false,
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
