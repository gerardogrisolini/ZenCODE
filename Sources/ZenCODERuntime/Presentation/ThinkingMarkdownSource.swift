//
//  ThinkingMarkdownSource.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 14/12/26.
//

import Foundation

/// Repairs incomplete bold spans and glued bold titles in streamed reasoning,
/// before the terminal UI and macOS app pass it to their Markdown parsers.
public enum ThinkingMarkdownSource {
    /// Hides incomplete strong delimiters without hiding their text. Glued
    /// titles get a hard break even before the next title's closer arrives.
    public static func normalized(_ source: String) -> String {
        let changes = strongMarkers(in: source).filter { $0.isHidden || $0.startsTitle }
        guard !changes.isEmpty else { return source }

        var result = ""
        var start = source.startIndex
        for marker in changes {
            result += source[start..<marker.range.lowerBound]
            if marker.startsTitle { result += "  \n" }
            if !marker.isHidden { result += source[marker.range] }
            start = marker.range.upperBound
        }
        result += source[start...]
        return result
    }

    /// Whether every candidate strong delimiter outside code is paired.
    public static func hasBalancedStrongMarkers(in source: String) -> Bool {
        !strongMarkers(in: source).contains(where: \.isHidden)
    }

    private struct Marker {
        let range: Range<String.Index>
        var isHidden = true
        var startsTitle = false
    }

    private struct Run {
        let character: Character
        let range: Range<String.Index>
        let length: Int
        let escapesFirst: Bool
    }

    private static func strongMarkers(in source: String) -> [Marker] {
        guard source.contains("**") else { return [] }

        var markers: [Marker] = []
        var start = source.startIndex
        var fence: (character: Character, length: Int)?
        for line in source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let nextLine = line.endIndex < source.endIndex ? source.index(after: line.endIndex) : source.endIndex
            let indentation = line.prefix { $0 == " " }.count
            let tail = line.dropFirst(indentation)
            if indentation <= 3, let character = tail.first, character == "`" || character == "~" {
                let length = tail.prefix { $0 == character }.count
                let info = tail.dropFirst(length)
                if let active = fence {
                    if character == active.character, length >= active.length,
                       info.allSatisfy({ $0 == " " || $0 == "\t" }) {
                        fence = nil
                        start = nextLine
                    }
                } else if length >= 3, character == "~" || !info.contains("`") {
                    collectMarkers(in: source[start..<line.startIndex], into: &markers)
                    fence = (character, length)
                }
            } else if fence == nil, line.allSatisfy(\.isWhitespace) {
                collectMarkers(in: source[start..<line.startIndex], into: &markers)
                start = nextLine
            }
        }
        if fence == nil { collectMarkers(in: source[start...], into: &markers) }
        return markers
    }

    private static func collectMarkers(in text: Substring, into markers: inout [Marker]) {
        let runs = delimiterRuns(in: text)
        // Index exact-length backtick matches once. An unmatched run is literal
        // and must not hide the rest of the paragraph from the scan.
        var nextBackticks: [Int: Int] = [:]
        var codeEnds: [Int: Int] = [:]
        for i in runs.indices.reversed() where runs[i].character == "`" {
            let run = runs[i]
            codeEnds[i] = nextBackticks[run.length - (run.escapesFirst ? 1 : 0)]
            // Escapes are ignored inside a code span, including at its end.
            nextBackticks[run.length] = i
        }

        var openers: [Int] = []
        var hasOpenEmphasis = false
        var i = 0
        while i < runs.count {
            let run = runs[i]
            if let end = codeEnds[i] {
                i = end + 1
                continue
            }
            i += 1
            guard run.character == "*" else { continue }

            let end = run.range.upperBound
            let start = run.escapesFirst ? text.index(after: run.range.lowerBound) : run.range.lowerBound
            let length = run.length - (run.escapesFirst ? 1 : 0)
            guard (1...4).contains(length) else { continue }
            let before = start > text.startIndex ? text[text.index(before: start)] : nil
            let after = end < text.endIndex ? text[end] : nil
            let beforeSpace = before?.isWhitespace ?? true
            let afterSpace = after?.isWhitespace ?? true
            let beforePunctuation = before.map { $0.isPunctuation || $0.isSymbol } ?? false
            let afterPunctuation = after.map { $0.isPunctuation || $0.isSymbol } ?? false
            let canOpen = !afterSpace && (!afterPunctuation || beforeSpace || beforePunctuation)
            let canClose = !beforeSpace && (!beforePunctuation || afterSpace || afterPunctuation)

            if length == 1 {
                if canClose, hasOpenEmphasis {
                    hasOpenEmphasis = false
                } else if after == nil, canClose, !openers.isEmpty, !run.escapesFirst,
                          before != ".", !hasPathPrefix(in: text, at: start) {
                    // The first half of a strong closer, not a standalone '*'.
                    markers.append(Marker(range: start..<end))
                } else if canOpen {
                    hasOpenEmphasis = true
                }
                continue
            }

            let middle = text.index(start, offsetBy: 2)
            if length == 4 {
                guard !beforeSpace, let opener = openers.popLast() else { continue }
                markers[opener].isHidden = false
                markers.append(Marker(range: start..<middle, isHidden: false))
                if !afterSpace { openers.append(markers.count) }
                markers.append(Marker(range: middle..<end, startsTitle: !afterSpace))
                continue
            }

            // Ambiguous intraword runs stay literal unless closing a span.
            // Numeric powers and recursive path separators are not delimiters.
            var isPath = false
            if length == 2 {
                let suffix = after.flatMap { _ in text[text.index(after: end)...].first }
                isPath = before == "/" || after == "/" || (after == "." && suffix?.isLetter == true) ||
                    (!beforeSpace && afterSpace && hasPathPrefix(in: text, at: start))
                let intraword = !beforeSpace && !afterSpace && !beforePunctuation && !afterPunctuation
                let exponent = after == "+" || after == "-" || after == "(" ? suffix : after
                if (before?.isNumber == true && exponent?.isNumber == true) ||
                    (openers.isEmpty && intraword) || (before == "/" && (after == "/" || after == ".")) {
                    continue
                }
                if openers.isEmpty, beforeSpace != afterSpace {
                    let base = text[..<start].last { $0 != " " && $0 != "\t" }
                    let power = text[end...].first { $0 != " " && $0 != "\t" }
                    if base?.isNumber == true && power?.isNumber == true { continue }
                }
            }

            if canClose, let opener = openers.popLast() {
                let openerRange = markers[opener].range
                markers[opener].isHidden = false
                let partialCloser = length == 3 && after == nil && !hasOpenEmphasis &&
                    text.index(openerRange.lowerBound, offsetBy: 2) == openerRange.upperBound
                if partialCloser {
                    markers.append(Marker(range: start..<middle, isHidden: false))
                    markers.append(Marker(range: middle..<end))
                } else {
                    markers.append(Marker(range: start..<end, isHidden: false))
                    if length == 3 { hasOpenEmphasis = false }
                }
            } else if canOpen || canClose || (length == 2 && after == nil) {
                if canOpen { openers.append(markers.count) }
                markers.append(Marker(range: start..<(canOpen ? end : middle), isHidden: !isPath))
            }
        }
    }

    private static func hasPathPrefix(in text: Substring, at index: String.Index) -> Bool {
        text[..<index].reversed().prefix { !$0.isWhitespace }.contains("/")
    }

    private static func delimiterRuns(in text: Substring) -> [Run] {
        var runs: [Run] = []
        var index = text.startIndex
        var escaped = false
        while index < text.endIndex {
            let character = text[index]
            if character == "*" || character == "`" {
                let start = index
                var length = 0
                repeat {
                    length += 1
                    text.formIndex(after: &index)
                } while index < text.endIndex && text[index] == character
                runs.append(Run(character: character, range: start..<index, length: length, escapesFirst: escaped))
            } else {
                text.formIndex(after: &index)
            }
            escaped = character == "\\" && !escaped
        }
        return runs
    }
}
