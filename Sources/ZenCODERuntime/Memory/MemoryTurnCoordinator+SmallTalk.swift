//
//  MemoryTurnCoordinator+SmallTalk.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 23/12/26.
//
//  Recognizes the prompts automatic recall has nothing to look up for.
//

import Foundation

extension MemoryTurnCoordinator {
    /// Whether `prompt` is nothing but small talk, in Italian or English: a
    /// greeting or a farewell ("Ciao, come va?", "Good morning, everyone!"), or
    /// one of the fixed ``confirmations`` ("ok", "procedi").
    ///
    /// The check is conservative: a recall that was not needed costs a little
    /// time, one that is missing costs context. The whole prompt must therefore
    /// be made of known phrases, so one more word ("Ciao, come va il build?") is
    /// enough to recall. Only case, accents, emoji, commas and the punctuation
    /// that ends a word are ignored: any other symbol makes the word an
    /// identifier (`hello.py`, `/ok`, `` `ciao` ``, `hi-res`).
    static func isSmallTalk(_ prompt: String) -> Bool {
        guard prompt.utf8.count <= maximumSmallTalkBytes else {
            return false
        }
        let words = smallTalkWords(of: prompt)
        guard !words.isEmpty else {
            return false
        }
        if confirmations.contains(words.joined(separator: " ")) {
            return true
        }

        let folded = words.map {
            $0.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        }
        var greets = false
        var index = 0
        while index < folded.count {
            // The longest phrase first: "how are you doing" before "how are you".
            let longest = min(maximumPhraseWords, folded.count - index)
            var matched = 0
            for length in stride(from: longest, through: 1, by: -1) {
                let phrase = folded[index..<(index + length)].joined(separator: " ")
                if greetings.contains(phrase) {
                    greets = true
                    matched = length
                    break
                }
                if greetingCompanions.contains(phrase) {
                    matched = length
                    break
                }
            }
            guard matched > 0 else {
                return false
            }
            index += matched
        }
        return greets
    }

    /// Longer prompts are never small talk, and are not split into words.
    private static let maximumSmallTalkBytes = 160

    /// Confirmations, only as the whole prompt. The list is closed on purpose;
    /// words that are also code or commands (`continue`, `next`, `go`) stay out
    /// of it.
    private static let confirmations: Set<String> = [
        "ok", "okay", "sì", "si", "procedi", "continua", "grazie", "thank you", "yes",
    ]

    /// Phrases that make a prompt a greeting, without accents.
    private static let greetings: Set<String> = [
        "ciao", "ehi", "salve", "buongiorno", "buon giorno", "buondi", "buon di",
        "buon pomeriggio", "buonasera", "buona sera", "buonanotte", "buona notte",
        "buona giornata", "buona serata", "arrivederci", "a presto", "a domani",
        "come va", "come stai", "come sta", "come state",
        "hi", "hello", "hey", "good morning", "good afternoon", "good evening",
        "good night", "goodbye", "bye", "see you", "see you later", "see you soon",
        "see you tomorrow",
        "how are you", "how are you doing", "how is it going", "how's it going",
    ]

    /// Phrases that may come with a greeting but are not one by themselves.
    private static let greetingCompanions: Set<String> = [
        "a tutti", "di nuovo", "oggi", "tutto bene", "tutto ok",
        "piacere di conoscerti",
        "there", "all", "everyone", "again", "today", "what's up",
        "nice to meet you",
    ]

    private static let maximumPhraseWords = 4

    /// The lowercased words of `text`, split on white space, commas and emoji,
    /// without the punctuation that ends them. Every other symbol stays in its
    /// word.
    private static func smallTalkWords(of text: String) -> [String] {
        text.precomposedStringWithCanonicalMapping
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .lowercased()
            .split { $0.isWhitespace || $0 == "," || isEmoji($0) }
            .compactMap { word in
                var word = word
                while let last = word.last, ".!?…;".contains(last) {
                    word.removeLast()
                }
                return word.isEmpty ? nil : String(word)
            }
    }

    /// Whether `character` is drawn as an emoji. Digits and the other ASCII
    /// characters that can start one are not.
    private static func isEmoji(_ character: Character) -> Bool {
        guard let first = character.unicodeScalars.first, !first.isASCII else {
            return false
        }
        return first.properties.isEmojiPresentation
            || (first.properties.isEmoji && character.unicodeScalars.contains("\u{FE0F}"))
    }
}
