//
//  LocalExecCommandParser+Expansions.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/12/26.
//
//  The expansions of shell text: parameters, command and process
//  substitutions, arithmetic, and the text in double quotes that holds them.
//

import Foundation

extension LocalExecCommandParser.Reader {
    /// Reads text in which only expansions and escapes are special: a string in
    /// double quotes, or a here-document body (`quote` is `nil`), up to the end
    /// of the text.
    mutating func readQuotedText(closedBy quote: Unicode.Scalar?, into word: inout Word) throws {
        while let scalar = current {
            switch scalar {
            case quote:
                index += 1
                return
            case "\\":
                switch self.scalar(at: 1) {
                case "\n":
                    index += 2
                case let next? where next == quote || "$`\\".unicodeScalars.contains(next):
                    index += 1
                    append(to: &word)
                default:
                    append(to: &word)
                }
            case "$":
                try readExpansion(inQuotes: true, into: &word)
            case "`":
                try readBackticks(inQuotes: true, into: &word)
            default:
                append(to: &word)
            }
        }
        guard quote == nil else {
            throw incomplete("A quote is not closed.")
        }
    }

    /// Reads the expansion that the `$` at the cursor starts, or the `$` alone.
    mutating func readExpansion(inQuotes: Bool, into word: inout Word) throws {
        let start = index
        switch scalar(at: 1) {
        case "(":
            if scalar(at: 2) == "(" {
                index += 3
                try nested { try $0.readArithmetic(.expansion) }
                markExpansion(from: start, in: &word)
            } else {
                try readSubstitution(openedBy: 2, into: &word)
                if inQuotes {
                    try checkQuotedBashMatching(from: start)
                }
            }
        case "{":
            index += 2
            try nested { try $0.readParameterExpansion(inQuotes: inQuotes) }
            markExpansion(from: start, in: &word)
        case "'" where !inQuotes:
            index += 1
            try readEscapedString(into: &word)
        case "\"" where !inQuotes:
            // Translated in bash; zsh keeps the `$`.
            index += 2
            word.isQuoted = true
            markExpansion(from: start, in: &word)
            try readQuotedText(closedBy: "\"", into: &word)
        case "[":
            throw incomplete("`$[` is not known to every shell.")
        case "\\" where scalar(at: 2) == "\n":
            throw incomplete("A line continuation splits an expansion.")
        case let next? where LocalExecCommandParser.isNameScalar(next):
            index += 2
            if !("0"..."9" ~= next) {
                while let scalar = current, LocalExecCommandParser.isNameScalar(scalar) {
                    index += 1
                }
            }
            markExpansion(from: start, in: &word)
        case "$" where (inQuotes ? "({[" : "({['\"").unicodeScalars.contains(scalar(at: 2) ?? " "):
            // bash reads `$$` first, zsh the second `$` with what follows it.
            throw incomplete("An expansion is not read alike by every shell.")
        case let next? where "?$!#@*-".unicodeScalars.contains(next):
            index += 2
            markExpansion(from: start, in: &word, isNumber: "?$!#".unicodeScalars.contains(next))
        case let next? where "^=~+".unicodeScalars.contains(next):
            // zsh flags; `~` makes it run the patterns in the value.
            index += 1
            while let scalar = current, "^=~+".unicodeScalars.contains(scalar) {
                guard scalar != "~" else {
                    throw incomplete("An expansion can run its value.")
                }
                index += 1
            }
            markExpansion(from: start, in: &word)
        default:
            append(to: &word)
        }
    }

    /// Adds to `word` the mark of the expansion that starts at `start`.
    /// `isNumber` tells one that gives a number whatever the command does.
    private func markExpansion(from start: Int, in word: inout Word, isNumber: Bool = false) {
        word.value.append(LocalExecCommandParser.expansionMark)
        word.origins.append(origins[start])
        word.isStatic = false
        word.expandsText = word.expandsText || !isNumber
    }

    /// Reads the quoted part of `$'…'`. Its escapes are not decoded, and dash
    /// does not know them: it ends the string at the first quote.
    private mutating func readEscapedString(into word: inout Word) throws {
        let start = index
        index += 1
        word.isQuoted = true
        word.isStatic = false
        while let scalar = current {
            switch scalar {
            case "'":
                index += 1
                return
            case "\\":
                guard let next = self.scalar(at: 1), next != "'" else {
                    throw incomplete("An escaped quote is not known to every shell.")
                }
                // The escape can stand for any character, `$` included.
                index += 2
                word.value += ["$", LocalExecCommandParser.expansionMark]
                word.origins += [origins[start], origins[start]]
            default:
                append(to: &word)
            }
        }
        throw incomplete("A quote is not closed.")
    }

    // MARK: Substitutions

    /// Reads the program of `$(…)`, `<(…)`, `>(…)`, or `=(…)`, whose opening is
    /// `length` long.
    mutating func readSubstitution(openedBy length: Int, into word: inout Word) throws {
        let start = index
        index += length
        let outerHeredocs = pendingHeredocs
        let wasInParentheses = isInParentheses
        pendingHeredocs = []
        isInParentheses = true
        try nested(program: true) { try $0.readList(until: .parenthesis) }
        guard pendingHeredocs.isEmpty else {
            throw incomplete("A here-document has no body.")
        }
        isInParentheses = wasInParentheses
        pendingHeredocs = outerHeredocs
        markExpansion(from: start, in: &word)
    }

    /// Reads a program in backticks. It ends at the first backtick that is not
    /// escaped, whatever its quotes, and is read after removing the escapes.
    mutating func readBackticks(inQuotes: Bool, into word: inout Word) throws {
        let start = index
        index += 1
        var program: [Unicode.Scalar] = []
        var programOrigins: [Int] = []
        while let scalar = current, scalar != "`" {
            if scalar == "\\", let next = self.scalar(at: 1) {
                switch next {
                case "`", "\\", "$":
                    index += 1
                case "\"" where inQuotes:
                    throw incomplete("An escaped quote is not read alike by every shell.")
                default:
                    program.append(scalar)
                    programOrigins.append(origins[index])
                    index += 1
                }
            }
            program.append(text[index])
            programOrigins.append(origins[index])
            index += 1
        }
        guard current == "`" else {
            throw incomplete("A backtick is not closed.")
        }
        index += 1
        try readProgram(program, origins: programOrigins)
        markExpansion(from: start, in: &word)
    }

    /// Reads a program that the text at the cursor holds in another form.
    mutating func readProgram(_ program: [Unicode.Scalar], origins: [Int]) throws {
        try nested(program: true) { outer in
            var reader = LocalExecCommandParser.Reader(text: program, origins: origins, inventory: outer.inventory)
            reader.programDepth = outer.programDepth
            reader.nesting = outer.nesting
            try reader.readList(until: .endOfText)
        }
    }

    // MARK: Parameters

    /// Reads a parameter expansion after its `${`.
    private mutating func readParameterExpansion(inQuotes: Bool) throws {
        switch current {
        case nil, " ", "\t", "\n", "|":
            // `${ command; }` runs a command in the newest shells.
            throw incomplete("An expansion is not in the usual form.")
        case "(":
            try readParameterFlags()
        case "!":
            // `${!name}` evaluates the value of `name`; the forms that list
            // names do not.
            let list = text[index..<limit].prefix(while: { $0 != "}" })
            guard list.last == "*" || list.last == "@" || list.suffix(3) == ["[", "@", "]"]
                || list.suffix(3) == ["[", "*", "]"] || list.count == 1 else {
                throw incomplete("An expansion can run its value.")
            }
            index += 1
        default:
            break
        }
        while let scalar = current, "^=~+#".unicodeScalars.contains(scalar) {
            guard scalar != "~" else {
                throw incomplete("An expansion can run its value.")
            }
            index += 1
        }
        let nameStart = index
        while let scalar = current, LocalExecCommandParser.isNameScalar(scalar) {
            index += 1
        }
        try readParameterOperator(name: string(nameStart..<index))
        try readParameterWord(inQuotes: inQuotes)
    }

    /// Reads the flags of a zsh expansion. Those that evaluate the value (`e`,
    /// `%`, `P`) or have arguments are not accepted.
    private mutating func readParameterFlags() throws {
        index += 1
        while let scalar = current, scalar != ")" {
            guard "@#aACcDfFikKLnoOqQstuUvVwWz:,./_-".unicodeScalars.contains(scalar) else {
                throw incomplete("An expansion can run its value.")
            }
            index += 1
        }
        guard current == ")" else {
            throw incomplete("An expansion is not closed.")
        }
        index += 1
    }

    private mutating func readParameterOperator(name: String) throws {
        switch (current, scalar(at: 1)) {
        case ("=", _), (":", "="), (":", ":"):
            try checkAssignedName(name)
        case (":", "-"), (":", "+"), (":", "?"):
            break
        case (":", _):
            noteArithmetic(text[index..<limit].prefix(while: { $0 != "}" }))
        case ("[", _):
            noteArithmetic(text[index..<limit].prefix(while: { $0 != "]" }))
        default:
            break
        }
    }

    /// Notes an offset or a subscript, which the shell evaluates as arithmetic.
    /// Numbers alone, and the `@` and `*` of a whole array, hold no value.
    func noteArithmetic(_ expression: ArraySlice<Unicode.Scalar>) {
        if !expression.allSatisfy({ "0"..."9" ~= $0 || "[:+-@* ".unicodeScalars.contains($0) }) {
            inventory.evaluatesArithmetic = true
        }
    }

    /// Whether the cursor is at the offset of a substring, or at its length when
    /// the offset is empty (`${name::length}`).
    private var isAtOffset: Bool {
        switch (current, scalar(at: 1)) {
        case (":", "-"), (":", "+"), (":", "?"), (":", "="): false
        case (":", ":"): scalar(at: 2) != "="
        default: current == ":"
        }
    }

    /// Reads up to the brace that closes the expansion.
    private mutating func readParameterWord(inQuotes: Bool) throws {
        var word = Word(start: index, end: index)
        // zsh takes another expansion instead of a name (`${${name}[1]}`).
        let hasName = current != "$" && current != "`" && current != "\""
        var isSubscript = current == "["
        var isOffset = isAtOffset
        var depth = 0
        while let scalar = current {
            switch scalar {
            case "}":
                guard text[..<index].suffix(2) != ["@", "P"] else {
                    throw incomplete("An expansion can run its value.")
                }
                index += 1
                noteKeptValue(word)
                if isSubscript || isOffset || !hasName && word.value.contains(where: { $0 == "[" || $0 == ":" }) {
                    noteEvaluated(word)
                }
                return
            case "[", "]":
                append(to: &word)
                depth += scalar == "[" ? 1 : -1
                if isSubscript, depth == 0 {
                    noteEvaluated(word)
                    // zsh takes a second subscript.
                    guard current != "[" else {
                        throw incomplete("A subscript follows another one.")
                    }
                    isSubscript = false
                    isOffset = isAtOffset
                }
            case "\\":
                guard self.scalar(at: 1) != nil else {
                    throw incomplete("An expansion is not closed.")
                }
                index += 1
                append(to: &word)
            case "$":
                try readExpansion(inQuotes: inQuotes, into: &word)
            case "`":
                try readBackticks(inQuotes: inQuotes, into: &word)
            case "'", "\"":
                if inQuotes {
                    try readSimpleQuotes(into: &word)
                } else if scalar == "\"" {
                    index += 1
                    try readQuotedText(closedBy: "\"", into: &word)
                } else {
                    try readSingleQuoted(into: &word)
                }
            case "<", ">", "=":
                if !inQuotes, self.scalar(at: 1) == "(" {
                    try readSubstitution(openedBy: 2, into: &word)
                } else {
                    append(to: &word)
                }
            case "(" where !inQuotes:
                try readPatternGroup(into: &word)
            case "{":
                // zsh counts nested braces, bash does not.
                throw incomplete("A brace is nested in an expansion.")
            default:
                append(to: &word)
            }
        }
        throw incomplete("An expansion is not closed.")
    }

    /// Reads quotes inside an expansion that is itself quoted. The shells do not
    /// agree on whether they are special there, so their text must be the same
    /// either way: no quote, brace, parenthesis, or program in it. The text is
    /// not added to `word`, which then counts as one that is not known.
    private mutating func readSimpleQuotes(into word: inout Word) throws {
        let quote = text[index]
        index += 1
        word.expandsText = true
        while let scalar = current, scalar != quote {
            if scalar == "\\", let next = self.scalar(at: 1), LocalExecCommandParser.isNameScalar(next) {
                index += 1
            } else if "'\"`{}()\\".unicodeScalars.contains(scalar) {
                throw incomplete("Quotes are nested in an expansion.")
            }
            index += 1
        }
        guard current == quote else {
            throw incomplete("A quote is not closed.")
        }
        index += 1
    }

    // MARK: Arithmetic

    enum ArithmeticKind {
        /// `$((…))`
        case expansion
        /// `((…))`
        case command
        /// The header of `for ((…; …; …))`
        case loop
    }

    /// Reads an arithmetic expression after its `((`. Text that closes otherwise
    /// is a subshell in a parenthesis, and is not accepted.
    mutating func readArithmetic(_ kind: ArithmeticKind) throws {
        var word = Word(start: index, end: index)
        var depth = 0
        // dash runs `((name argument))` as a command: two operands in a row are
        // no expression.
        var followsOperand = false
        var followsBlank = false
        while let scalar = current {
            let startsOperand = LocalExecCommandParser.isNameScalar(scalar) || "$`'\"".unicodeScalars.contains(scalar)
            if startsOperand, !("0"..."9" ~= scalar) {
                inventory.evaluatesArithmetic = true
            }
            if kind == .command, startsOperand, followsOperand, followsBlank {
                throw incomplete("An arithmetic command looks like a subshell.")
            }
            if isBlank(scalar) || scalar == "\n" {
                followsBlank = true
            } else {
                followsBlank = false
                followsOperand = startsOperand || scalar == "]" || scalar == ")"
            }
            switch scalar {
            case ")" where depth == 0:
                guard self.scalar(at: 1) == ")" else {
                    throw incomplete("A parenthesis opens either a subshell or an arithmetic expression.")
                }
                index += 2
                noteEvaluated(word)
                return
            case "(":
                depth += 1
                append(to: &word)
            case ")":
                depth -= 1
                append(to: &word)
            case "$":
                try readExpansion(inQuotes: true, into: &word)
            case "`":
                try readBackticks(inQuotes: true, into: &word)
            case "'", "\"":
                try readSimpleQuotes(into: &word)
            case "<" where self.scalar(at: 1) == "(", ">" where self.scalar(at: 1) == "(":
                // bash runs a process substitution in a subscript.
                throw incomplete("An arithmetic expression is not in the usual form.")
            case ";" where kind == .loop:
                append(to: &word)
            case ";", "\\", "{", "}":
                throw incomplete("An arithmetic expression is not in the usual form.")
            default:
                append(to: &word)
            }
        }
        throw incomplete("An arithmetic expression is not closed.")
    }

    /// Notes that the shells evaluate as arithmetic the value of `word` from
    /// `start` on. Only numbers, `punctuation`, and expansions that give numbers
    /// are certain. A name stands for the value of a variable, which is never
    /// looked up in the command: a branch that does not run, a subshell, `read`,
    /// or the environment can make it another one.
    func noteEvaluated(
        _ word: Word,
        from start: Int = 0,
        punctuation: String = "+-*/%<>=!&|^~?:,;()[]#.@ \t\n"
    ) {
        typealias Parser = LocalExecCommandParser
        let expression = word.value[start...]
        let isFixed = !word.expandsText && expression.allSatisfy {
            Parser.isNameScalar($0) || $0 == Parser.expansionMark || punctuation.unicodeScalars.contains($0)
        } && expression.split(whereSeparator: { !Parser.isNameScalar($0) }).allSatisfy(Parser.isNumber)
        if !isFixed {
            inventory.evaluatesUnfixedValue = true
        }
    }
}
