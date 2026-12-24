//
//  LocalExecCommandParser+Heredoc.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation

extension LocalExecCommandParser.Reader {
    /// A here-document whose operator was read and whose body was not yet.
    struct Heredoc {
        let delimiter: [Unicode.Scalar]
        /// A quoted delimiter makes the body literal: nothing in it runs.
        let isLiteral: Bool
        /// Whether `<<-` removes the leading tabs of every line.
        let stripsTabs: Bool
    }

    /// Reads the delimiter after `<<`, on the same line.
    mutating func readHeredocDelimiter(stripsTabs: Bool) throws {
        while isBlank(current) {
            index += 1
        }
        var delimiter: [Unicode.Scalar] = []
        var isLiteral = false
        while let scalar = current, !isWordEnd(scalar) {
            switch scalar {
            case "'", "\"":
                isLiteral = true
                index += 1
                while let next = current, next != scalar {
                    guard next != "\n", scalar == "'" || !"\\$`".unicodeScalars.contains(next) else {
                        throw incomplete("The delimiter of a here-document is not in the usual form.")
                    }
                    delimiter.append(next)
                    index += 1
                }
                guard current != nil else {
                    throw incomplete("A quote is not closed.")
                }
            case "\\" where self.scalar(at: 1) != nil && self.scalar(at: 1) != "\n":
                isLiteral = true
                index += 1
                delimiter.append(text[index])
            case "$", "`", "\\":
                throw incomplete("The delimiter of a here-document is not in the usual form.")
            case "#" where delimiter.isEmpty && !isLiteral:
                throw incomplete("The delimiter of a here-document is not in the usual form.")
            default:
                delimiter.append(scalar)
            }
            index += 1
        }
        guard !delimiter.isEmpty else {
            throw incomplete("A here-document has no delimiter.")
        }
        pendingHeredocs.append(Heredoc(delimiter: delimiter, isLiteral: isLiteral, stripsTabs: stripsTabs))
    }

    /// Reads the bodies of the pending here-documents, in order, from the start
    /// of a line, authorizing the commands in the substitutions of those the
    /// shell expands.
    mutating func readHeredocBodies() throws {
        let heredocs = pendingHeredocs
        pendingHeredocs = []
        for heredoc in heredocs {
            let start = index
            let end = try skipHeredocBody(heredoc)
            guard !heredoc.isLiteral else {
                continue
            }
            let next = index
            let outerLimit = limit
            index = start
            limit = end
            var body = Word(start: start, end: end)
            try readQuotedText(closedBy: nil, into: &body)
            index = next
            limit = outerLimit
        }
    }

    /// Moves past the line that closes `heredoc` and returns where its body
    /// ends.
    private mutating func skipHeredocBody(_ heredoc: Heredoc) throws -> Int {
        while index < limit {
            let start = index
            // A backslash joins two lines of a body that is not literal.
            var line: [Unicode.Scalar] = []
            var hasDelimiterPart = false
            var part = nextHeredocLine(heredoc)
            while !heredoc.isLiteral, part.reversed().prefix(while: { $0 == "\\" }).count % 2 == 1, index < limit {
                hasDelimiterPart = hasDelimiterPart || part.dropLast() == heredoc.delimiter[...]
                line += part.dropLast()
                part = nextHeredocLine(heredoc)
                hasDelimiterPart = hasDelimiterPart || part == heredoc.delimiter[...]
            }
            guard line.isEmpty, !hasDelimiterPart else {
                line += part
                guard !hasDelimiterPart, line != heredoc.delimiter else {
                    throw incomplete("A line continuation hides the end of a here-document.")
                }
                continue
            }
            if part == heredoc.delimiter[...] {
                return start
            }
            // Some shells end the here-document of a substitution here.
            if isInParentheses, part.starts(with: heredoc.delimiter),
               part.dropFirst(heredoc.delimiter.count).first(where: { !isBlank($0) }) == ")" {
                throw incomplete("The end of a here-document is not on its own line.")
            }
        }
        throw incomplete("A here-document is not closed.")
    }

    /// Moves past the line at the cursor and returns its text.
    private mutating func nextHeredocLine(_ heredoc: Heredoc) -> ArraySlice<Unicode.Scalar> {
        let start = index
        while index < limit, text[index] != "\n" {
            index += 1
        }
        let line = text[start..<index]
        index = min(index + 1, limit)
        return heredoc.stripsTabs ? line.drop(while: { $0 == "\t" }) : line
    }
}
