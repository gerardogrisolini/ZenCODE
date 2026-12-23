//
//  SyntaxScanner+LexicalHelpers.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/12/26.
//

extension SyntaxScanner {
    // MARK: Lexical helpers

    func hasPrefix(_ prefix: String, at position: Int) -> Bool {
        var cursor = position
        for character in prefix {
            guard cursor < count, characters[cursor] == character else {
                return false
            }
            cursor += 1
        }
        return true
    }

    func whitespaceEnd(from start: Int) -> Int {
        var end = start
        while end < count, characters[end].isWhitespace {
            end += 1
        }
        return end
    }

    /// The index of the next line break (exclusive end of the current line).
    func lineEnd(from start: Int) -> Int {
        var end = start
        while end < count, !characters[end].isNewline {
            end += 1
        }
        return end
    }

    /// The end just past `closing`, or `nil` when the text ends first.
    func delimitedEnd(from start: Int, closing: String) -> Int? {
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

    func isLineComment(at position: Int, prefixes: [String], needsSpace: Bool) -> Bool {
        guard prefixes.contains(where: { hasPrefix($0, at: position) }) else {
            return false
        }
        return !needsSpace || position == 0 || characters[position - 1].isWhitespace
    }

    func followsWordCharacter(_ position: Int) -> Bool {
        guard position > 0 else {
            return false
        }
        let previous = characters[position - 1]
        return previous.isLetter || previous.isNumber
    }

    func closingHashesMatch(after quote: Int, hashCount: Int) -> Bool {
        guard hashCount > 0 else {
            return true
        }
        return hasPrefix(String(repeating: "#", count: hashCount), at: quote + 1)
    }

    /// `@name`, `#name`, or a bracketed attribute such as Rust's `#[derive(Debug)]`.
    func attributeEnd(from start: Int) -> Int {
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

    func identifierEnd(from start: Int) -> Int {
        var end = start
        while end < count, Self.isIdentifierPart(characters[end]) {
            end += 1
        }
        return end
    }

    /// An identifier that may also contain `-` and `.` (YAML/TOML keys, CSS names).
    func keyEnd(from start: Int) -> Int {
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
    func numberEnd(from start: Int) -> Int {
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
    func hexColorEnd(from start: Int) -> Int? {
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
    func isFollowed(byAnyOf candidates: Set<Character>, after end: Int) -> Bool {
        var cursor = end
        while cursor < count, characters[cursor] == " " || characters[cursor] == "\t" {
            cursor += 1
        }
        return cursor < count && candidates.contains(characters[cursor])
    }

    /// Whether `words` holds `word` as written, lowercased or uppercased.
    static func contains(_ word: String, in words: Set<String>) -> Bool {
        words.contains(word) || words.contains(word.lowercased()) || words.contains(word.uppercased())
    }

    static func isDigit(_ character: Character) -> Bool {
        character.isASCII && character.isNumber
    }

    static func isIdentifierStart(_ character: Character) -> Bool {
        character == "_" || character == "$" || character.isLetter
    }

    private static func isIdentifierPart(_ character: Character) -> Bool {
        character == "_" || character == "$" || character.isLetter || character.isNumber
    }

    static func isMarkupNameCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || "-_:.".contains(character)
    }
}
