//
//  LocalExecCommandParser+Words.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/12/26.
//
//  The words of shell text: quoting, assignments, patterns, and array values.
//

import Foundation

extension LocalExecCommandParser {
    /// A shell word with its value after quote removal.
    struct Word {
        /// The assignment that a word such as `NAME=value` makes where the shell
        /// expects one.
        struct Assignment {
            let name: String
            /// Index in `value` of the first scalar after `=`.
            let valueStart: Int
            /// Whether it only changes a part of the variable: `+=`, or an
            /// element of an array.
            let isPartial: Bool
            var isArray = false
        }

        let start: Int
        var end: Int
        /// The scalars of the word without its quotes. An expansion counts as
        /// one ``expansionMark``.
        var value: [Unicode.Scalar] = []
        /// Position in the root command of each scalar of `value`.
        var origins: [Int] = []
        /// Whether the word is always the same: no expansion, pattern, or brace
        /// can change it. A leading `~` does not count.
        var isStatic = true
        /// Whether an expansion in it can give any text, and not only a number as
        /// `$?` and `$#` do.
        var expandsText = false
        var isQuoted = false
        var startsWithTilde = false
        var hasPlainEquals = false
        var assignment: Assignment?
        /// The variable and the end in `value` of a leading `name[subscript]`.
        var element: (name: String, end: Int)?

        var text: String {
            String(String.UnicodeScalarView(value))
        }

        /// Whether the word is `scalar`, unquoted.
        func isPlain(_ scalar: Unicode.Scalar) -> Bool {
            !isQuoted && value.count == 1 && value[0] == scalar
        }

        /// Whether the value holds the text of a substitution, or the start of
        /// one, which bash runs when it evaluates the value as arithmetic.
        /// Expansions are marks, so any `$` left is literal.
        var holdsSubstitutionText: Bool {
            value.indices.contains { index in
                switch value[index] {
                case "`":
                    true
                case "$", "<", ">":
                    index + 1 == value.count || value[index + 1] == "(" || value[index + 1] == expansionMark
                default:
                    false
                }
            }
        }

        /// Whether the value has the form `name[$(command)]`, whose text runs
        /// when arithmetic evaluates it, wherever it comes from.
        var holdsSubstitutionInSubscript: Bool {
            guard let bracket = value.firstIndex(of: "[") else {
                return false
            }
            return value.indices[bracket...].dropLast().contains { index in
                value[index] == "`" || "$<>".unicodeScalars.contains(value[index]) && value[index + 1] == "("
            }
        }
    }

    /// Stands for an expansion in the value of a word. It is a private-use
    /// scalar, and text that contains it is read as an expansion.
    static let expansionMark: Unicode.Scalar = "\u{F8FE}"

    /// Where a word is, which decides what an unquoted `(` or `[` means in it.
    enum WordPosition {
        /// Where a command can start: the word can be an assignment.
        case command
        /// An argument of a built-in that declares variables.
        case declaration
        case argument
        case arrayElement
    }

    /// Whether `name` is a variable name every shell knows as such.
    static func isVariableName(_ name: some Collection<Unicode.Scalar>) -> Bool {
        guard let first = name.first, !("0"..."9" ~= first) else {
            return false
        }
        return name.allSatisfy(isNameScalar)
    }

    static func isNameScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "a"..."z", "A"..."Z", "0"..."9", "_": true
        default: false
        }
    }

    /// Whether `text` holds only digits, hexadecimal ones after `0x`.
    static func isNumber(_ text: some Collection<Unicode.Scalar>) -> Bool {
        let isHexadecimal = text.starts(with: "0x".unicodeScalars)
        return text.dropFirst(isHexadecimal ? 2 : 0).allSatisfy {
            isHexadecimal ? $0.properties.isASCIIHexDigit : "0"..."9" ~= $0
        }
    }
}

extension LocalExecCommandParser.Reader {
    typealias Word = LocalExecCommandParser.Word

    /// Reads the word at the cursor, authorizing the commands in it.
    mutating func readWord(_ position: LocalExecCommandParser.WordPosition) throws -> Word {
        let start = index
        var word = Word(start: start, end: start)
        var openBraces = 0
        var hasBrace = false
        var hasBracket = false
        // Whether the last scalar is an unquoted `=`, which makes `=(` a
        // substitution in zsh.
        var followsEquals = false
        loop: while let scalar = current {
            let followedEquals = followsEquals
            followsEquals = false
            switch scalar {
            case " ", "\t", "\n", ";", "|", "&", ")":
                break loop
            case "<", ">":
                guard self.scalar(at: 1) == "(" else {
                    break loop
                }
                let start = index
                try readSubstitution(openedBy: 2, into: &word)
                try checkBashMatching(from: start)
            case "(":
                if let assignment = word.assignment, assignment.valueStart == word.value.count, !assignment.isArray {
                    guard position == .command || position == .declaration else {
                        throw incomplete("An array is out of place.")
                    }
                    try nested { try $0.readArray() }
                    word.assignment?.isArray = true
                    word.isStatic = false
                } else if followedEquals {
                    try readSubstitution(openedBy: 1, into: &word)
                } else if emptyParenthesesLength() != nil {
                    // A function definition.
                    break loop
                } else {
                    try readPatternGroup(into: &word)
                }
            case "'":
                word.isQuoted = true
                try readSingleQuoted(into: &word)
            case "\"":
                let start = index
                index += 1
                word.isQuoted = true
                try readQuotedText(closedBy: "\"", into: &word)
                try checkBashMatching(from: start)
            case "\\":
                try readEscape(into: &word)
            case "$":
                let start = index
                try readExpansion(inQuotes: false, into: &word)
                try checkBashMatching(from: start)
            case "`":
                try readBackticks(inQuotes: false, into: &word)
            case "[":
                let startsElement = position == .arrayElement
                    ? word.value.isEmpty
                    : position != .argument && LocalExecCommandParser.isVariableName(word.value)
                if startsElement, !word.isQuoted, word.isStatic, word.element == nil {
                    try nested { try $0.readSubscript(into: &word) }
                } else {
                    hasBracket = true
                    append(to: &word)
                }
            case "*", "?":
                word.isStatic = false
                append(to: &word)
            case "~":
                if word.value.isEmpty, !word.isQuoted {
                    word.startsWithTilde = true
                } else if word.assignment != nil, let last = word.value.last, last == "=" || last == ":" {
                    word.isStatic = false
                }
                append(to: &word)
            case "=":
                followsEquals = true
                if word.value.isEmpty || word.assignment?.valueStart == word.value.count {
                    // zsh replaces `=name` with the path of the command.
                    word.isStatic = false
                }
                append(to: &word)
                noteEquals(in: &word)
            case "{":
                openBraces += 1
                hasBrace = true
                append(to: &word)
            case "}":
                if openBraces > 0 {
                    openBraces -= 1
                } else if index > start || !isWordEnd(self.scalar(at: 1)) {
                    // zsh closes the group here, bash reads an argument.
                    throw incomplete("A brace is not balanced.")
                }
                append(to: &word)
            default:
                append(to: &word)
            }
        }
        guard index > start else {
            throw incomplete("A word is missing.")
        }
        let isPattern = hasBracket && word.value != ["["] && word.value != ["[", "["]
        let isBraceExpansion = hasBrace && (word.isQuoted || word.value != ["{", "}"])
        // `name[…]` that is no assignment is a pattern as well.
        if isPattern || isBraceExpansion || word.element != nil && word.assignment == nil {
            word.isStatic = false
        }
        word.end = index
        if !pendingHeredocs.isEmpty, text[start..<index].contains("\n") {
            throw incomplete("A here-document starts inside a word.")
        }
        return word
    }

    /// Adds the scalar at the cursor to `word` as it is.
    mutating func append(to word: inout Word) {
        if text[index] == LocalExecCommandParser.expansionMark {
            word.isStatic = false
            word.expandsText = true
        }
        word.value.append(text[index])
        word.origins.append(origins[index])
        index += 1
    }

    /// Notes the assignment that the `=` just added to `word` makes.
    private func noteEquals(in word: inout Word) {
        word.hasPlainEquals = true
        guard word.assignment == nil else {
            return
        }
        var name = word.value.dropLast()
        let appends = name.last == "+"
        if appends {
            name.removeLast()
        }
        if let element = word.element, element.end == name.count {
            word.assignment = Word.Assignment(name: element.name, valueStart: word.value.count, isPartial: true)
        } else if !word.isQuoted, LocalExecCommandParser.isVariableName(name) {
            word.assignment = Word.Assignment(
                name: string(name),
                valueStart: word.value.count,
                isPartial: appends
            )
        }
    }

    // MARK: Quoting

    /// Reads a string in single quotes, whose text is always literal.
    mutating func readSingleQuoted(into word: inout Word) throws {
        index += 1
        while let scalar = current {
            guard scalar != "'" else {
                index += 1
                return
            }
            append(to: &word)
        }
        throw incomplete("A quote is not closed.")
    }

    mutating func readEscape(into word: inout Word) throws {
        guard let next = scalar(at: 1) else {
            throw incomplete("The command ends with a backslash.")
        }
        index += 1
        if next == "\n" {
            index += 1
        } else {
            word.isQuoted = true
            append(to: &word)
        }
    }

    // MARK: Parentheses and brackets

    /// Reads the values of `NAME=( … )`.
    private mutating func readArray() throws {
        index += 1
        while true {
            try skipNewlinesInsideCommand()
            switch current {
            case ")":
                index += 1
                return
            case "<" where scalar(at: 1) == "(", ">" where scalar(at: 1) == "(":
                noteKeptValue(try readWord(.arrayElement))
            case nil, ";", "|", "&", "<", ">":
                throw incomplete("An array is not closed.")
            default:
                noteKeptValue(try readWord(.arrayElement))
            }
        }
    }

    /// Reads the subscript of an assignment. The shells do not agree on where it
    /// ends when it has blanks or operators.
    private mutating func readSubscript(into word: inout Word) throws {
        let start = index
        let name = word.text
        let nameEnd = word.value.count
        let wasStatic = word.isStatic
        var depth = 0
        repeat {
            switch current {
            case "[":
                depth += 1
                append(to: &word)
            case "]":
                depth -= 1
                append(to: &word)
            case "'":
                try readSingleQuoted(into: &word)
            case "\"":
                index += 1
                try readQuotedText(closedBy: "\"", into: &word)
            case "$":
                try readExpansion(inQuotes: false, into: &word)
            case "`":
                try readBackticks(inQuotes: false, into: &word)
            case let scalar where isWordEnd(scalar) || scalar == "\\" || scalar == "#":
                throw incomplete("A subscript is not in the usual form.")
            default:
                append(to: &word)
            }
        } while depth > 0
        word.isStatic = wasStatic
        word.element = (name, word.value.count)
        noteArithmetic(text[start..<(index - 1)])
        noteEvaluated(word, from: nameEnd)
    }

    /// Reads a group of a pattern, such as `*.(png|jpg)`. Text that zsh could
    /// run (`*(e:command:)`) or read as a list of words is not accepted.
    mutating func readPatternGroup(into word: inout Word) throws {
        let start = index
        var depth = 0
        repeat {
            switch current {
            case "(": depth += 1
            case ")": depth -= 1
            case "|": break
            case let scalar where isWordEnd(scalar) || "'\"\\$`{}".unicodeScalars.contains(scalar!):
                throw incomplete("A pattern is not in the usual form.")
            default: break
            }
            append(to: &word)
        } while depth > 0
        word.isStatic = false
        let group = text[start..<index]
        guard group.contains("|") || !group.contains(where: { $0 == "e" || $0 == "+" }) else {
            throw incomplete("A pattern can run code.")
        }
    }

    // MARK: Kept values

    /// Notes a value that the shell keeps in a variable or evaluates in a test.
    func noteKeptValue(_ word: Word) {
        if word.holdsSubstitutionText {
            inventory.keepsSubstitutionText = true
        }
    }
}
