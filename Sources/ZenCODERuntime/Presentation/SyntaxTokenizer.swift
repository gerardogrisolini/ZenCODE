//
//  SyntaxTokenizer.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/12/26.
//
//  The syntax tokenizer of fenced code: source text and a grammar in, runs of
//  token classes out. Shared by the terminal renderer, which colors one line
//  at a time with its ANSI palette, and the macOS app, which colors whole
//  blocks.
//

/// The class of a highlighted run of source code; each front-end maps it to
/// one color of its palette.
public enum SyntaxTokenKind: String, CaseIterable, Equatable, Sendable {
    case keyword
    case type
    case string
    case comment
    /// Numbers and literal constants (`true`, `nil`, `null`).
    case number
    case attribute
    case function
    case property
    case plain
}

/// A run of source text with one token class.
public struct SyntaxToken: Equatable, Sendable {
    /// The token class.
    public let kind: SyntaxTokenKind
    /// The run in the tokenized text.
    public let range: Range<String.Index>

    init(kind: SyntaxTokenKind, range: Range<String.Index>) {
        self.kind = kind
        self.range = range
    }
}

/// How a family of languages is scanned.
public enum SyntaxGrammar: Equatable, Sendable {
    /// Keywords, types, strings, comments, attributes and directives as a
    /// ``CodeSyntaxProfile`` describes them.
    case profile(CodeSyntaxProfile)
    /// JSON, YAML and TOML, with the comment rules of their profile: keys are
    /// properties, `true`/`false`/`null` numbers.
    case data(CodeSyntaxProfile)
    /// HTML and XML: tag names are keywords, attribute names attributes.
    case markup
    /// CSS, SCSS and Less: at-rules, properties, functions and hex colors.
    case css
    /// Plain text: a single plain token.
    case plain

    /// The grammar of a canonical language name (see
    /// ``CodeLanguage/canonicalName(_:)``) that has one of its own, `text`
    /// included; `nil` for any other language.
    public static func dedicated(for language: String) -> SyntaxGrammar? {
        if language == "text" {
            return .plain
        }
        if let data = CodeSyntaxProfile.data(for: language) {
            return .data(data)
        }
        switch language {
        case "html", "xml":
            return .markup
        case "css", "scss", "less":
            return .css
        default:
            return CodeSyntaxProfile.dedicated(for: language).map(SyntaxGrammar.profile)
        }
    }

    /// The grammar of a canonical language name, or `fallback` for a missing
    /// language and for one without a grammar of its own.
    public init(language: String?, fallback: CodeSyntaxProfile) {
        self = language.flatMap(Self.dedicated(for:)) ?? .profile(fallback)
    }
}

/// Splits source code into runs of token classes.
///
/// The token ranges cover the text in order, without gaps. Adjacent plain
/// runs are merged; the other runs stay apart, so two adjacent strings are two
/// tokens. Block comments, multi-line strings and open tags may span lines: a
/// caller that tokenizes one line at a time carries a ``State`` from each line
/// to the next, and every line then reads as it does in the whole text.
public struct SyntaxTokenizer: Sendable {
    /// What a tokenized text leaves open at its end: a comment or a string to
    /// continue, or a markup tag whose attributes go on. A new block starts
    /// from an empty state.
    package struct State: Equatable, Sendable {
        var open: SyntaxScanner.OpenConstruct?
        var isInsideTag = false

        package init() {}
    }

    /// The grammar the tokenizer scans with.
    let grammar: SyntaxGrammar

    public init(grammar: SyntaxGrammar) {
        self.grammar = grammar
    }

    /// The tokens of a complete text.
    public func tokens(in text: String) -> [SyntaxToken] {
        var state = State()
        return tokens(in: text, state: &state)
    }

    /// The tokens of a text that continues what `state` left open, typically
    /// one line of a block; `state` becomes what this text leaves open.
    package func tokens(in text: String, state: inout State) -> [SyntaxToken] {
        var scanner = SyntaxScanner(text, state: state)
        scanner.scan(grammar)
        state = scanner.state
        return scanner.tokens(in: text)
    }
}
