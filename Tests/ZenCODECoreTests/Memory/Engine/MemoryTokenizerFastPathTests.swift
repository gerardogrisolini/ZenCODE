//
//  MemoryTokenizerFastPathTests.swift
//  ZenCODECoreTests (memory engine)
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Equivalence coverage for the ASCII fast paths of `MemoryTokenizer`: the
//  optimized `tokens`, `camelSegments` and `stem` must return exactly what the
//  original Character-based implementation returned, for any input. The
//  original is kept below as a private reference, copied verbatim, and compared
//  on a curated corpus and on seeded pseudo-random strings.
//
//  Everything here is a pure function of its inputs and every test owns its
//  generator, so the suite is safe to run in parallel.
//

import Foundation
import Testing
@testable import ZenCODERuntime

// MARK: - Seeded generator

/// SplitMix64: tiny, fixed algorithm, so a seed always produces the same
/// corpus regardless of the Swift version.
private struct SeededGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }

    mutating func below(_ bound: Int) -> Int {
        Int(next() % UInt64(bound))
    }

    mutating func pick(_ array: [String]) -> String {
        array[below(array.count)]
    }
}

/// Inclusive scalar ranges that exercise every classification branch: ASCII,
/// Latin, combining marks, scripts, number forms, format characters, Prepend,
/// Hangul, regional indicators, emoji and variation selectors.
private let randomScalarRanges: [ClosedRange<UInt32>] = [
    0x00...0x7F, 0x00...0x7F, 0x41...0x5A, 0x61...0x7A, 0x30...0x39,
    0xA0...0xFF, 0x100...0x24F, 0x300...0x36F, 0x370...0x3FF, 0x400...0x4FF,
    0x600...0x6FF, 0x900...0x97F, 0x1100...0x11FF, 0x1C4...0x1CC, 0x2000...0x206F,
    0x20D0...0x20FF, 0x2150...0x218F, 0x2460...0x24FF, 0x2600...0x27BF, 0x3040...0x30FF,
    0x4E00...0x4E80, 0xAC00...0xAC80, 0xFE00...0xFE0F, 0xFF10...0xFF19, 0x1D400...0x1D450,
    0x1F1E6...0x1F1FF, 0x1F300...0x1F64F, 0x1F3FB...0x1F3FF,
]

private func randomScalar(_ generator: inout SeededGenerator) -> String {
    let range = randomScalarRanges[generator.below(randomScalarRanges.count)]
    let value = range.lowerBound + UInt32(generator.below(Int(range.upperBound - range.lowerBound) + 1))
    return Unicode.Scalar(value).map { String(Character($0)) } ?? "?"
}

private func randomASCIIWord(_ generator: inout SeededGenerator) -> String {
    let alphabets = [
        Array("abcdefghijklmnopqrstuvwxyz"), Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ"),
        Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"),
        Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"),
        Array("aeiosxzcdgnty"), Array("AaBbSsTt1"),
    ]
    let alphabet = alphabets[generator.below(alphabets.count)]
    let length = 1 + generator.below(10)
    var word = ""
    for _ in 0..<length { word.append(alphabet[generator.below(alphabet.count)]) }
    return word
}

/// One pseudo-random string: one to seven fragments, each from one of the
/// categories above or a random scalar, concatenated without separators so
/// that fragments also glue together into larger graphemes and words.
private func randomString(_ generator: inout SeededGenerator) -> String {
    var result = ""
    for _ in 0..<(1 + generator.below(7)) {
        switch generator.below(18) {
        case 0: result += generator.pick(TokenizerCorpus.asciiWords)
        case 1: result += generator.pick(TokenizerCorpus.camelWords)
        case 2, 3: result += randomASCIIWord(&generator)
        case 4: result += generator.pick(TokenizerCorpus.whitespace)
        case 5: result += generator.pick(TokenizerCorpus.italian)
        case 6: result += generator.pick(TokenizerCorpus.combining)
        case 7: result += generator.pick(TokenizerCorpus.emoji)
        case 8: result += generator.pick(TokenizerCorpus.otherScripts)
        case 9: result += generator.pick(TokenizerCorpus.unusualCase)
        case 10: result += generator.pick(TokenizerCorpus.nonASCIIDigits)
        case 11: result += generator.pick(TokenizerCorpus.suffixed)
        case 12: result += generator.pick(TokenizerCorpus.punctuation)
        case 13: result += generator.pick(TokenizerCorpus.prependAndFormat)
        case 14: result += generator.pick(TokenizerCorpus.separatedNames)
        case 15, 16: result += randomScalar(&generator)
        default: result += generator.pick(TokenizerCorpus.shortWords)
        }
    }
    return result
}

private func randomStrings(seed: UInt64, count: Int) -> [String] {
    var generator = SeededGenerator(seed: seed)
    return (0..<count).map { _ in randomString(&generator) }
}

// MARK: - Comparison helpers

/// Scalar-exact equality: `String ==` uses canonical equivalence, which would
/// hide a change from `"e\u{301}"` to `"\u{E9}"`.
private func identical(_ lhs: [String], _ rhs: [String]) -> Bool {
    lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0.unicodeScalars.elementsEqual($1.unicodeScalars) }
}

private func identical(_ lhs: String, _ rhs: String) -> Bool {
    lhs.unicodeScalars.elementsEqual(rhs.unicodeScalars)
}

private func scalars(_ text: String) -> String {
    "[" + text.unicodeScalars.map { "U+" + String($0.value, radix: 16, uppercase: true) }.joined(separator: " ") + "]"
}

private func scalars(_ texts: [String]) -> String {
    "[" + texts.map(scalars).joined(separator: ", ") + "]"
}

/// The pieces a stemmer or a segmenter sees in practice: the string itself,
/// its case variants, and its words cut the way `tokens` cuts them.
private func derivedWords(of text: String) -> [String] {
    var words = [text, text.lowercased(), text.uppercased()]
    var current = ""
    for character in text {
        if character.isLetter || character.isNumber {
            current.append(character)
        } else if !current.isEmpty {
            words.append(current)
            words.append(current.lowercased())
            current = ""
        }
    }
    if !current.isEmpty {
        words.append(current)
        words.append(current.lowercased())
    }
    words.append(contentsOf: ReferenceMemoryTokenizer.tokens(text))
    return words
}

/// Compares `tokens` on every string; returns up to five readable failures.
private func tokensFailures(_ strings: [String]) -> [String] {
    var failures: [String] = []
    for text in strings {
        let expected = ReferenceMemoryTokenizer.tokens(text)
        let actual = MemoryTokenizer.tokens(text)
        if !identical(expected, actual) {
            failures.append("tokens(\(scalars(text))): expected \(scalars(expected)), got \(scalars(actual))")
            if failures.count == 5 { break }
        }
    }
    return failures
}

/// Compares `stem` on every string and on the words derived from it.
private func stemFailures(_ strings: [String]) -> [String] {
    var failures: [String] = []
    for text in strings {
        for word in derivedWords(of: text) {
            let expected = ReferenceMemoryTokenizer.stem(word)
            let actual = MemoryTokenizer.stem(word)
            if !identical(expected, actual) {
                failures.append("stem(\(scalars(word))): expected \(scalars(expected)), got \(scalars(actual))")
                if failures.count == 5 { return failures }
            }
        }
    }
    return failures
}

/// Compares `camelSegments` on the characters of every string and on the
/// characters of the words derived from it.
private func camelSegmentsFailures(_ strings: [String]) -> [String] {
    var failures: [String] = []
    for text in strings {
        for word in derivedWords(of: text) {
            let characters = Array(word)
            let expected = ReferenceMemoryTokenizer.camelSegments(characters)
            let actual = MemoryTokenizer.camelSegments(characters)
            if !identical(expected, actual) {
                failures.append("camelSegments(\(scalars(word))): expected \(scalars(expected)), got \(scalars(actual))")
                if failures.count == 5 { return failures }
            }
        }
    }
    return failures
}

// MARK: - Tests

@Suite struct MemoryTokenizerFastPathTests {
    // MARK: Curated corpus

    @Test func curatedCorpusTokensMatchTheReference() {
        let failures = tokensFailures(TokenizerCorpus.curated)
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }

    @Test func curatedCorpusStemMatchesTheReference() {
        let failures = stemFailures(TokenizerCorpus.curated)
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }

    @Test func curatedCorpusCamelSegmentsMatchTheReference() {
        let failures = camelSegmentsFailures(TokenizerCorpus.curated)
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }

    /// Every curated string both alone and surrounded by ASCII and non-ASCII
    /// neighbours, so words and graphemes are cut at the fast-path boundaries.
    @Test func curatedCorpusInContextMatchesTheReference() {
        let contexts: [(String, String)] = [
            ("", " "), (" ", ""), ("a", "b"), ("A", "B"), ("1", "2"), ("\u{E8}", "\u{E8}"),
            ("e\u{301}", "e\u{301}"), ("\u{600}", "x"), ("x", "\u{301}"), ("\r", "\n"), ("_", "-"),
        ]
        var strings: [String] = []
        for text in TokenizerCorpus.curated {
            for (prefix, suffix) in contexts { strings.append(prefix + text + suffix) }
        }
        let failures = tokensFailures(strings)
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }

    /// A whole journal-like text joined with every kind of separator, so one
    /// call goes through every path at once and in sequence.
    @Test func curatedCorpusJoinedIntoOneTextMatchesTheReference() {
        for separator in [" ", "\n", "\r\n", "", "_", "\u{E8}"] {
            let text = TokenizerCorpus.curated.joined(separator: separator)
            #expect(
                identical(ReferenceMemoryTokenizer.tokens(text), MemoryTokenizer.tokens(text)),
                "joined with \(scalars(separator))"
            )
        }
    }

    // MARK: Seeded random strings

    @Test func randomStringsTokensMatchTheReference() {
        let failures = tokensFailures(randomStrings(seed: 0x5EED_0001, count: 6_000))
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }

    @Test func randomStringsStemMatchesTheReference() {
        let failures = stemFailures(randomStrings(seed: 0x5EED_0002, count: 2_500))
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }

    @Test func randomStringsCamelSegmentsMatchTheReference() {
        let failures = camelSegmentsFailures(randomStrings(seed: 0x5EED_0003, count: 2_500))
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }

    /// Strings made only of random ASCII scalars (controls, CR and LF included)
    /// and a few non-ASCII ones, to stress the grapheme boundaries around the
    /// ASCII runs.
    @Test func randomASCIIHeavyStringsMatchTheReference() {
        var generator = SeededGenerator(seed: 0x5EED_0004)
        let tail = ["", "\u{301}", "\u{E8}", "\u{600}", "\u{200D}", "\u{1F600}", "\u{FE0F}\u{20E3}"]
        var strings: [String] = []
        for _ in 0..<4_000 {
            var text = ""
            for _ in 0..<(1 + generator.below(14)) {
                switch generator.below(10) {
                case 0: text += generator.pick(tail)
                case 1: text += "\r\n"
                default:
                    let value = UInt8(generator.below(128))
                    text.unicodeScalars.append(Unicode.Scalar(value))
                }
            }
            strings.append(text)
        }
        let failures = tokensFailures(strings)
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }

    // MARK: ASCII classification

    /// Every ASCII scalar, alone and inside words, next to ASCII and non-ASCII
    /// neighbours: `isLetter`, `isNumber`, `isUppercase` and `isLowercase` of an
    /// ASCII `Character` must agree with the byte ranges.
    @Test func everyASCIIScalarClassifiesLikeTheReference() {
        var strings: [String] = []
        for value in UInt8(0)...UInt8(127) {
            let character = String(Character(Unicode.Scalar(value)))
            for template in [
                "\(character)", "a\(character)b", "A\(character)B", "ab\(character)Cd", "Ab\(character)cD",
                "1\(character)2", "x1\(character)Y", "\(character)\(character)", "\u{E9}\(character)\u{E8}",
                "e\u{301}\(character)a", "\(character)\u{301}", "a\(character)\u{301}", "\(character)\u{E8}",
                "\u{E8}\(character)", "\(character)ABc", "ABc\(character)", "ab\(character)ab\(character)Ab",
            ] {
                strings.append(template)
            }
        }
        let failures = tokensFailures(strings)
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }

    /// `camelSegments` on every pair of ASCII characters (including the single
    /// `"\r\n"` character) and on triples around a representative set.
    @Test func camelSegmentsOnAllASCIIPairsAndTriplesMatchTheReference() {
        var characters: [Character] = (UInt8(0)...UInt8(127)).map { Character(Unicode.Scalar($0)) }
        characters.append("\r\n")
        let around: [Character] = ["a", "A", "z", "Z", "0", "9", "_", " ", "\u{E8}", "\u{C8}", "\u{B2}", "\u{1C5}", "\r\n"]
        var failures: [String] = []
        func check(_ word: [Character]) {
            guard failures.count < 5 else { return }
            let expected = ReferenceMemoryTokenizer.camelSegments(word)
            let actual = MemoryTokenizer.camelSegments(word)
            if !identical(expected, actual) {
                failures.append("camelSegments(\(scalars(String(word)))): expected \(scalars(expected)), got \(scalars(actual))")
            }
        }
        for first in characters {
            for second in characters { check([first, second]) }
        }
        for first in around {
            for middle in characters {
                for last in around { check([first, middle, last]) }
            }
        }
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }

    // MARK: Stemmer

    /// Every suffix rule, near misses and doubled consonants, over many stems
    /// and in three letter cases.
    @Test func stemSuffixMatrixMatchesTheReference() {
        let suffixes = [
            "azioni", "azione", "ations", "ation", "zioni", "zione", "tions", "tion", "ating", "ated", "ates", "ate",
            "ati", "ato", "ata", "ings", "ing", "ies", "ed", "es", "s", "e", "i", "a", "o", "y", "ie", "ye", "ss",
            "ches", "shes", "xes", "zes", "ses", "ees", "ied", "ying", "ys", "", "1", "s1", "\u{E8}", "e\u{301}s",
        ]
        let stems = [
            "", "a", "ab", "abc", "abcd", "stabiliz", "stabilizz", "valid", "test", "memor", "memori", "commit",
            "committ", "stop", "stopp", "pass", "call", "stuff", "cach", "fix", "class", "dish", "box", "buzz",
            "bus", "gas", "pr", "tr", "cit", "stor", "quer", "mov", "plann", "mapp", "bugg", "grammi", "sess",
            "ss", "xx", "zz", "tt", "cc", "dd", "ll", "ff", "bb", "gg", "mm", "nn", "pp", "rr", "vv", "aa", "ee",
            "abee", "abll", "abss", "abff", "abzz", "abtt", "abvv", "releas", "releasee", "creat", "operat",
        ]
        var words: [String] = []
        for stem in stems {
            for suffix in suffixes {
                let word = stem + suffix
                words.append(word)
                words.append(word.uppercased())
                words.append(word.prefix(1).uppercased() + word.dropFirst())
            }
        }
        var failures: [String] = []
        for word in words {
            let expected = ReferenceMemoryTokenizer.stem(word)
            let actual = MemoryTokenizer.stem(word)
            if !identical(expected, actual) {
                failures.append("stem(\(scalars(word))): expected \(scalars(expected)), got \(scalars(actual))")
                if failures.count == 5 { break }
            }
        }
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }

    /// Random ASCII letter strings biased toward the characters of the suffix
    /// rules, in every length around the thresholds (3, 4, 5).
    @Test func randomASCIILetterStemsMatchTheReference() {
        var generator = SeededGenerator(seed: 0x5EED_0005)
        let alphabet = Array("aeioysxzcdgnthbmprvlfAEIOYSXZCDGNTHW")
        var failures: [String] = []
        for _ in 0..<6_000 {
            var word = ""
            for _ in 0..<(1 + generator.below(9)) { word.append(alphabet[generator.below(alphabet.count)]) }
            let expected = ReferenceMemoryTokenizer.stem(word)
            let actual = MemoryTokenizer.stem(word)
            if !identical(expected, actual) {
                failures.append("stem(\(scalars(word))): expected \(scalars(expected)), got \(scalars(actual))")
                if failures.count == 5 { break }
            }
        }
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }

    // MARK: Documented behaviour and large inputs

    /// The examples of the type documentation, so the oracle itself is
    /// anchored to the contract and not only to a copy of the code.
    @Test func documentedExamplesKeepTheirTokens() {
        #expect(MemoryTokenizer.stem("tests") == "test")
        #expect(MemoryTokenizer.stem("testing") == "test")
        for word in ["validated", "validation", "validazione", "validata"] {
            #expect(MemoryTokenizer.stem(word) == "valid", "\(word)")
        }
        for word in ["memory", "memories", "memoria"] {
            #expect(MemoryTokenizer.stem(word) == "memori", "\(word)")
        }
        #expect(MemoryTokenizer.stem("stabilize") == "stabiliz")
        #expect(MemoryTokenizer.stem("stabilizzati") == "stabiliz")
        #expect(MemoryTokenizer.stem("committed") == "commit")
        #expect(MemoryTokenizer.stem("caches") == "cach")
        #expect(MemoryTokenizer.stem("notes") == "note")

        #expect(
            MemoryTokenizer.tokens("AgentCoreSessionRunner")
                == ["agentcoresessionrunner", "agent", "core", "session", "runner"]
        )
        #expect(MemoryTokenizer.tokens("HTTPServer") == ["httpserver", "http", "server"])
        #expect(MemoryTokenizer.tokens("ZenCODE") == ["zencod", "zen", "code"])
        #expect(MemoryTokenizer.tokens("ZENCODE") == ["zencod"])
        #expect(MemoryTokenizer.tokens("zencode") == ["zencod"])
        #expect(
            MemoryTokenizer.tokens("Testing validated sessions: caches") == ["test", "valid", "session", "cach"]
        )
        #expect(MemoryTokenizer.tokens("") == [])
        #expect(MemoryTokenizer.tokens(" \t\r\n.,;") == [])
    }

    /// Large inputs: a very long ASCII word, a very long non-ASCII word, and a
    /// long mixed text, cut at every fast-path boundary.
    @Test func largeInputsMatchTheReference() {
        let longASCIIWord = String(repeating: "AbcDEFghi1Jkl", count: 1_500)
        let longAccentedWord = String(repeating: "perch\u{E9}Quindi", count: 1_000)
        let longLowercase = String(repeating: "stabilizzati", count: 2_000)
        var generator = SeededGenerator(seed: 0x5EED_0006)
        var mixed = ""
        for _ in 0..<1_200 {
            mixed += randomString(&generator)
            mixed += generator.below(2) == 0 ? " " : "\n"
        }
        for text in [longASCIIWord, longAccentedWord, longLowercase, mixed] {
            #expect(identical(ReferenceMemoryTokenizer.tokens(text), MemoryTokenizer.tokens(text)))
            #expect(identical(ReferenceMemoryTokenizer.stem(text), MemoryTokenizer.stem(text)))
            let characters = Array(text)
            #expect(
                identical(
                    ReferenceMemoryTokenizer.camelSegments(characters),
                    MemoryTokenizer.camelSegments(characters)
                )
            )
        }
    }
}
