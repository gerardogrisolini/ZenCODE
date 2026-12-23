//
//  MemoryTokenizer+TokenEmitter.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 19/10/26.
//

import Foundation

extension MemoryTokenizer {
    // MARK: Token emission

    /// Accumulates the tokens of a text and owns the scratch buffers used to
    /// lower-case and stem ASCII words without intermediate strings.
    struct TokenEmitter {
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
