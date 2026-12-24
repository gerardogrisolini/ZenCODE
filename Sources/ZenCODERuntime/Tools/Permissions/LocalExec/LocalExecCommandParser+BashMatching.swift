//
//  LocalExecCommandParser+BashMatching.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/12/26.
//

import Foundation

/// That bash, the `/bin/bash` of macOS, looks for the end of a substitution by
/// counting parentheses and quotes, without reading the commands in between: the
/// `)` of a `case` pattern, or a quote in a here-document, moves that end, and
/// with it what is quoted in the rest of the command. A construct it never finds
/// the end of is accepted, since it then runs nothing.
extension LocalExecCommandParser.Reader {
    /// Checks that bash 3.2 ends the word part between `start` and the cursor at
    /// the cursor.
    func checkBashMatching(from start: Int) throws {
        let opening = text[start]
        guard text[start..<index].dropFirst().contains(where: { "`(\"'".unicodeScalars.contains($0) }) else {
            return
        }
        let end: Int? = switch opening {
        case "\"":
            try bashEnd(from: start + 1) { $0.skip(open: opening, close: opening, quote: opening) }
        case "$" where text[start + 1] == "{":
            try bashEnd(from: start + 2) { $0.skip(open: "{", close: "}", closesFirst: true) }
        case "$" where text[start + 1] == "(", "<", ">":
            try bashEnd(from: start + 2) { $0.skip(open: "(", close: ")", isCommand: true) }
        default:
            nil
        }
        guard end == nil || end == index else {
            throw incomplete("The shells do not agree on where a substitution ends.")
        }
    }

    /// Checks a substitution in quoted text, from `start` to the cursor. What
    /// follows an earlier end is quoted text as well: only an expansion in it
    /// would run something.
    func checkQuotedBashMatching(from start: Int) throws {
        let end = try bashEnd(from: start + 2) { $0.skip(open: "(", close: ")", inDoubleQuotes: true) }
        guard let end, end < index else {
            return
        }
        let runsExpansion = (end..<index).contains { position in
            text[position] == "`" || text[position] == "$" && "({[".unicodeScalars.contains(text[position + 1])
        }
        guard !runsExpansion else {
            throw incomplete("The shells do not agree on where a substitution ends.")
        }
    }

    /// The position after the end that `skip` finds, or `nil` when there is none.
    private func bashEnd(from start: Int, _ skip: (inout BashMatching) -> Bool) throws -> Int? {
        var scan = BashMatching(text: text, index: start, limit: limit, budget: inventory.matchingBudget)
        let isFound = skip(&scan)
        inventory.matchingBudget = scan.budget
        guard scan.budget > 0, scan.depth < LocalExecCommandParser.maxNesting else {
            throw incomplete("The command is nested too deeply.")
        }
        return isFound ? scan.index : nil
    }

    /// The `parse_matched_pair` of bash 3.2.
    private struct BashMatching {
        let text: [Unicode.Scalar]
        var index: Int
        let limit: Int
        var budget: Int
        /// Depth reached when a limit stopped the scan.
        var depth = 0

        /// Moves past the delimiter that closes the construct at the cursor.
        /// Returns whether there is one.
        mutating func skip(
            open: Unicode.Scalar,
            close: Unicode.Scalar,
            quote: Unicode.Scalar? = nil,
            isCommand: Bool = false,
            closesFirst: Bool = false,
            inDoubleQuotes: Bool = false,
            escapes: Bool = false
        ) -> Bool {
            depth += 1
            guard depth < LocalExecCommandParser.maxNesting else {
                return false
            }
            let start = index
            let quotesNested = inDoubleQuotes || quote == "\""
            var count = 1
            var followsDollar = false
            var isComment = false
            while count > 0 {
                budget -= 1
                guard index < limit, budget > 0 else {
                    return false
                }
                let scalar = text[index]
                index += 1
                if isComment {
                    isComment = scalar != "\n"
                    continue
                }
                if isCommand, !inDoubleQuotes, scalar == "#",
                   index - 1 == start || " \t\n".unicodeScalars.contains(text[index - 2]) {
                    isComment = true
                }
                if scalar == close {
                    count -= 1
                } else if open != close, followsDollar, open == "{", scalar == open {
                    count += 1
                } else if !closesFirst, scalar == open {
                    count += 1
                }
                if open == "'" {
                    if escapes, scalar == "\\" {
                        index += 1
                    }
                    continue
                }
                if scalar == "\\" {
                    index += 1
                    followsDollar = false
                    continue
                }
                if open != close, scalar == "'" || scalar == "\"" || scalar == "`" {
                    guard skip(
                        open: scalar,
                        close: scalar,
                        quote: scalar,
                        inDoubleQuotes: quotesNested,
                        escapes: followsDollar && scalar == "'"
                    ) else {
                        return false
                    }
                } else if open == "\"", scalar == "`" {
                    guard skip(open: "`", close: "`", inDoubleQuotes: quotesNested) else {
                        return false
                    }
                } else if open != "`", followsDollar, scalar == "(" || scalar == "{" || scalar == "[" {
                    if open == scalar {
                        count -= 1
                    }
                    guard skip(
                        open: scalar,
                        close: scalar == "(" ? ")" : scalar == "{" ? "}" : "]",
                        closesFirst: scalar == "{",
                        inDoubleQuotes: quotesNested
                    ) else {
                        return false
                    }
                }
                followsDollar = scalar == "$"
            }
            depth -= 1
            return true
        }
    }
}
