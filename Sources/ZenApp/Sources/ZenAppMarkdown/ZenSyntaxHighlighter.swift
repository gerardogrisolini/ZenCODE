//
//  ZenSyntaxHighlighter.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The syntax highlighter of fenced code blocks: the shared `SyntaxTokenizer`
//  of the terminal renderer, colored with the `ZenPalette` syntax colors.
//

import Foundation
import SwiftUI
import ZenAppTheme
import ZenCODECore

/// The class of a highlighted token; each maps to one `ZenPalette` syntax color.
public typealias ZenSyntaxTokenKind = SyntaxTokenKind

/// A run of source text with one token class.
public struct ZenSyntaxToken: Equatable, Sendable {
    /// The token class.
    public var kind: ZenSyntaxTokenKind
    /// The source text of the run (may contain newlines).
    public var text: String

    /// Creates a token.
    public init(_ kind: ZenSyntaxTokenKind, _ text: String) {
        self.kind = kind
        self.text = text
    }
}

/// Tokenizes source code and maps the tokens to the `ZenPalette` syntax colors.
///
/// Supported grammars: Swift, Python, JavaScript/TypeScript, JSON/JSONC,
/// YAML/TOML, shell (bash/sh/zsh), Go, Rust, C/C++/Objective-C,
/// Java/Kotlin/C#, Ruby, PHP, SQL, Dockerfile, CSS, HTML/XML, and a generic
/// fallback that colors only strings, numbers and comments. `text` fences are
/// left plain.
public enum ZenSyntaxHighlighter {
    /// Splits `code` into tokens. Concatenating the token texts reproduces
    /// `code` exactly; adjacent tokens of the same class are merged.
    public static func highlight(_ code: String, language: String?) -> [ZenSyntaxToken] {
        let grammar = SyntaxGrammar(language: normalizedLanguage(language), fallback: .genericLiteralsOnly)
        var tokens: [ZenSyntaxToken] = []
        for token in SyntaxTokenizer(grammar: grammar).tokens(in: code) {
            let text = code[token.range]
            if let last = tokens.last, last.kind == token.kind {
                tokens[tokens.count - 1].text += text
            } else {
                tokens.append(ZenSyntaxToken(token.kind, String(text)))
            }
        }
        return tokens
    }

    /// The palette color of a token class; `.plain` is the code foreground.
    public static func color(for kind: ZenSyntaxTokenKind, palette: ZenPalette) -> Color {
        switch kind {
        case .keyword: palette.syntaxKeyword
        case .type: palette.syntaxType
        case .string: palette.syntaxString
        case .comment: palette.syntaxComment
        case .number: palette.syntaxNumber
        case .attribute: palette.syntaxAttribute
        case .function: palette.syntaxFunction
        case .property: palette.syntaxProperty
        case .plain: palette.codeForeground
        }
    }

    /// The tokens as an `AttributedString` colored with `palette`.
    public static func attributedString(for tokens: [ZenSyntaxToken], palette: ZenPalette) -> AttributedString {
        var result = AttributedString()
        for token in tokens {
            var run = AttributedString(token.text)
            run.swiftUI.foregroundColor = color(for: token.kind, palette: palette)
            result.append(run)
        }
        return result
    }

    /// `highlight(_:language:)` rendered with `palette`.
    public static func attributedString(_ code: String, language: String?, palette: ZenPalette) -> AttributedString {
        attributedString(for: highlight(code, language: language), palette: palette)
    }
}
