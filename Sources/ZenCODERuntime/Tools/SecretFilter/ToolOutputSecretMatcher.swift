//
//  ToolOutputSecretMatcher.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 31/12/26.
//
//  The search for the exact values of the known secrets in the output of a tool.
//

import Foundation

/// Finds the exact values of a set of secrets, and the forms an ordinary read
/// gives them (``forms(of:)``), and replaces them with ``placeholder``. It
/// recognizes nothing else: a text without one of them stays as it is.
///
/// A class, so that describing it, or what holds it, never prints a secret.
final class ToolOutputSecretMatcher: Sendable {
    static let placeholder = "[redacted by ZenCODE]"

    /// The shortest value taken for a secret, in bytes. The keys and tokens the
    /// providers issue are much longer. What is shorter is what local servers get
    /// because they ask for some key (`ollama`, `lm-studio`, `not-needed`): words
    /// of ordinary text and code, which must not change.
    static let minimumSecretByteCount = 12

    /// The shortest beginning of a secret that is held back where an output is
    /// cut (``excerpt(of:in:isComplete:)``). Shorter ones are the fixed prefix
    /// of a kind of key (`sk-ant-`), or a chance.
    static let minimumFragmentByteCount = 8

    /// How many bytes before a position can belong to a secret that ends after it.
    let longestPatternByteCount: Int

    private let patterns: [[UInt8]]

    // The search is Wu and Manber's: a window as long as the shortest pattern
    // moves along the text, and the block of three bytes at its end tells how far
    // it can jump without missing a pattern. Most of the text is never read,
    // however many the patterns are.
    private static let blockLength = 3
    private static let maximumWindowLength = 64
    private let windowLength: Int
    /// How far the window can move, by the hash of its last block.
    private let shifts: [UInt8]
    /// The patterns whose window ends with a block, by the hash of the block:
    /// the ones to compare where the window cannot move.
    private let candidates: [Int: [Int]]

    init(secrets: Set<String>) {
        let patterns = Array(Set(secrets.flatMap(Self.forms(of:))))
        let windowLength = min(patterns.map(\.count).min() ?? 0, Self.maximumWindowLength)
        let farthest = max(windowLength - Self.blockLength + 1, 0)
        var shifts = patterns.isEmpty ? [] : [UInt8](repeating: UInt8(farthest), count: 1 << 16)
        var candidates: [Int: [Int]] = [:]
        for (index, pattern) in patterns.enumerated() {
            for end in (Self.blockLength - 1)..<windowLength {
                let block = Self.block(pattern[end - 2], pattern[end - 1], pattern[end])
                let shift = windowLength - 1 - end
                shifts[block] = min(shifts[block], UInt8(shift))
                if shift == 0 { candidates[block, default: []].append(index) }
            }
        }
        self.patterns = patterns
        self.windowLength = windowLength
        self.shifts = shifts
        self.candidates = candidates
        longestPatternByteCount = patterns.map(\.count).max() ?? 0
    }

    // MARK: - Replacing

    /// `text` without the secrets: the same string when it has none.
    func redact(_ text: String) -> String {
        guard !patterns.isEmpty else { return text }
        var searched = text
        return searched.withUTF8 { bytes in
            let matches = matches(in: bytes)
            guard !matches.isEmpty else { return nil }
            return String(decoding: Self.data(of: bytes, in: 0..<bytes.count, hiding: matches), as: UTF8.self)
        } ?? text
    }

    /// The text of the whole `output` for one that is cut at its end, where a
    /// beginning of a secret is left out.
    func redact(cut output: Data) -> String {
        String(decoding: excerpt(of: output, in: 0..<output.count, isComplete: false).data, as: UTF8.self)
    }

    /// The bytes of `output` in `range`, for an output of which only a part is
    /// wanted, or is there: a secret may be cut at both ends.
    ///
    /// - The bytes around `range` are only looked at: a secret that began before it
    ///   does not show its end, and one that goes on after it is taken whole, so
    ///   that it is not hidden twice.
    /// - Unless `isComplete`, a beginning of a secret at the end of `output` is
    ///   left out: the rest may follow.
    ///
    /// `end` is where in `output` the bytes that are not in the excerpt start.
    func excerpt(of output: Data, in range: Range<Int>, isComplete: Bool) -> (data: Data, end: Int) {
        output.withUnsafeBytes { buffer in
            let bytes = buffer.bindMemory(to: UInt8.self)
            let known = bytes.count - (isComplete ? 0 : unfinishedByteCount(atEndOf: bytes))
            let matches = matches(in: bytes)
            var end = min(range.upperBound, known)
            if let cut = matches.first(where: { $0.lowerBound < end && end < $0.upperBound }) {
                end = cut.upperBound
            }
            end = max(end, range.lowerBound)
            return (Self.data(of: bytes, in: range.lowerBound..<end, hiding: matches), end)
        }
    }

    /// The bytes in `visible`, with the placeholder for each part of a match in
    /// them.
    private static func data(
        of bytes: UnsafeBufferPointer<UInt8>,
        in visible: Range<Int>,
        hiding matches: [Range<Int>]
    ) -> Data {
        var data = Data()
        var position = visible.lowerBound
        for match in matches.map({ $0.clamped(to: visible) }) where !match.isEmpty {
            data.append(contentsOf: bytes[position..<match.lowerBound])
            data.append(contentsOf: placeholder.utf8)
            position = match.upperBound
        }
        data.append(contentsOf: bytes[position..<visible.upperBound])
        return data
    }

    // MARK: - Searching

    /// Where the patterns are in `bytes`, in order; the ones that overlap are one
    /// range.
    private func matches(in bytes: UnsafeBufferPointer<UInt8>) -> [Range<Int>] {
        guard !patterns.isEmpty else { return [] }
        var matches: [Range<Int>] = []
        shifts.withUnsafeBufferPointer { shifts in
            var end = windowLength - 1
            while end < bytes.count {
                let block = Self.block(bytes[end - 2], bytes[end - 1], bytes[end])
                let shift = Int(shifts[block])
                guard shift == 0 else {
                    end += shift
                    continue
                }
                let start = end - (windowLength - 1)
                end += 1
                let length = (candidates[block] ?? []).lazy.map { self.patterns[$0] }
                    .filter { Self.pattern($0[...], isAt: start, of: bytes) }
                    .map(\.count).max() ?? 0
                guard length > 0 else { continue }
                if let last = matches.last, start < last.upperBound {
                    matches[matches.count - 1] = last.lowerBound..<max(last.upperBound, start + length)
                } else {
                    matches.append(start..<(start + length))
                }
            }
        }
        return matches
    }

    /// The length of the longest beginning of a pattern `bytes` ends with, at
    /// least ``minimumFragmentByteCount``; 0 without one.
    private func unfinishedByteCount(atEndOf bytes: UnsafeBufferPointer<UInt8>) -> Int {
        var longest = Self.minimumFragmentByteCount - 1
        for pattern in patterns {
            var length = min(pattern.count - 1, bytes.count)
            while length > longest {
                if Self.pattern(pattern[..<length], isAt: bytes.count - length, of: bytes) {
                    longest = length
                }
                length -= 1
            }
        }
        return longest < Self.minimumFragmentByteCount ? 0 : longest
    }

    private static func pattern(
        _ pattern: ArraySlice<UInt8>,
        isAt start: Int,
        of bytes: UnsafeBufferPointer<UInt8>
    ) -> Bool {
        guard start + pattern.count <= bytes.count, bytes[start] == pattern.first else { return false }
        return bytes[start..<(start + pattern.count)].elementsEqual(pattern)
    }

    private static func block(_ first: UInt8, _ second: UInt8, _ third: UInt8) -> Int {
        let bytes = UInt32(first) | UInt32(second) << 8 | UInt32(third) << 16
        return Int((bytes &* 0x9E37_79B1) >> 16)
    }

    // MARK: - Forms

    /// `secret` as a tool can return it: as it is, inside JSON, percent-encoded,
    /// and in Base64. Most tokens have only characters no encoding changes, so
    /// their forms are few. None for a value too short to be a secret.
    private static func forms(of secret: String) -> [[UInt8]] {
        let secret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard secret.utf8.count >= minimumSecretByteCount else { return [] }
        // `settings.json` itself writes `\/` for a slash.
        let inJSON = [secret] + jsonForms(of: secret)
        return inJSON.map { Array($0.utf8) }
            // A tool that returns JSON escapes what it read in a JSON file again.
            + inJSON.flatMap(jsonForms(of:)).map { Array($0.utf8) }
            + percentForms(of: Array(secret.utf8))
            + inJSON.flatMap { base64Forms(of: Array($0.utf8)) }
    }

    /// The content of the JSON string `value` is written as, with the slashes
    /// escaped and not.
    private static func jsonForms(of value: String) -> [String] {
        [JSONEncoder.OutputFormatting(), .withoutEscapingSlashes].compactMap { formatting in
            let encoder = JSONEncoder()
            encoder.outputFormatting = formatting
            return (try? encoder.encode(value)).map { String(decoding: $0.dropFirst().dropLast(), as: UTF8.self) }
        }
    }

    /// `value` percent-encoded by the usual rules, which differ in the characters
    /// they keep and in the case of the digits. None when every rule keeps it as it
    /// is, which is the case of most tokens.
    private static func percentForms(of value: [UInt8]) -> [[UInt8]] {
        guard !unreservedBytes.isSuperset(of: value) else { return [] }
        return ["", "/", "!*'()", "!*'()/:@$&+,;=?"].flatMap { alsoKept in
            let kept = unreservedBytes.union(alsoKept.utf8)
            return ["0123456789ABCDEF", "0123456789abcdef"].map { digits in
                let digits = Array(digits.utf8)
                return value.flatMap { byte in
                    kept.contains(byte) ? [byte] : [UInt8(ascii: "%"), digits[Int(byte >> 4)], digits[Int(byte & 15)]]
                }
            }
        }
    }

    /// The characters of a URL that are never encoded (RFC 3986).
    private static let unreservedBytes = Set(
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~".utf8
    )

    /// `value` in Base64, both alphabets: alone, and as a part of a longer text,
    /// such as a whole file. There its characters depend on how many bytes come
    /// before it, three cases in all, and the ones at the ends, which also hold
    /// bits of the text around, are left out. The value alone is also in lines, as
    /// `base64` (76 characters, on Linux) and `openssl` (64) write a long one; in a
    /// longer text the line breaks can be anywhere, and are not followed.
    private static func base64Forms(of value: [UInt8]) -> [[UInt8]] {
        var forms = [Array(Data(value).base64EncodedData())]
        for precedingBytes in 0..<3 {
            let encoded = Data(repeating: 0, count: precedingBytes) + value
            let first = (precedingBytes * 8 + 5) / 6
            forms.append(Array(encoded.base64EncodedData().prefix(encoded.count * 8 / 6).dropFirst(first)))
        }
        let inLines = [76, 64].flatMap { width in
            forms.prefix(2).map { form in
                Array(stride(from: 0, to: form.count, by: width)
                    .map { form[$0..<min($0 + width, form.count)] }
                    .joined(separator: [UInt8(ascii: "\n")]))
            }
        }
        return forms + inLines + forms.map { form in
            form.map { byte in
                switch byte {
                case UInt8(ascii: "+"): UInt8(ascii: "-")
                case UInt8(ascii: "/"): UInt8(ascii: "_")
                default: byte
                }
            }
        }
    }
}
