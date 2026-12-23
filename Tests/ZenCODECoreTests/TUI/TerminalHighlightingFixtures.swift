//
//  TerminalHighlightingFixtures.swift
//  ZenCODE
//

import Foundation
@testable import ZenCODECore
@testable import ZenCODERuntime

/// The colors the terminal gives code, written as `[k:word]` runs (k keyword, s string, c comment,
/// n number), for the suites about highlighting.
protocol TerminalHighlightingFixtures {}

extension TerminalHighlightingFixtures {
    static var palette: TerminalMarkdownPalette { .dark }

    static func annotated(_ ansi: String) -> String {
        let marks: [(String, String)] = [
            (palette.syntaxKeyword, "k"), (palette.syntaxString, "s"),
            (palette.syntaxComment, "c"), (palette.syntaxNumber, "n")
        ]
        var text = ansi
        for (code, mark) in marks {
            text = text.replacingOccurrences(of: code, with: "\u{1}\(mark):")
        }
        return text.replacingOccurrences(of: TerminalCodeBlockRenderer.reset, with: "]")
            .replacingOccurrences(of: "\u{1}", with: "[")
    }

    /// The source rows of a rendered code block, without the header and the row style.
    static func block(_ code: String, _ language: String?) -> [String] {
        let style = "\(palette.codeForeground)\(palette.codeBackground)"
        return TerminalCodeBlockRenderer.renderBlock(code, language: language, palette: palette)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .dropFirst()
            .map { row in
                var row = row.replacingOccurrences(of: style, with: "")
                if row.hasSuffix(TerminalCodeBlockRenderer.reset) {
                    row.removeLast(TerminalCodeBlockRenderer.reset.count)
                }
                return annotated(row)
            }
    }
}
