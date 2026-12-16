//
//  SyntaxTokenizerTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/12/26.
//

import Testing
@testable import ZenCODERuntime

/// The syntax tokenizer the terminal renderer and the macOS app share: the
/// runs it splits a text into, and the state that lets a block be tokenized
/// one line at a time with the same result as the whole text.
@Suite
struct SyntaxTokenizerTests {
    private static func grammar(_ language: String?) -> SyntaxGrammar {
        SyntaxGrammar(language: CodeLanguage.canonicalName(language), fallback: .genericLiteralsOnly)
    }

    /// The token class of every character but the line breaks.
    private static func kinds(_ tokens: [SyntaxToken], in text: String) -> [SyntaxTokenKind] {
        tokens.flatMap { token in
            text[token.range].filter { $0 != "\n" }.map { _ in token.kind }
        }
    }

    @Test
    func tokensCoverTheTextAndKeepAdjacentRunsApart() {
        let text = "x = \"a\"\"b\"  + 1"
        let tokens = SyntaxTokenizer(grammar: Self.grammar("python")).tokens(in: text)
        #expect(tokens.map { String(text[$0.range]) } == ["x = ", "\"a\"", "\"b\"", "  + ", "1"])
        #expect(tokens.map(\.kind) == [.plain, .string, .string, .plain, .number])
        #expect(SyntaxTokenizer(grammar: .plain).tokens(in: "").isEmpty)
    }

    @Test
    func lineByLineTokenizationMatchesTheWholeText() {
        let samples: [(String, String)] = [
            ("swift", "let a = 1 /* open\n\nstill */ let s = #\"\"\"\n  \"\"\" no\n  \"\"\"#\nlet b = \"x\\\ny\""),
            ("python", "x = '''doc\nmore''' # c\ny = \"\"\"\n\"\"\""),
            ("typescript", "const t = `a\n${b}\n`; // c\n/* x\n*/"),
            ("html", "<a href=\"x\n y\"\n class='z'>t</a>\n<!-- c1\nc2 --> <b>"),
            ("css", "/* a\nb */ p { color: \"x\\\ny\" }"),
            ("jsonc", "{ /* c\n */ \"a\": [1, 2] }")
        ]
        for (language, text) in samples {
            let tokenizer = SyntaxTokenizer(grammar: Self.grammar(language))
            var state = SyntaxTokenizer.State()
            let lineByLine = text.split(separator: "\n", omittingEmptySubsequences: false).flatMap { line in
                Self.kinds(tokenizer.tokens(in: String(line), state: &state), in: String(line))
            }
            #expect(lineByLine == Self.kinds(tokenizer.tokens(in: text), in: text), "\(language)")
            #expect(state == SyntaxTokenizer.State(), "\(language) leaves nothing open")
        }
    }
}
