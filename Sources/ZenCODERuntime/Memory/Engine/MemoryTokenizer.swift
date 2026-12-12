//
//  MemoryTokenizer.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 19/10/26.
//
//  Search tokens for lexical retrieval over a bilingual, identifier-heavy
//  journal.
//

import Foundation

/// Produces the lexical tokens BM25, metadata ranking and similarity hints
/// work on. Applied identically to stored text and queries at retrieval time;
/// nothing derived from it is persisted, so the rules can evolve without a
/// graph migration.
///
/// Words are cut on anything that is not a letter or a digit (which already
/// separates `snake_case`, `kebab-case` and dotted names) and additionally on
/// camel-case humps: `AgentCoreSessionRunner` yields the whole lower-cased
/// identifier *and* `agent`, `core`, `session`, `runner`, so an exact
/// identifier still scores on its rare whole token while a prose query reaches
/// it through the segments. Every token, whole identifiers included, is then
/// reduced by a light suffix stemmer covering the English and Italian
/// inflections that recur in the journal — `tests`/`testing` → `test`,
/// `validated`/`validation`/`validazione`/`validata` → `valid`,
/// `memory`/`memories`/`memoria` → `memori`, `stabilize`/`stabilizzati` →
/// `stabiliz` — so the two languages meet on shared Latin roots where the
/// suffixes allow it. It is a heuristic, not a dictionary: consistency between
/// documents and queries is what makes it safe (every text goes through it
/// exactly once), and tokens with digits are never altered.
///
/// ## Fast paths
///
/// The rules above are defined on `Character`s (letter, number, upper- and
/// lower-case by Unicode properties, `String` suffixes), but the journal is
/// mostly ASCII and the Unicode property lookups dominated the cost of a
/// recall. The implementation therefore works on UTF-8 bytes wherever the
/// result is provably the same, and keeps the `Character` rules for the rest:
///
/// - Between two ASCII bytes there is always a grapheme boundary, except
///   inside `"\r\n"`, which is not a word character on either side. An ASCII
///   byte not followed by a non-ASCII one is therefore a whole `Character`,
///   and is classified by byte ranges (`A–Z`, `a–z`, `0–9`).
/// - An ASCII byte followed by a non-ASCII one can be fused with it by a
///   combining mark, a ZWJ sequence or a keycap, and a non-ASCII run can fuse
///   with the ASCII byte after it (Prepend characters). Such a run, with the
///   ASCII byte before and after it, is decoded and walked as `Character`s
///   with the original properties; both ends are grapheme boundaries, so the
///   characters are the ones the whole text would produce.
/// - A word made only of ASCII letters and digits is cut into camel-case
///   segments, lower-cased and stemmed on bytes. Any word containing a
///   non-ASCII character takes the original `Character` path, and `stem`
///   keeps the original `String` path for non-ASCII tokens.
///
/// `MemoryTokenizerFastPathTests` compares all of it with a verbatim copy of
/// the original implementation.
enum MemoryTokenizer {
    static func tokens(_ text: String) -> [String] {
        var text = text
        return text.withUTF8 { bytes in
            var emitter = TokenEmitter(expectedTokenCount: bytes.count / 8 + 4)
            defer { emitter.release() }
            scan(bytes, into: &emitter)
            return emitter.tokens
        }
    }

    /// Splits `bytes` into words and hands each one to `emitter`.
    ///
    /// Invariant: whenever the loop is at an index above zero, the previous
    /// byte is ASCII, so that index is a grapheme boundary (an ASCII byte is
    /// followed by a break unless it starts a `"\r\n"`, whose halves are both
    /// non-word characters, so splitting them is invisible).
    private static func scan(_ bytes: UnsafeBufferPointer<UInt8>, into emitter: inout TokenEmitter) {
        let count = bytes.count
        var wordStart = -1
        var wordHasNonASCII = false
        var index = 0
        while index < count {
            let byte = bytes[index]
            if byte < 0x80, index + 1 == count || bytes[index + 1] < 0x80 {
                // A whole `Character` of its own.
                if isASCIIAlphanumeric(byte) {
                    if wordStart < 0 { wordStart = index }
                } else if wordStart >= 0 {
                    emitter.appendWord(bytes, from: wordStart, to: index, hasNonASCII: wordHasNonASCII)
                    wordStart = -1
                    wordHasNonASCII = false
                }
                index += 1
                continue
            }

            // A run that may fuse into multi-scalar characters: the non-ASCII
            // bytes, the ASCII byte before them (this one) and the ASCII byte
            // after them. Runs separated by a single ASCII byte are merged.
            var end = index + 1
            while true {
                while end < count, bytes[end] >= 0x80 { end += 1 }
                guard end < count else { break }
                end += 1
                if end == count || bytes[end] < 0x80 { break }
            }
            let run = String(decoding: UnsafeBufferPointer(rebasing: bytes[index..<end]), as: UTF8.self)
            var offset = index
            for character in run {
                if isWordCharacter(character) {
                    if wordStart < 0 { wordStart = offset }
                    // Only a character that is not a single ASCII byte can
                    // make a word non-ASCII.
                    if character.asciiValue == nil { wordHasNonASCII = true }
                } else if wordStart >= 0 {
                    emitter.appendWord(bytes, from: wordStart, to: offset, hasNonASCII: wordHasNonASCII)
                    wordStart = -1
                    wordHasNonASCII = false
                }
                offset += character.utf8.count
            }
            index = end
        }
        if wordStart >= 0 {
            emitter.appendWord(bytes, from: wordStart, to: count, hasNonASCII: wordHasNonASCII)
        }
    }

    /// Splits a word on camel-case humps: a lower-case letter or digit followed
    /// by an upper-case letter, and the last upper-case letter of an acronym run
    /// that precedes a lower-case letter (`HTTPServer` → `HTTP`, `Server`).
    static func camelSegments(_ word: [Character]) -> [String] {
        guard word.count > 1 else { return [String(word)] }
        var segments: [String] = []
        var start = 0
        for index in 1..<word.count {
            let current = word[index]
            guard isUppercase(current) else { continue }
            let previous = word[index - 1]
            let humpAfterLower = isLowercase(previous) || isNumber(previous)
            let acronymEnd = isUppercase(previous)
                && index + 1 < word.count
                && isLowercase(word[index + 1])
            if humpAfterLower || acronymEnd {
                segments.append(String(word[start..<index]))
                start = index
            }
        }
        segments.append(String(word[start...]))
        return segments
    }

    // MARK: Character classification

    // ASCII characters are classified by byte ranges. For a `Character` with
    // an `asciiValue` (a single ASCII scalar, or `"\r\n"` as 0x0A) the Unicode
    // properties give the same answer: letters are A–Z/a–z, numbers 0–9, upper
    // case A–Z and lower case a–z. Everything else uses the properties.

    @inline(__always)
    private static func isASCIIUppercase(_ byte: UInt8) -> Bool { byte &- 0x41 < 26 }

    @inline(__always)
    private static func isASCIILowercase(_ byte: UInt8) -> Bool { byte &- 0x61 < 26 }

    @inline(__always)
    private static func isASCIIDigit(_ byte: UInt8) -> Bool { byte &- 0x30 < 10 }

    @inline(__always)
    private static func isASCIIAlphanumeric(_ byte: UInt8) -> Bool {
        isASCIIUppercase(byte) || isASCIILowercase(byte) || isASCIIDigit(byte)
    }

    @inline(__always)
    private static func isWordCharacter(_ character: Character) -> Bool {
        if let ascii = character.asciiValue { return isASCIIAlphanumeric(ascii) }
        return character.isLetter || character.isNumber
    }

    @inline(__always)
    private static func isUppercase(_ character: Character) -> Bool {
        if let ascii = character.asciiValue { return isASCIIUppercase(ascii) }
        return character.isUppercase
    }

    @inline(__always)
    private static func isLowercase(_ character: Character) -> Bool {
        if let ascii = character.asciiValue { return isASCIILowercase(ascii) }
        return character.isLowercase
    }

    @inline(__always)
    private static func isNumber(_ character: Character) -> Bool {
        if let ascii = character.asciiValue { return isASCIIDigit(ascii) }
        return character.isNumber
    }

    // MARK: Stemmer rules

    /// Suffix rules in matching order; `minimumStem` is the shortest stem a
    /// rule may leave, so short words stay whole.
    private static let suffixRules: [(suffix: String, replacement: String, minimumStem: Int)] = [
        ("azioni", "", 4), ("azione", "", 4),
        ("ations", "", 4), ("ation", "", 4),
        ("zioni", "", 4), ("zione", "", 4),
        ("tions", "", 4), ("tion", "", 4),
        ("ating", "", 4), ("ated", "", 4), ("ates", "", 4), ("ate", "", 4),
        ("ati", "", 4), ("ato", "", 4), ("ata", "", 4),
        ("ings", "", 4), ("ing", "", 4),
        ("ies", "y", 3),
        ("ed", "", 4),
        ("es", "", 3),
        ("s", "", 3),
    ]

    /// `es` is a plural marker only after these endings (`caches`, `fixes`,
    /// `classes`); elsewhere the plain `s` rule applies (`notes` → `note`).
    private static let pluralEsEndings = ["s", "x", "z", "ch", "sh"]

    /// Consonants whose doubling before a stripped suffix is undone
    /// (`committed` → `commit`, `stabilizzati` → `stabiliz`); `l`, `s` and
    /// `f` are left alone because they double in base forms (`call`, `pass`).
    private static let dedoubledConsonants: Set<Character> = ["b", "c", "d", "g", "m", "n", "p", "r", "t", "v", "z"]

    /// Light English/Italian suffix stemmer. Only purely alphabetic tokens of
    /// at least four characters are touched.
    static func stem(_ token: String) -> String {
        // Fewer than four UTF-8 bytes can only be fewer than four characters.
        guard token.utf8.count >= 4 else { return token }
        var candidate = token
        if let stemmed = candidate.withUTF8({ stemASCII(token: token, bytes: $0) }) {
            return stemmed
        }
        return stemUnicode(token)
    }

    /// The original `String`-based stemmer, kept for tokens with non-ASCII
    /// characters (accented Italian, other scripts).
    private static func stemUnicode(_ token: String) -> String {
        guard token.count >= 4, token.allSatisfy(\.isLetter) else { return token }
        var stem = token
        var stripped = false
        for rule in suffixRules where stem.hasSuffix(rule.suffix) {
            let remaining = String(stem.dropLast(rule.suffix.count))
            guard remaining.count >= rule.minimumStem else { continue }
            if rule.suffix == "es", !pluralEsEndings.contains(where: { remaining.hasSuffix($0) }) {
                continue
            }
            stem = remaining + rule.replacement
            stripped = true
            break
        }
        // Final vowel of Italian inflections and silent English `e`
        // (`sessione`/`sessions` → `session`, `release`/`released` → `releas`).
        if stem.count >= 5, let last = stem.last, "aeio".contains(last) {
            stem.removeLast()
        }
        // `memory` and `memoria`/`memorie`/`memories` meet on `memori`.
        if stem.count >= 4, stem.last == "y" {
            stem.removeLast()
            stem.append("i")
        }
        if stripped, stem.count >= 4 {
            let characters = Array(stem)
            let last = characters[characters.count - 1]
            if last == characters[characters.count - 2], dedoubledConsonants.contains(last) {
                stem.removeLast()
            }
        }
        return stem
    }

    // MARK: ASCII stemmer

    /// `suffixRules` packed for byte matching: the last bytes of the token,
    /// read as one big-endian integer, are compared with the suffix under a
    /// mask. A token shorter than the suffix leaves zero bytes in the high
    /// positions of the integer, which never equal a (non-zero) suffix byte.
    private struct ASCIISuffixRule {
        let mask: UInt64
        let suffix: UInt64
        let length: Int
        let replacement: UInt64
        let replacementLength: Int
        let minimumStem: Int
        let isPluralEs: Bool
    }

    private struct ASCIIStemTables {
        let rules: [ASCIISuffixRule]
        /// Bit `n` is set when some suffix ends in the letter `a + n`: a token
        /// ending in any other byte cannot match a rule.
        let suffixLastLetters: UInt32
        /// Bit `n` is set when the letter `a + n` is in `dedoubledConsonants`.
        let dedoubledLetters: UInt32
        let longestSuffix: Int

        init(rules source: [(suffix: String, replacement: String, minimumStem: Int)], dedoubled: Set<Character>) {
            func pack(_ text: String) -> UInt64 {
                precondition(text.utf8.count <= 8 && text.utf8.allSatisfy { $0 < 0x80 })
                return text.utf8.reduce(0) { ($0 << 8) | UInt64($1) }
            }
            var lastLetters: UInt32 = 0
            var longest = 0
            rules = source.map { rule in
                let length = rule.suffix.utf8.count
                // The replacement is written over the suffix in place.
                precondition(length > 0 && rule.replacement.utf8.count <= length)
                if let last = rule.suffix.utf8.last, last >= 0x61, last <= 0x7A {
                    lastLetters |= 1 << UInt32(last - 0x61)
                }
                longest = max(longest, length)
                return ASCIISuffixRule(
                    mask: length == 8 ? .max : (1 << UInt64(8 * length)) - 1,
                    suffix: pack(rule.suffix),
                    length: length,
                    replacement: pack(rule.replacement),
                    replacementLength: rule.replacement.utf8.count,
                    minimumStem: rule.minimumStem,
                    isPluralEs: rule.suffix == "es"
                )
            }
            suffixLastLetters = lastLetters
            longestSuffix = longest
            var letters: UInt32 = 0
            for character in dedoubled {
                if let ascii = character.asciiValue, ascii >= 0x61, ascii <= 0x7A {
                    letters |= 1 << UInt32(ascii - 0x61)
                }
            }
            dedoubledLetters = letters
        }
    }

    private static let asciiStemTables = ASCIIStemTables(rules: suffixRules, dedoubled: dedoubledConsonants)

    /// `stem` on UTF-8 bytes. Returns nil when the token has a non-ASCII
    /// byte, which needs the `Character` rules; otherwise a token is only
    /// touched when it is made of letters (the length is at least four here).
    private static func stemASCII(token: String, bytes: UnsafeBufferPointer<UInt8>) -> String? {
        var allLetters = true
        for byte in bytes {
            if byte >= 0x80 { return nil }
            if (byte | 0x20) &- 0x61 >= 26 { allLetters = false }
        }
        guard allLetters, let source = bytes.baseAddress else { return token }
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: bytes.count) { buffer in
            guard let work = buffer.baseAddress else { return token }
            work.initialize(from: source, count: bytes.count)
            let length = stemLetters(work, count: bytes.count)
            let stemmed = UnsafeBufferPointer(start: work, count: length)
            return stemmed.elementsEqual(bytes) ? token : String(decoding: stemmed, as: UTF8.self)
        }
    }

    /// Stems, in place, `count` (at least four) ASCII letters in `bytes` and
    /// returns the new length. Same rules, in the same order, as
    /// `stemUnicode`: one suffix rule, the final vowel, `y` → `i`, and the
    /// undoing of a doubled consonant after a stripped suffix.
    private static func stemLetters(_ bytes: UnsafeMutablePointer<UInt8>, count: Int) -> Int {
        let tables = asciiStemTables
        var length = count
        var stripped = false

        let lastByte = bytes[length - 1]
        if lastByte >= 0x61, lastByte <= 0x7A, tables.suffixLastLetters & (1 << UInt32(lastByte - 0x61)) != 0 {
            var tail: UInt64 = 0
            for index in max(0, length - tables.longestSuffix)..<length {
                tail = (tail << 8) | UInt64(bytes[index])
            }
            for rule in tables.rules where tail & rule.mask == rule.suffix {
                let remaining = length - rule.length
                guard remaining >= rule.minimumStem else { continue }
                if rule.isPluralEs, !endsInPluralEsMarker(bytes, count: remaining) { continue }
                length = remaining
                for offset in 0..<rule.replacementLength {
                    let shift = UInt64(8 * (rule.replacementLength - 1 - offset))
                    bytes[length] = UInt8(truncatingIfNeeded: rule.replacement >> shift)
                    length += 1
                }
                stripped = true
                break
            }
        }
        // Final vowel of Italian inflections and silent English `e`.
        if length >= 5 {
            let last = bytes[length - 1]
            if last == 0x61 || last == 0x65 || last == 0x69 || last == 0x6F {  // a e i o
                length -= 1
            }
        }
        // `y` → `i`.
        if length >= 4, bytes[length - 1] == 0x79 {
            bytes[length - 1] = 0x69
        }
        if stripped, length >= 4 {
            let last = bytes[length - 1]
            if last == bytes[length - 2], last >= 0x61, last <= 0x7A,
               tables.dedoubledLetters & (1 << UInt32(last - 0x61)) != 0 {
                length -= 1
            }
        }
        return length
    }

    /// Whether the first `count` bytes end in one of `pluralEsEndings`
    /// (`s`, `x`, `z`, `ch`, `sh`).
    @inline(__always)
    private static func endsInPluralEsMarker(_ bytes: UnsafeMutablePointer<UInt8>, count: Int) -> Bool {
        guard count >= 1 else { return false }
        let last = bytes[count - 1]
        if last == 0x73 || last == 0x78 || last == 0x7A { return true }  // s x z
        guard last == 0x68, count >= 2 else { return false }  // h
        let previous = bytes[count - 2]
        return previous == 0x63 || previous == 0x73  // ch sh
    }

    // MARK: Token emission

    /// Accumulates the tokens of a text and owns the scratch buffers used to
    /// lower-case and stem ASCII words without intermediate strings.
    private struct TokenEmitter {
        var tokens: [String] = []
        /// The current word, lower-cased.
        private var lowered: UnsafeMutablePointer<UInt8>
        /// The token being stemmed.
        private var work: UnsafeMutablePointer<UInt8>
        private var capacity: Int

        init(expectedTokenCount: Int) {
            capacity = 64
            lowered = .allocate(capacity: 64)
            work = .allocate(capacity: 64)
            tokens.reserveCapacity(expectedTokenCount)
        }

        mutating func release() {
            lowered.deallocate()
            work.deallocate()
        }

        /// Emits the tokens of the word `bytes[start..<end]`: the whole word
        /// and, when it has camel-case humps, each segment.
        mutating func appendWord(
            _ bytes: UnsafeBufferPointer<UInt8>,
            from start: Int,
            to end: Int,
            hasNonASCII: Bool
        ) {
            let word = UnsafeBufferPointer(rebasing: bytes[start..<end])
            if hasNonASCII {
                appendUnicodeWord(word)
            } else {
                appendASCIIWord(word)
            }
        }

        /// The original `Character` pipeline. The word's bytes are exactly
        /// the concatenation of its characters, and re-segmenting them gives
        /// the same characters because the word starts and ends on grapheme
        /// boundaries.
        private mutating func appendUnicodeWord(_ word: UnsafeBufferPointer<UInt8>) {
            let text = String(decoding: word, as: UTF8.self)
            let characters = Array(text)
            let segments = MemoryTokenizer.camelSegments(characters)
            if segments.count > 1 {
                // Whole identifier plus each segment, all through the same
                // stemmer so `ZenCODE`, `ZENCODE` and `zencode` coincide.
                tokens.append(MemoryTokenizer.stem(text.lowercased()))
                for segment in segments {
                    tokens.append(MemoryTokenizer.stem(segment.lowercased()))
                }
            } else {
                tokens.append(MemoryTokenizer.stem(text.lowercased()))
            }
        }

        /// A word of ASCII letters and digits only, handled on bytes.
        private mutating func appendASCIIWord(_ word: UnsafeBufferPointer<UInt8>) {
            let count = word.count
            guard count > 0 else { return }
            reserve(count)
            for index in 0..<count {
                let byte = word[index]
                lowered[index] = MemoryTokenizer.isASCIIUppercase(byte) ? byte | 0x20 : byte
            }
            var humpIndex = nextHump(in: word, from: 1)
            appendToken(from: 0, to: count)
            guard humpIndex < count else { return }
            var start = 0
            while humpIndex < count {
                appendToken(from: start, to: humpIndex)
                start = humpIndex
                humpIndex = nextHump(in: word, from: humpIndex + 1)
            }
            appendToken(from: start, to: count)
        }

        /// The first index at or after `from` where a camel-case segment
        /// starts (same rule as `camelSegments`), or the word length.
        private func nextHump(in word: UnsafeBufferPointer<UInt8>, from: Int) -> Int {
            let count = word.count
            var index = from
            while index < count {
                let current = word[index]
                if MemoryTokenizer.isASCIIUppercase(current) {
                    let previous = word[index - 1]
                    if MemoryTokenizer.isASCIILowercase(previous) || MemoryTokenizer.isASCIIDigit(previous) {
                        return index
                    }
                    if MemoryTokenizer.isASCIIUppercase(previous),
                       index + 1 < count,
                       MemoryTokenizer.isASCIILowercase(word[index + 1]) {
                        return index
                    }
                }
                index += 1
            }
            return count
        }

        /// Stems and appends the lower-cased `lowered[start..<end]`.
        private mutating func appendToken(from start: Int, to end: Int) {
            let length = end - start
            var allLetters = true
            for index in 0..<length {
                let byte = lowered[start + index]
                work[index] = byte
                // Lower-cased letters are 0x61...0x7A, digits 0x30...0x39.
                if byte < 0x61 { allLetters = false }
            }
            var resultLength = length
            if allLetters, length >= 4 {
                resultLength = MemoryTokenizer.stemLetters(work, count: length)
            }
            tokens.append(String(decoding: UnsafeBufferPointer(start: work, count: resultLength), as: UTF8.self))
        }

        private mutating func reserve(_ needed: Int) {
            guard needed > capacity else { return }
            lowered.deallocate()
            work.deallocate()
            capacity = max(needed, capacity * 2)
            lowered = .allocate(capacity: capacity)
            work = .allocate(capacity: capacity)
        }
    }
}
