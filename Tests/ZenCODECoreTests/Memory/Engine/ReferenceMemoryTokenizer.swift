//
//  ReferenceMemoryTokenizer.swift
//  ZenCODECoreTests (memory engine)
//
//  Created by Gerardo Grisolini on 12/12/26.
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
enum ReferenceMemoryTokenizer {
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

enum TokenizerCorpus {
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
