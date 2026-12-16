//
//  SyntaxScanner.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/12/26.
//
//  The cursor of `SyntaxTokenizer`: the scanner of each grammar and their
//  lexical helpers, over the characters of one text.
//

/// A cursor over the characters of a source text that accumulates token runs
/// and records the construct the text leaves open at its end.
struct SyntaxScanner {
    /// A comment or a string still open at the end of a text.
    enum OpenConstruct: Equatable, Sendable {
        /// A run that ends just past `closing`: block comments, `"""`
        /// strings, `<!-- -->` comments.
        case delimited(SyntaxTokenKind, closing: String)
        /// A quoted string, with the `#`s of a Swift raw string; a single-line
        /// one stays open only past an escaped line break.
        case quoted(delimiter: Character, hashCount: Int, isMultiline: Bool)
    }

    private struct Run {
        var kind: SyntaxTokenKind
        var end: Int
    }

    private static let keySeparators: Set<Character> = [":", "="]

    private let characters: [Character]
    private var index = 0
    private var runs: [Run] = []
    private(set) var state: SyntaxTokenizer.State

    init(_ text: String, state: SyntaxTokenizer.State) {
        characters = Array(text)
        self.state = state
    }

    private var count: Int { characters.count }

    mutating func scan(_ grammar: SyntaxGrammar) {
        switch grammar {
        case let .profile(profile):
            scanProfile(profile)
        case let .data(profile):
            scanData(profile)
        case .markup:
            scanMarkup()
        case .css:
            scanCSS()
        case .plain:
            emit(.plain, to: count)
        }
    }

    /// The runs as tokens of `text`, the text the scanner was created with.
    func tokens(in text: String) -> [SyntaxToken] {
        var tokens: [SyntaxToken] = []
        tokens.reserveCapacity(runs.count)
        var lower = text.startIndex
        var offset = 0
        for run in runs {
            let upper = text.index(lower, offsetBy: run.end - offset)
            tokens.append(SyntaxToken(kind: run.kind, range: lower..<upper))
            lower = upper
            offset = run.end
        }
        return tokens
    }

    /// Emits `index..<end` as one run of `kind` and moves past it.
    private mutating func emit(_ kind: SyntaxTokenKind, to end: Int) {
        let end = min(max(end, index), count)
        guard end > index else {
            return
        }
        if kind == .plain, let last = runs.last, last.kind == .plain {
            runs[runs.count - 1].end = end
        } else {
            runs.append(Run(kind: kind, end: end))
        }
        index = end
    }

    /// Continues the comment or string the previous text left open. A data
    /// string followed by `:` or `=` is a key when `keysAreProperties`.
    private mutating func resumeOpenConstruct(keysAreProperties: Bool = false) {
        guard let open = state.open else {
            return
        }
        state.open = nil
        switch open {
        case let .delimited(kind, closing):
            emitDelimited(kind, from: 0, closing: closing)
        case let .quoted(delimiter, hashCount, isMultiline):
            let end = quotedStringEnd(from: 0, delimiter: delimiter, hashCount: hashCount, isMultiline: isMultiline)
            let isKey = keysAreProperties && isFollowed(byAnyOf: Self.keySeparators, after: end)
            emit(isKey ? .property : .string, to: end)
        }
    }

    // MARK: Profile languages

    private mutating func scanProfile(_ profile: CodeSyntaxProfile) {
        resumeOpenConstruct()
        while index < count {
            let character = characters[index]
            if character.isWhitespace {
                emit(.plain, to: whitespaceEnd(from: index))
                continue
            }
            if isLineComment(at: index, prefixes: profile.lineComments, needsSpace: profile.commentsNeedSpace) {
                emit(.comment, to: lineEnd(from: index))
                continue
            }
            if emitBlockComment(profile.blockComments) {
                continue
            }
            if emitString(profile) {
                continue
            }
            if profile.attributePrefixes.contains(character) {
                emit(.attribute, to: attributeEnd(from: index))
                continue
            }
            if profile.directivePrefixes.contains(character),
               index + 1 < count, characters[index + 1].isLetter {
                emit(.keyword, to: identifierEnd(from: index + 1))
                continue
            }
            if Self.isDigit(character) {
                emit(.number, to: numberEnd(from: index))
                continue
            }
            if Self.isIdentifierStart(character) {
                let end = identifierEnd(from: index)
                let word = String(characters[index..<end])
                let kind: SyntaxTokenKind
                if Self.contains(word, in: profile.keywords) {
                    kind = .keyword
                } else if Self.contains(word, in: profile.types) {
                    kind = .type
                } else if Self.contains(word, in: profile.constants) {
                    kind = .number
                } else if isFollowed(byAnyOf: ["("], after: end) {
                    kind = .function
                } else {
                    kind = .plain
                }
                emit(kind, to: end)
                continue
            }
            emit(.plain, to: index + 1)
        }
    }

    /// Emits the string starting at the cursor, if one starts there.
    private mutating func emitString(_ profile: CodeSyntaxProfile) -> Bool {
        var hashCount = 0
        var quote = index
        while profile.allowsSwiftRawStrings, quote < count, characters[quote] == "#" {
            hashCount += 1
            quote += 1
        }
        guard quote < count, profile.stringDelimiters.contains(characters[quote]) else {
            return false
        }
        if hashCount == 0, profile.quotesNeedBoundary, followsWordCharacter(index) {
            return false
        }
        let delimiter = characters[quote]
        let triple = String(repeating: String(delimiter), count: 3)
        if profile.tripleQuoteDelimiters.contains(delimiter), hasPrefix(triple, at: quote) {
            emitDelimited(.string, from: quote + 3, closing: triple + String(repeating: "#", count: hashCount))
            return true
        }
        let end = quotedStringEnd(
            from: quote + 1,
            delimiter: delimiter,
            hashCount: hashCount,
            isMultiline: profile.multilineStringDelimiters.contains(delimiter)
        )
        emit(.string, to: end)
        return true
    }

    // MARK: Data languages

    private mutating func scanData(_ profile: CodeSyntaxProfile) {
        resumeOpenConstruct(keysAreProperties: true)
        while index < count {
            let character = characters[index]
            if character.isWhitespace {
                emit(.plain, to: whitespaceEnd(from: index))
                continue
            }
            if isLineComment(at: index, prefixes: profile.lineComments, needsSpace: profile.commentsNeedSpace) {
                emit(.comment, to: lineEnd(from: index))
                continue
            }
            if emitBlockComment(profile.blockComments) {
                continue
            }
            if character == "\"" || character == "'", !followsWordCharacter(index) {
                let end = quotedStringEnd(from: index + 1, delimiter: character, hashCount: 0, isMultiline: false)
                emit(isFollowed(byAnyOf: Self.keySeparators, after: end) ? .property : .string, to: end)
                continue
            }
            if Self.isDigit(character)
                || ((character == "-" || character == "+") && index + 1 < count
                    && Self.isDigit(characters[index + 1]) && !followsWordCharacter(index)) {
                emit(.number, to: numberEnd(from: index + (Self.isDigit(character) ? 0 : 1)))
                continue
            }
            if Self.isIdentifierStart(character) {
                let end = keyEnd(from: index)
                let word = String(characters[index..<end]).lowercased()
                if word == "true" || word == "false" || word == "null" {
                    emit(.number, to: end)
                } else if isFollowed(byAnyOf: Self.keySeparators, after: end) {
                    emit(.property, to: end)
                } else {
                    emit(.plain, to: end)
                }
                continue
            }
            emit(.plain, to: index + 1)
        }
    }

    // MARK: Markup

    private mutating func scanMarkup() {
        resumeOpenConstruct()
        while index < count {
            let character = characters[index]
            if !state.isInsideTag {
                if hasPrefix("<!--", at: index) {
                    emitDelimited(.comment, from: index + 4, closing: "-->")
                    continue
                }
                if character == "<", index + 1 < count {
                    let next = characters[index + 1]
                    if next == "/" {
                        emit(.plain, to: index + 2)
                    } else if next.isLetter || next == "!" || next == "?" {
                        emit(.plain, to: index + 1)
                    } else {
                        emit(.plain, to: index + 1)
                        continue
                    }
                    var end = index
                    while end < count,
                          Self.isMarkupNameCharacter(characters[end]) || (end == index && "!?".contains(characters[end])) {
                        end += 1
                    }
                    emit(.keyword, to: end)
                    state.isInsideTag = true
                    continue
                }
                var end = index + 1
                while end < count, characters[end] != "<" {
                    end += 1
                }
                emit(.plain, to: end)
                continue
            }
            if character == ">" {
                emit(.plain, to: index + 1)
                state.isInsideTag = false
            } else if character == "/" || character == "?", index + 1 < count, characters[index + 1] == ">" {
                emit(.plain, to: index + 2)
                state.isInsideTag = false
            } else if character == "\"" || character == "'" {
                emit(.string, to: quotedStringEnd(from: index + 1, delimiter: character, hashCount: 0, isMultiline: true))
            } else if Self.isIdentifierStart(character) {
                var end = index
                while end < count, Self.isMarkupNameCharacter(characters[end]) {
                    end += 1
                }
                if end == index {
                    // An identifier start that is not a name character (`$`):
                    // emit it alone as plain text, or the cursor never moves.
                    emit(.plain, to: index + 1)
                } else {
                    emit(.attribute, to: end)
                }
            } else {
                emit(.plain, to: index + 1)
            }
        }
    }

    // MARK: CSS

    private mutating func scanCSS() {
        resumeOpenConstruct()
        while index < count {
            let character = characters[index]
            if character.isWhitespace {
                emit(.plain, to: whitespaceEnd(from: index))
                continue
            }
            if emitBlockComment([.c]) {
                continue
            }
            if character == "\"" || character == "'" {
                emit(.string, to: quotedStringEnd(from: index + 1, delimiter: character, hashCount: 0, isMultiline: false))
                continue
            }
            if character == "@" {
                emit(.attribute, to: identifierEnd(from: index + 1))
                continue
            }
            if character == "#", let end = hexColorEnd(from: index) {
                emit(.number, to: end)
                continue
            }
            if Self.isDigit(character) {
                emit(.number, to: numberEnd(from: index))
                continue
            }
            let startsCustomProperty = character == "-" && index + 1 < count
                && (characters[index + 1] == "-" || characters[index + 1].isLetter)
            if Self.isIdentifierStart(character) || startsCustomProperty {
                let end = keyEnd(from: index)
                if isFollowed(byAnyOf: [":"], after: end) {
                    emit(.property, to: end)
                } else if isFollowed(byAnyOf: ["("], after: end) {
                    emit(.function, to: end)
                } else {
                    emit(.type, to: end)
                }
                continue
            }
            emit(.plain, to: index + 1)
        }
    }

    // MARK: Comments and strings

    /// Emits the block comment starting at the cursor, if one starts there.
    private mutating func emitBlockComment(_ comments: [CodeSyntaxProfile.BlockComment]) -> Bool {
        guard let comment = comments.first(where: { hasPrefix($0.open, at: index) }) else {
            return false
        }
        emitDelimited(.comment, from: index + comment.open.count, closing: comment.close)
        return true
    }

    /// Emits a run of `kind` up to just past `closing`, searched from `start`;
    /// without one, the run reaches the end and stays open.
    private mutating func emitDelimited(_ kind: SyntaxTokenKind, from start: Int, closing: String) {
        guard let end = delimitedEnd(from: start, closing: closing) else {
            emit(kind, to: count)
            state.open = .delimited(kind, closing: closing)
            return
        }
        emit(kind, to: end)
    }

    /// The end of a quoted string whose content starts at `start`. A
    /// single-line string left open stops at its line break; a string that
    /// reaches the end of the text open (a multi-line one, or a single-line
    /// one past an escaped line break) is recorded as open.
    private mutating func quotedStringEnd(from start: Int, delimiter: Character, hashCount: Int, isMultiline: Bool) -> Int {
        var cursor = start
        while cursor < count {
            let character = characters[cursor]
            if character.isNewline, !isMultiline {
                return cursor
            }
            if character == "\\", hashCount == 0 {
                cursor += 2
                continue
            }
            if character == delimiter, closingHashesMatch(after: cursor, hashCount: hashCount) {
                return cursor + 1 + hashCount
            }
            cursor += 1
        }
        if isMultiline || cursor > count {
            state.open = .quoted(delimiter: delimiter, hashCount: hashCount, isMultiline: isMultiline)
        }
        return count
    }

    // MARK: Lexical helpers

    private func hasPrefix(_ prefix: String, at position: Int) -> Bool {
        var cursor = position
        for character in prefix {
            guard cursor < count, characters[cursor] == character else {
                return false
            }
            cursor += 1
        }
        return true
    }

    private func whitespaceEnd(from start: Int) -> Int {
        var end = start
        while end < count, characters[end].isWhitespace {
            end += 1
        }
        return end
    }

    /// The index of the next line break (exclusive end of the current line).
    private func lineEnd(from start: Int) -> Int {
        var end = start
        while end < count, !characters[end].isNewline {
            end += 1
        }
        return end
    }

    /// The end just past `closing`, or `nil` when the text ends first.
    private func delimitedEnd(from start: Int, closing: String) -> Int? {
        var cursor = start
        let length = closing.count
        while cursor < count {
            if hasPrefix(closing, at: cursor) {
                return cursor + length
            }
            cursor += 1
        }
        return nil
    }

    private func isLineComment(at position: Int, prefixes: [String], needsSpace: Bool) -> Bool {
        guard prefixes.contains(where: { hasPrefix($0, at: position) }) else {
            return false
        }
        return !needsSpace || position == 0 || characters[position - 1].isWhitespace
    }

    private func followsWordCharacter(_ position: Int) -> Bool {
        guard position > 0 else {
            return false
        }
        let previous = characters[position - 1]
        return previous.isLetter || previous.isNumber
    }

    private func closingHashesMatch(after quote: Int, hashCount: Int) -> Bool {
        guard hashCount > 0 else {
            return true
        }
        return hasPrefix(String(repeating: "#", count: hashCount), at: quote + 1)
    }

    /// `@name`, `#name`, or a bracketed attribute such as Rust's `#[derive(Debug)]`.
    private func attributeEnd(from start: Int) -> Int {
        var cursor = start + 1
        if cursor < count, characters[cursor] == "!" {
            cursor += 1
        }
        if cursor < count, characters[cursor] == "[" {
            var depth = 0
            while cursor < count, !characters[cursor].isNewline {
                if characters[cursor] == "[" {
                    depth += 1
                } else if characters[cursor] == "]" {
                    depth -= 1
                    if depth == 0 {
                        return cursor + 1
                    }
                }
                cursor += 1
            }
            return cursor
        }
        return identifierEnd(from: start + 1)
    }

    private func identifierEnd(from start: Int) -> Int {
        var end = start
        while end < count, Self.isIdentifierPart(characters[end]) {
            end += 1
        }
        return end
    }

    /// An identifier that may also contain `-` and `.` (YAML/TOML keys, CSS names).
    private func keyEnd(from start: Int) -> Int {
        var end = start
        while end < count {
            let character = characters[end]
            guard Self.isIdentifierPart(character) || character == "-" || character == "." else {
                break
            }
            end += 1
        }
        return end
    }

    /// Digits, letters (hex digits, suffixes, units) and `_`; a `.` only
    /// before a digit, so `1..<5` and `a.0.b` split sensibly.
    private func numberEnd(from start: Int) -> Int {
        var end = start
        while end < count {
            let character = characters[end]
            if Self.isDigit(character) || character.isLetter || character == "_" {
                end += 1
            } else if character == ".", end + 1 < count, Self.isDigit(characters[end + 1]) {
                end += 1
            } else {
                break
            }
        }
        return end
    }

    /// The end of a CSS hex color (`#fff`, `#ffffff80`) starting at `start`.
    private func hexColorEnd(from start: Int) -> Int? {
        var end = start + 1
        while end < count, end - start <= 8, characters[end].isHexDigit {
            end += 1
        }
        let digits = end - start - 1
        guard [3, 4, 6, 8].contains(digits) else {
            return nil
        }
        if end < count, Self.isIdentifierPart(characters[end]) {
            return nil
        }
        return end
    }

    /// Whether the next character after `end` on the line, past spaces and
    /// tabs, is one of `candidates`.
    private func isFollowed(byAnyOf candidates: Set<Character>, after end: Int) -> Bool {
        var cursor = end
        while cursor < count, characters[cursor] == " " || characters[cursor] == "\t" {
            cursor += 1
        }
        return cursor < count && candidates.contains(characters[cursor])
    }

    /// Whether `words` holds `word` as written, lowercased or uppercased.
    private static func contains(_ word: String, in words: Set<String>) -> Bool {
        words.contains(word) || words.contains(word.lowercased()) || words.contains(word.uppercased())
    }

    private static func isDigit(_ character: Character) -> Bool {
        character.isASCII && character.isNumber
    }

    private static func isIdentifierStart(_ character: Character) -> Bool {
        character == "_" || character == "$" || character.isLetter
    }

    private static func isIdentifierPart(_ character: Character) -> Bool {
        character == "_" || character == "$" || character.isLetter || character.isNumber
    }

    private static func isMarkupNameCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || "-_:.".contains(character)
    }
}
