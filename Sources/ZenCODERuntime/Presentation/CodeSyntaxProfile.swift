//
//  CodeSyntaxProfile.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/12/26.
//
//  How each language scans: the comment, string, attribute and directive
//  rules, next to the words of `CodeSyntaxVocabulary`. Shared by the terminal
//  renderer and the macOS app through `SyntaxTokenizer`.
//

/// The lexical description of a C-like or scripting language.
public struct CodeSyntaxProfile: Sendable, Equatable {
    /// A pair of block-comment delimiters.
    struct BlockComment: Sendable, Equatable {
        let open: String
        let close: String

        init(open: String, close: String) {
            self.open = open
            self.close = close
        }

        /// `/* … */`.
        static let c = BlockComment(open: "/*", close: "*/")
    }

    let keywords: Set<String>
    let types: Set<String>
    /// Literals such as `true`/`nil`, colored as numbers.
    let constants: Set<String>
    let lineComments: [String]
    let blockComments: [BlockComment]
    /// Characters starting an attribute (`@MainActor`, `#[derive]`).
    let attributePrefixes: Set<Character>
    /// Characters starting a directive keyword (`#if`, `#include`).
    let directivePrefixes: Set<Character>
    /// Single-line string delimiters.
    let stringDelimiters: Set<Character>
    /// Delimiters whose strings may span lines (JavaScript templates, Go raw strings).
    let multilineStringDelimiters: Set<Character>
    /// Delimiters that also open `"""`-style multi-line strings.
    let tripleQuoteDelimiters: Set<Character>
    let allowsSwiftRawStrings: Bool
    /// Line comments start only at the beginning of a line or after
    /// whitespace (`#` in shells, so `$#` and `${#a}` stay code).
    let commentsNeedSpace: Bool
    /// Quotes preceded by a letter or digit (apostrophes in prose) do not
    /// open strings.
    let quotesNeedBoundary: Bool

    init(
        keywords: Set<String>,
        types: Set<String> = [],
        constants: Set<String> = [],
        lineComments: [String] = [],
        blockComments: [BlockComment] = [],
        attributePrefixes: Set<Character> = [],
        directivePrefixes: Set<Character> = [],
        stringDelimiters: Set<Character> = ["\""],
        multilineStringDelimiters: Set<Character> = [],
        tripleQuoteDelimiters: Set<Character> = [],
        allowsSwiftRawStrings: Bool = false,
        commentsNeedSpace: Bool = false,
        quotesNeedBoundary: Bool = false
    ) {
        self.keywords = keywords
        self.types = types
        self.constants = constants
        self.lineComments = lineComments
        self.blockComments = blockComments
        self.attributePrefixes = attributePrefixes
        self.directivePrefixes = directivePrefixes
        self.stringDelimiters = stringDelimiters
        self.multilineStringDelimiters = multilineStringDelimiters
        self.tripleQuoteDelimiters = tripleQuoteDelimiters
        self.allowsSwiftRawStrings = allowsSwiftRawStrings
        self.commentsNeedSpace = commentsNeedSpace
        self.quotesNeedBoundary = quotesNeedBoundary
    }

    /// The fallback for unknown languages that colors strings, numbers and
    /// comments only.
    public static let genericLiteralsOnly = CodeSyntaxProfile(
        keywords: [],
        lineComments: ["//", "#"],
        stringDelimiters: ["\"", "'", "`"],
        commentsNeedSpace: true,
        quotesNeedBoundary: true
    )

    /// The fallback for unknown languages that also colors the keywords and
    /// constants common to most languages and `@` attributes.
    package static let genericWithKeywords = CodeSyntaxProfile(
        keywords: CodeSyntaxVocabulary.generic.keywords,
        types: CodeSyntaxVocabulary.generic.types,
        constants: CodeSyntaxVocabulary.generic.constants,
        lineComments: ["//", "#"],
        attributePrefixes: ["@"],
        stringDelimiters: ["\"", "'", "`"],
        commentsNeedSpace: true,
        quotesNeedBoundary: true
    )

    /// The profile of a language with its own vocabulary, for a canonical
    /// language name (see ``CodeLanguage/canonicalName(_:)``); `nil` for any
    /// other language.
    static func dedicated(for language: String) -> CodeSyntaxProfile? {
        switch language {
        case "swift":
            return swift
        case "javascript", "typescript":
            return javaScript
        case "python":
            return python
        case "shell":
            return shell
        case "rust":
            return rust
        case "go":
            return go
        case "c", "cpp", "objc":
            return cFamily
        case "java", "kotlin", "csharp":
            return java
        case "php":
            return php
        case "ruby":
            return ruby
        case "sql":
            return sql
        case "docker":
            return docker
        default:
            return nil
        }
    }

    /// The comment rules of a data format (`json`, `jsonc`, `yaml`, `toml`),
    /// for a canonical language name; `nil` for any other language. Data
    /// formats have no vocabulary.
    static func data(for language: String) -> CodeSyntaxProfile? {
        switch language {
        case "json":
            return CodeSyntaxProfile(keywords: [])
        case "jsonc":
            return CodeSyntaxProfile(keywords: [], lineComments: ["//"], blockComments: [.c])
        case "yaml", "toml":
            return CodeSyntaxProfile(keywords: [], lineComments: ["#"], commentsNeedSpace: true)
        default:
            return nil
        }
    }

    private static let swift = CodeSyntaxProfile(
        keywords: CodeSyntaxVocabulary.swift.keywords,
        types: CodeSyntaxVocabulary.swift.types,
        constants: CodeSyntaxVocabulary.swift.constants,
        lineComments: ["//"],
        blockComments: [.c],
        attributePrefixes: ["@"],
        directivePrefixes: ["#"],
        tripleQuoteDelimiters: ["\""],
        allowsSwiftRawStrings: true
    )

    private static let javaScript = CodeSyntaxProfile(
        keywords: CodeSyntaxVocabulary.javaScript.keywords,
        types: CodeSyntaxVocabulary.javaScript.types,
        constants: CodeSyntaxVocabulary.javaScript.constants,
        lineComments: ["//"],
        blockComments: [.c],
        attributePrefixes: ["@"],
        stringDelimiters: ["\"", "'", "`"],
        multilineStringDelimiters: ["`"]
    )

    private static let python = CodeSyntaxProfile(
        keywords: CodeSyntaxVocabulary.python.keywords,
        types: CodeSyntaxVocabulary.python.types,
        constants: CodeSyntaxVocabulary.python.constants,
        lineComments: ["#"],
        attributePrefixes: ["@"],
        stringDelimiters: ["\"", "'"],
        tripleQuoteDelimiters: ["\"", "'"]
    )

    private static let shell = CodeSyntaxProfile(
        keywords: CodeSyntaxVocabulary.shell.keywords,
        types: CodeSyntaxVocabulary.shell.types,
        constants: CodeSyntaxVocabulary.shell.constants,
        lineComments: ["#"],
        stringDelimiters: ["\"", "'", "`"],
        commentsNeedSpace: true,
        quotesNeedBoundary: true
    )

    private static let rust = CodeSyntaxProfile(
        keywords: CodeSyntaxVocabulary.rust.keywords,
        types: CodeSyntaxVocabulary.rust.types,
        constants: CodeSyntaxVocabulary.rust.constants,
        lineComments: ["//"],
        blockComments: [.c],
        attributePrefixes: ["#"]
    )

    private static let go = CodeSyntaxProfile(
        keywords: CodeSyntaxVocabulary.go.keywords,
        types: CodeSyntaxVocabulary.go.types,
        constants: CodeSyntaxVocabulary.go.constants,
        lineComments: ["//"],
        blockComments: [.c],
        stringDelimiters: ["\"", "'", "`"],
        multilineStringDelimiters: ["`"]
    )

    private static let cFamily = CodeSyntaxProfile(
        keywords: CodeSyntaxVocabulary.c.keywords,
        types: CodeSyntaxVocabulary.c.types,
        constants: CodeSyntaxVocabulary.c.constants,
        lineComments: ["//"],
        blockComments: [.c],
        attributePrefixes: ["@"],
        directivePrefixes: ["#"],
        stringDelimiters: ["\"", "'"]
    )

    private static let java = CodeSyntaxProfile(
        keywords: CodeSyntaxVocabulary.java.keywords,
        types: CodeSyntaxVocabulary.java.types,
        constants: CodeSyntaxVocabulary.java.constants,
        lineComments: ["//"],
        blockComments: [.c],
        attributePrefixes: ["@"],
        directivePrefixes: ["#"],
        stringDelimiters: ["\"", "'"],
        tripleQuoteDelimiters: ["\""]
    )

    private static let php = CodeSyntaxProfile(
        keywords: CodeSyntaxVocabulary.php.keywords,
        types: CodeSyntaxVocabulary.php.types,
        constants: CodeSyntaxVocabulary.php.constants,
        lineComments: ["//", "#"],
        blockComments: [.c],
        attributePrefixes: ["@"],
        stringDelimiters: ["\"", "'"]
    )

    private static let ruby = CodeSyntaxProfile(
        keywords: CodeSyntaxVocabulary.ruby.keywords,
        types: CodeSyntaxVocabulary.ruby.types,
        constants: CodeSyntaxVocabulary.ruby.constants,
        lineComments: ["#"],
        attributePrefixes: ["@"],
        stringDelimiters: ["\"", "'", "`"]
    )

    private static let sql = CodeSyntaxProfile(
        keywords: CodeSyntaxVocabulary.sql.keywords,
        types: CodeSyntaxVocabulary.sql.types,
        constants: CodeSyntaxVocabulary.sql.constants,
        lineComments: ["--"],
        blockComments: [.c],
        stringDelimiters: ["\"", "'"]
    )

    private static let docker = CodeSyntaxProfile(
        keywords: CodeSyntaxVocabulary.docker.keywords,
        types: CodeSyntaxVocabulary.docker.types,
        constants: CodeSyntaxVocabulary.docker.constants,
        lineComments: ["#"],
        stringDelimiters: ["\"", "'"],
        commentsNeedSpace: true
    )
}
