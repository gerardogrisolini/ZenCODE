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

// MARK: - Reference implementation

/// The tokenizer as it was before the ASCII fast paths: `Character`
/// properties for every character and `String` operations for every stem.
/// Copied verbatim from the previous `MemoryTokenizer` (only the type name
/// differs). Do not "improve" it: it is the oracle the fast paths are compared
/// against.
private enum ReferenceMemoryTokenizer {
    static func tokens(_ text: String) -> [String] {
        var tokens: [String] = []
        var word: [Character] = []
        func flush() {
            guard !word.isEmpty else { return }
            let segments = camelSegments(word)
            if segments.count > 1 {
                // Whole identifier plus each segment, all through the same
                // stemmer so `ZenCODE`, `ZENCODE` and `zencode` coincide.
                tokens.append(stem(String(word).lowercased()))
                for segment in segments {
                    tokens.append(stem(segment.lowercased()))
                }
            } else {
                tokens.append(stem(String(word).lowercased()))
            }
            word.removeAll(keepingCapacity: true)
        }
        for character in text {
            if character.isLetter || character.isNumber {
                word.append(character)
            } else {
                flush()
            }
        }
        flush()
        return tokens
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
            let previous = word[index - 1]
            guard current.isUppercase else { continue }
            let humpAfterLower = previous.isLowercase || previous.isNumber
            let acronymEnd = previous.isUppercase
                && index + 1 < word.count
                && word[index + 1].isLowercase
            if humpAfterLower || acronymEnd {
                segments.append(String(word[start..<index]))
                start = index
            }
        }
        segments.append(String(word[start...]))
        return segments
    }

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
}

// MARK: - Corpus

private enum TokenizerCorpus {
    /// Plain ASCII prose and technical words, every stemmer rule included.
    static let asciiWords: [String] = [
        "memory", "Memory", "MEMORY", "memories", "recall", "tokenizer", "agent", "Agent", "AGENT",
        "testing", "tests", "test", "tested", "validated", "validation", "validate", "validates",
        "stabilize", "stabilized", "released", "release", "session", "sessions", "sessione",
        "the", "quick", "brown", "fox", "jumps", "over", "lazy", "dog", "Hello", "World",
        "x", "X", "a", "I", "go", "no", "yes", "api", "URL", "uri",
        "utf8", "base64", "sha256", "v2", "x1", "1x", "007", "12345", "3d", "h264", "ipv6",
        "running", "stopped", "added", "called", "passed", "stuffed", "mapped", "dropped",
        "calls", "pass", "buzz", "fuzzy", "memoria", "memorie", "azione", "azioni", "creazione",
        "operations", "operation", "creating", "created", "creates", "create",
    ]

    /// camelCase, PascalCase, acronyms and humps next to digits.
    static let camelWords: [String] = [
        "HTTPServer", "AgentCoreSessionRunner", "ZenCODE", "ZENCODE", "zencode", "Zencode",
        "parseURL2Go", "base64Encode", "XMLHttpRequest", "getHTTPResponseCode", "iOS", "macOS",
        "ABc", "AB", "aB", "aBC", "ABC", "abC", "a1B", "A1b", "A1B", "1A", "a1", "aA", "Aa",
        "HTTPServer2", "SSLCertificate", "TCPIPStack", "myXMLParser", "someID", "userID42Name",
        "MemoryTokenizer", "camelSegments", "isUppercase", "TestsValidated", "ReleasedSessions",
        "AAAAbbbb", "ABCDefGHIjk", "aBcDeFgH", "Z", "ZZ", "ZZZ", "zZ", "Zz", "ZzZz", "NASA",
    ]

    /// snake, kebab, dotted names, paths and punctuation-joined words.
    static let separatedNames: [String] = [
        "snake_case_name", "kebab-case-name", "dotted.name.here", "SCREAMING_SNAKE_CASE",
        "Sources/ZenCODERuntime/Memory/Engine/MemoryTokenizer.swift", "MemoryTokenizer.tokens(_:)",
        "--flag=value", "key: value; other", "a_b-c.d/e\\f", "foo::bar<Baz>", "user@example.com",
        "https://example.com/path?query=1&b=2#frag", "v1.2.3-beta+build.5", "__init__", "_x_", "-x-",
    ]

    /// Italian with accents, precomposed and decomposed.
    static let italian: [String] = [
        "validazione", "validata", "validati", "validato", "\u{E8}", "\u{C8}", "perch\u{E9}",
        "perche\u{301}", "\u{C8}STATO", "\u{E8}stato", "pi\u{F9}", "gi\u{E0}", "cos\u{EC}", "pu\u{F2}",
        "citt\u{E0}", "Citt\u{E0}", "universit\u{E0}", "stabilizzati", "stabilizzato", "stabilizzata",
        "Sessione", "sessioni", "caff\u{E8}", "\u{C0}\u{C8}\u{CC}\u{D2}\u{D9}", "\u{E0}\u{E8}\u{EC}\u{F2}\u{F9}",
        "l'\u{E8}", "un'altra", "dell'azione", "pi\u{F9}Grande", "perch\u{E9}Quindi", "Quindi\u{C8}",
        "ValidazioneDell\u{C8}vento", "memoria\u{E8}", "\u{E8}memoria", "perch\u{E9}memoria",
    ]

    /// Letters with combining marks and stray combining marks.
    static let combining: [String] = [
        "e\u{301}", "E\u{301}", "E\u{301}xample", "re\u{301}sume\u{301}", "a\u{300}b", "A\u{308}",
        "n\u{303}", "\u{301}", "\u{301}abc", "abc\u{301}", "cafe\u{301}s", "Ae\u{301}Bc",
        "e\u{301}\u{302}", "o\u{308}\u{301}x", "1\u{301}", "a1\u{301}b", "\u{301}\u{301}",
        "Te\u{301}sts", "validazione\u{301}", "e\u{301}e\u{301}e\u{301}e\u{301}", "ab\u{20DD}c",
        "i\u{307}", "I\u{307}stanbul", "\u{130}stanbul", "\u{212A}elvin", "\u{212B}ngstr\u{F6}m",
    ]

    /// Line breaks, tabs and other separators.
    static let whitespace: [String] = [
        " ", "  ", "\t", "\n", "\r", "\r\n", "\n\r", "\r\n\r\n", "\u{A0}", "\u{2028}", "\u{3000}",
        "line one\r\nline two", "a\r\nb", "ab\r\n\r\ncd", "\r\nabc", "abc\r\n", "\u{E9}\r\n\u{E8}",
        "e\u{301}\r\n", "a\tb\tc", "tab\tseparated\tvalues", "x\ry", "x\ny", "\u{0}", "\u{7F}", "\u{1B}[0m",
    ]

    /// Emoji, ZWJ sequences, keycaps, flags and symbols.
    static let emoji: [String] = [
        "\u{1F600}", "ok\u{1F44D}tests", "\u{1F44D}\u{1F3FD}", "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} family",
        "\u{1F1EE}\u{1F1F9} italia", "\u{1F1EE}\u{1F1F9}\u{1F1EB}\u{1F1F7}", "\u{1F1EE}", "\u{1F1EE}\u{1F1F9}\u{1F1EB}",
        "1\u{FE0F}\u{20E3}", "#\u{FE0F}\u{20E3}x", "a1\u{FE0F}\u{20E3}b", "*\u{FE0F}\u{20E3}", "0\u{20E3}",
        "\u{1F3F3}\u{FE0F}\u{200D}\u{1F308}flag", "\u{A9}\u{AE}\u{2122}", "x\u{200D}y", "x\u{200D}", "\u{200D}x",
        "\u{2192}", "\u{2014}", "\u{201C}quoted\u{201D}", "\u{2026}", "\u{2022} bullet", "\u{2713} done",
        "a\u{FE0F}", "9\u{FE0F}", "\u{263A}\u{FE0F}ab", "\u{1F9D1}\u{200D}\u{1F4BB}code",
    ]

    /// Greek, Cyrillic, CJK, Hangul, kana, Arabic and Devanagari words.
    static let otherScripts: [String] = [
        "\u{395}\u{3BB}\u{3BB}\u{3B7}\u{3BD}\u{3B9}\u{3BA}\u{3AC}", "\u{39F}\u{394}\u{3A5}\u{3A3}\u{3A3}\u{395}\u{3A5}\u{3A3}",
        "\u{3A3}\u{3AF}\u{3C3}\u{3C5}\u{3C6}\u{3BF}\u{3C2}", "\u{3C3}\u{3B1}\u{3C2}", "\u{391}\u{3A3}",
        "\u{41F}\u{440}\u{438}\u{432}\u{435}\u{442} \u{43C}\u{438}\u{440}", "\u{41F}\u{440}\u{438}\u{432}\u{435}\u{442}\u{41C}\u{438}\u{440}",
        "\u{41F}\u{420}\u{418}\u{412}\u{415}\u{422}", "\u{401}\u{43B}\u{43A}\u{430}",
        "\u{65E5}\u{672C}\u{8A9E}\u{306E}\u{30C6}\u{30B9}\u{30C8}", "\u{6F22}\u{5B57}", "\u{D55C}\u{AD6D}\u{C5B4}",
        "\u{3072}\u{3089}\u{304C}\u{306A}\u{30AB}\u{30BF}\u{30AB}\u{30CA}", "\u{1112}\u{1161}\u{11AB}",
        "\u{645}\u{631}\u{62D}\u{628}\u{627}", "\u{928}\u{92E}\u{938}\u{94D}\u{924}\u{947}", "\u{E2D}\u{E32}\u{E2B}\u{E32}\u{E23}",
    ]

    /// Titlecase letters and characters whose case mapping is unusual.
    static let unusualCase: [String] = [
        "\u{1C5}", "\u{1C5}ungla", "\u{1C8}", "\u{1CB}", "\u{1F2}", "a\u{1C5}b", "\u{1C5}\u{1C5}",
        "\u{1C4}", "\u{1C6}", "\u{DF}", "Stra\u{DF}e", "STRA\u{1E9E}E", "\u{FB01}le", "\u{FB03}x",
        "\u{149}", "\u{1F0}", "\u{390}", "\u{1E9E}", "\u{2160}", "\u{2170}", "\u{24B6}", "\u{24D0}",
        "\u{1D400}\u{1D41A}", "\u{AA}", "\u{BA}", "\u{2C6F}\u{250}",
    ]

    /// Numbers that are not ASCII digits (`isNumber`, not `isLetter`).
    static let nonASCIIDigits: [String] = [
        "x\u{B2}", "\u{B2}", "\u{B3}y", "\u{2460}\u{2461}", "\u{2167}", "\u{661}\u{662}\u{663}",
        "\u{967}\u{968}\u{969}", "test\u{663}", "\u{BD}", "a\u{663}B", "\u{663}A\u{664}b", "\u{FF11}\u{FF12}",
        "\u{2155}", "a\u{BD}b", "Ab\u{B2}Cd", "\u{3007}", "\u{4E94}", "\u{216B}x", "Test\u{FF14}Case",
    ]

    /// Prepend characters, which swallow the following ASCII scalar into a
    /// single grapheme, and other format characters.
    static let prependAndFormat: [String] = [
        "\u{600}", "\u{600}abc", "x\u{600}abc", "\u{600}\u{600}a", "\u{600}1", "\u{600}A", "\u{600}\n", "\u{600}\r\n",
        "\u{110BD}a", "\u{6DD}9", "a\u{600}", "ab\u{600}Cd", "\u{200B}a", "a\u{200B}b", "\u{FEFF}a", "\u{AD}a",
        "\u{200E}x", "\u{2060}y", "\u{D4E}x",
    ]

    /// Punctuation and symbols that are neither letters nor numbers.
    static let punctuation: [String] = [
        "!", "?", ".", ",", ";", ":", "_", "-", "/", "\\", "(", ")", "[", "]", "{", "}", "<", ">", "=", "+", "*",
        "&", "%", "$", "#", "@", "^", "~", "`", "'", "\"", "|", "...", "---", "(){}[]", "!!!", "-_-",
        "\u{2014}", "\u{2018}", "\u{BB}", "\u{BF}", "\u{20AC}", "\u{A7}",
    ]

    /// Words around the suffix rules: `es`, `ies`, `s`, `ed`, `ing`, `ation`,
    /// `azione`, doubled consonants and the final-vowel rule.
    static let suffixed: [String] = [
        "committed", "stabilizzati", "dropped", "planned", "stopped", "running", "mapping", "bugged", "grammi",
        "caches", "fixes", "classes", "boxes", "buzzes", "dishes", "notes", "files", "memories", "queries",
        "stories", "series", "movies", "ties", "pies", "aies", "yes", "bies", "tries", "cities", "bus", "gas",
        "ies", "es", "s", "ss", "xs", "ys", "ing", "ed", "ate", "ati", "ato", "ata", "tion", "tions", "azione",
        "zione", "zioni", "azioni", "ation", "ations", "ating", "ated", "ates", "ings", "ings", "sing", "king",
        "bed", "red", "shed", "used", "uses", "oss", "pass", "passes", "message", "messages", "image", "images",
        "memory", "history", "histories", "city", "easy", "easier", "happy", "happily", "ruby", "toy", "toys",
        "ate1", "tests2", "file_", "abbb", "abcc", "abzz", "abdd", "abll", "abss", "abff", "abee", "abaa",
        "abcdefghijklmnopqrstuvwxyz", "ABCDEFGHIJKLMNOPQRSTUVWXYZ",
    ]

    /// Words shorter than four characters, which the stemmer never touches.
    static let shortWords: [String] = [
        "a", "ab", "abc", "abcd", "the", "is", "es", "ies", "ing", "ed", "s", "ss", "\u{E8}", "\u{E8}s", "e\u{301}",
        "\u{E9}\u{E9}\u{E9}", "\u{E9}\u{E9}\u{E9}\u{E9}", "ab\u{E9}", "ab\u{E9}s", "abc\u{E9}", "ie\u{301}s",
    ]

    /// Devanagari SpacingMark (U+903, U+93E) glued to an ASCII letter, and
    /// Indian conjuncts (consonant + virama + consonant, U+915 U+94D U+937)
    /// next to ASCII: they decide where a grapheme, hence a word, ends.
    static let spacingMarkAndConjuncts: [String] = [
        "a\u{903}b", "ka\u{93E}x", "ab\u{915}\u{94D}\u{937}cd", "x\u{915}\u{94D}",
        "A\u{903}B", "1\u{93E}2", "a\u{93E} b", "\u{903}a", "ab\u{93E}",
        "x\u{915}\u{94D}\u{937}", "\u{915}\u{94D}\u{937}ab", "Ab\u{915}\u{94D}Cd", "ab\u{94D}cd",
    ]

    /// Strings with nothing to tokenize.
    static let degenerate: [String] = [
        "", " ", "   ", "!!!", "...", "-_-", "(){}[]", "\u{2014}", "\u{2026}", "\n", "\r\n", "\t", "\u{1F600}\u{1F600}",
        "\u{301}", "\u{200D}", "\u{FE0F}",
    ]

    /// Longer lines that look like journal entries, mixing everything.
    static let paragraphs: [String] = [
        "Summary: the AgentCoreSessionRunner validated 12 sessions; HTTPServer returned 200 OK (see Docs/memory.md).",
        "Stato: la validazione \u{E8} stabilizzata e perch\u{E9} il recall tokenizza 473 voci, pi\u{F9} velocemente → ok.",
        "Next: fix ZenCODE e\u{301}xample caches, run `swift test --filter MemoryEngineTests` — then re-validate.",
        "Timestamp: 2026-12-12 17:23 Europe/Rome\r\nUpdated: 2026-12-12\r\n\r\nState:\r\n- bug: DirectExecJobOutputReader",
        "\u{1F680} Release 8.2.0 \u{2713}: stabilizzati i test, \u{3053}\u{3093}\u{306B}\u{3061}\u{306F}, \u{41F}\u{440}\u{438}\u{432}\u{435}\u{442}, \u{3B3}\u{3B5}\u{3B9}\u{3B1} \u{3C3}\u{3BF}\u{3C5}, 1\u{FE0F}\u{20E3}2\u{FE0F}\u{20E3}.",
        "snake_case_identifier kebab-case-identifier dotted.identifier.name PascalCaseIdentifier camelCaseIdentifier",
        "Prima di tutto: l'utente ha chiesto di verificare che i committed changes siano stabilizzati e testati.",
    ]

    static let curated: [String] = asciiWords + camelWords + separatedNames + italian + combining + whitespace
        + emoji + otherScripts + unusualCase + nonASCIIDigits + prependAndFormat + punctuation + suffixed
        + shortWords + spacingMarkAndConjuncts + degenerate + paragraphs
        // Combinations: neighbours of different categories inside one word and
        // across separators.
        + [
            "HTTPServer\u{E8}Runner", "Runner\u{C8}Core", "agent\u{E8}Core", "\u{E8}HTTPServer", "\u{C8}HTTPServer",
            "ZenCODE\u{301}", "Zen\u{301}CODE", "e\u{301}HTTPServer", "HTTP\u{C8}Server", "HTTP\u{E8}rver",
            "ab\u{663}Cd", "ab\u{B2}Cd", "AB\u{B2}cd", "1\u{FE0F}\u{20E3}abc", "abc1\u{FE0F}\u{20E3}Def",
            "Test\u{1F44D}Case", "Test\u{1F468}\u{200D}\u{1F469}Case", "Mem\u{1C5}ory", "MEM\u{1C5}ory",
            "tests\u{E8}", "\u{E8}tests", "testing\u{E9}", "caches\u{E8}", "memories\u{301}", "ies\u{301}",
            "\r\nZenCODE\r\n", "\r\n\u{E8}\r\n", "A\r\nB", "a\u{301}\r\nb", "a\r\n\u{301}b", "\u{301}\r\nb",
        ]
}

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
