//
//  TerminalCodeBlockRenderer+LineHighlighting.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The colors of a highlighted source line: the shared `SyntaxTokenizer`
//  splits the line into token classes and the palette colors them.
//

import ZenCODERuntime

extension TerminalCodeBlockRenderer {
    /// What a highlighted line leaves open for the next line of its block.
    typealias SyntaxState = SyntaxTokenizer.State

    /// A terminal-safe source line with every non-plain token wrapped in its
    /// palette color and a reset. `state` carries what the previous line of
    /// the block left open and becomes what this line leaves open.
    static func highlightedSourceLine(
        _ line: String,
        grammar: SyntaxGrammar,
        palette: TerminalMarkdownPalette,
        state: inout SyntaxState
    ) -> String {
        var rendered = ""
        for token in SyntaxTokenizer(grammar: grammar).tokens(in: line, state: &state) {
            let text = line[token.range]
            if let color = color(of: token.kind, palette: palette) {
                rendered += "\(color)\(text)\(reset)"
            } else {
                rendered += text
            }
        }
        return rendered
    }

    /// The palette color of a token class; `nil` for plain text, which keeps
    /// the code foreground.
    static func color(of kind: SyntaxTokenKind, palette: TerminalMarkdownPalette) -> String? {
        switch kind {
        case .keyword: palette.syntaxKeyword
        case .type: palette.syntaxType
        case .string: palette.syntaxString
        case .comment: palette.syntaxComment
        case .number: palette.syntaxNumber
        case .attribute: palette.syntaxAttribute
        case .function: palette.syntaxFunction
        case .property: palette.syntaxProperty
        case .plain: nil
        }
    }
}
