//
//  LocalExecCommandParser+Reader.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/12/26.
//
//  The reader of shell text: lists of commands, compound commands, function
//  definitions, and simple commands with their redirections.
//

import Foundation

extension LocalExecCommandParser {
    /// Reads shell text once, from left to right, and authorizes every simple
    /// command it finds.
    ///
    /// The command runs in the operator's shell (zsh, bash, or dash), and the
    /// same text can mean different things to them. The reader does not build a
    /// syntax tree: it keeps track of where a command can start in any of them,
    /// which makes it accept text they reject (a stray `done`), but never lets a
    /// command pass as an argument. Text they would split differently (quoting,
    /// nesting, here-documents) throws ``IncompleteAnalysis``.
    ///
    /// It works on Unicode scalars, as the shells do: a `Character` can hide a
    /// newline or a quote in a grapheme cluster (`\r\n`, a combining mark). Every
    /// construct is read once, and those that nest are limited in depth.
    struct Reader {
        let text: [Unicode.Scalar]
        /// Position of each scalar of `text` in the scalars of the root command.
        let origins: [Int]
        let inventory: Inventory
        var index = 0
        /// End of the text to read: the end of `text`, or of a here-document
        /// body while its expansions are read.
        var limit: Int
        var programDepth = 0
        var nesting = 0
        /// Whether the program being read is closed by a parenthesis.
        var isInParentheses = false
        /// Here-documents whose bodies start after the next newline.
        var pendingHeredocs: [Heredoc] = []

        init(text: [Unicode.Scalar], origins: [Int], inventory: Inventory) {
            self.text = text
            self.origins = origins
            self.inventory = inventory
            limit = text.count
        }

        // MARK: Scanning

        var current: Unicode.Scalar? {
            scalar(at: 0)
        }

        func scalar(at offset: Int) -> Unicode.Scalar? {
            index + offset < limit ? text[index + offset] : nil
        }

        func isBlank(_ scalar: Unicode.Scalar?) -> Bool {
            scalar == " " || scalar == "\t"
        }

        /// Whether `scalar` ends an unquoted word: a blank, a newline, an
        /// operator, or the end of the text.
        func isWordEnd(_ scalar: Unicode.Scalar?) -> Bool {
            switch scalar {
            case nil, " ", "\t", "\n", ";", "|", "&", "<", ">", "(", ")": true
            default: false
            }
        }

        func incomplete(_ reason: String) -> IncompleteAnalysis {
            IncompleteAnalysis(reason: reason)
        }

        /// Runs `body` one level deeper, within the limits of the analysis.
        mutating func nested(program: Bool = false, _ body: (inout Reader) throws -> Void) throws {
            nesting += 1
            programDepth += program ? 1 : 0
            defer {
                nesting -= 1
                programDepth -= program ? 1 : 0
            }
            guard nesting <= maxNesting, programDepth < maxProgramDepth else {
                throw incomplete("The command is nested too deeply.")
            }
            try body(&self)
        }

        /// Skips blanks, line continuations, and a comment, where a word can
        /// start.
        mutating func skipBlanks() {
            while let scalar = current {
                if isBlank(scalar) {
                    index += 1
                } else if scalar == "\\", self.scalar(at: 1) == "\n" {
                    index += 2
                } else if scalar == "#" {
                    while let scalar = current, scalar != "\n" {
                        index += 1
                    }
                } else {
                    return
                }
            }
        }

        /// Skips blanks, comments, and newlines, reading the here-documents that
        /// start after a newline.
        mutating func skipBlanksAndNewlines() throws {
            while true {
                skipBlanks()
                guard current == "\n" else {
                    return
                }
                index += 1
                if !pendingHeredocs.isEmpty {
                    try readHeredocBodies()
                }
            }
        }

        /// The word at the cursor when it is short and nothing in it is quoted
        /// or expanded, as reserved words must be.
        func plainWord() -> String? {
            var word = String.UnicodeScalarView()
            var offset = 0
            while let scalar = scalar(at: offset), !isWordEnd(scalar) {
                guard offset < 10, !"'\"\\$`".unicodeScalars.contains(scalar) else {
                    return nil
                }
                word.append(scalar)
                offset += 1
            }
            return String(word)
        }

        /// Whether the parenthesis at the cursor is closed at once, as in a
        /// function definition. Returns the length of the pair.
        func emptyParenthesesLength() -> Int? {
            guard current == "(" else {
                return nil
            }
            var offset = 1
            while isBlank(scalar(at: offset)) {
                offset += 1
            }
            return scalar(at: offset) == ")" ? offset + 1 : nil
        }

        // MARK: Lists

        /// What closes a list of commands.
        enum ListEnd {
            case endOfText
            case parenthesis
            /// `;;` and its variants, or the `esac` of a last branch.
            case caseBranch
        }

        /// Reads commands up to `end`, included. Returns whether the list was
        /// closed by `esac`.
        @discardableResult
        mutating func readList(until end: ListEnd) throws -> Bool {
            var followsBrace = false
            while true {
                try skipBlanksAndNewlines()
                let closedBrace = followsBrace
                followsBrace = false
                switch current {
                case nil:
                    guard end == .endOfText, pendingHeredocs.isEmpty else {
                        throw incomplete("The command ends inside an open construct.")
                    }
                    return false
                case ")":
                    guard end == .parenthesis else {
                        throw incomplete("A parenthesis is not balanced.")
                    }
                    index += 1
                    return false
                case ";":
                    index += 1
                    guard let next = current, next == ";" || next == "&" || next == "|" else {
                        continue
                    }
                    guard end == .caseBranch else {
                        throw incomplete("A `case` separator is out of place.")
                    }
                    index += 1
                    if next == ";", current == "&" {
                        index += 1
                    }
                    return false
                case "&" where scalar(at: 1) != ">":
                    index += scalar(at: 1) == "&" ? 2 : 1
                    // zsh detaches with `&!`, which bash reads as `&` and `!`.
                    if current == "!", !isWordEnd(scalar(at: 1)) {
                        throw incomplete("`&!` is followed by a word.")
                    }
                case "|":
                    index += 1
                    if current == "|" || current == "&" {
                        index += 1
                    }
                case "(":
                    try readParentheses()
                default:
                    let word = plainWord()
                    switch word {
                    case "if", "then", "else", "elif", "while", "until", "do", "!", "{":
                        index += word?.unicodeScalars.count ?? 0
                    case "always" where closedBrace:
                        index += 6
                    case "fi", "done":
                        index += word?.unicodeScalars.count ?? 0
                        _ = try readTrailingRedirections()
                    case "}":
                        index += 1
                        try authorizeGroupRedirections(readTrailingRedirections())
                        followsBrace = true
                    case "esac":
                        guard end == .caseBranch else {
                            throw incomplete("`esac` is out of place.")
                        }
                        index += 4
                        return true
                    case "for", "select":
                        index += word?.unicodeScalars.count ?? 0
                        try readLoopHeader()
                    case "case":
                        index += 4
                        try nested { try $0.readCase() }
                    case "function":
                        index += 8
                        try readFunctionHeader()
                    case "[[":
                        let start = index
                        index += 2
                        try nested { try $0.readConditional() }
                        try authorizeCompound(from: start)
                    case "time":
                        try readTime()
                    default:
                        followsBrace = try readSimpleCommand()
                    }
                }
            }
        }

        /// Reads what a parenthesis opens where a command can start: a subshell,
        /// an arithmetic command, or an unnamed function of zsh, whose body
        /// follows.
        private mutating func readParentheses() throws {
            if let length = emptyParenthesesLength() {
                index += length
                return
            }
            if scalar(at: 1) == "(" {
                let start = index
                index += 2
                try readArithmetic(.command)
                try authorizeCompound(from: start)
                return
            }
            index += 1
            try nested { reader in
                let wasInParentheses = reader.isInParentheses
                reader.isInParentheses = true
                try reader.readList(until: .parenthesis)
                reader.isInParentheses = wasInParentheses
            }
            try authorizeGroupRedirections(readTrailingRedirections())
        }

        // MARK: Compound commands

        /// Reads what follows `for` or `select` up to where its body starts. In
        /// zsh the body can follow without `do`, so it is read as a command.
        private mutating func readLoopHeader() throws {
            skipBlanks()
            if current == "(", scalar(at: 1) == "(" {
                index += 2
                try readArithmetic(.loop)
                return
            }
            var hasName = false
            while true {
                try skipNewlinesInsideCommand()
                let word = plainWord()
                if hasName {
                    if word == "in" {
                        index += 2
                        try readLoopWords(inParentheses: false)
                        return
                    }
                    if current == "(" {
                        index += 1
                        try readLoopWords(inParentheses: true)
                        return
                    }
                    if word == "do" || word == "{" || isWordEnd(current) {
                        return
                    }
                }
                let name = try readWord(.argument)
                guard name.isStatic, !name.isQuoted else {
                    throw incomplete("The variable of a loop is not a plain name.")
                }
                try checkAssignedName(name.text)
                hasName = true
            }
        }

        private mutating func readLoopWords(inParentheses: Bool) throws {
            while true {
                if inParentheses {
                    try skipNewlinesInsideCommand()
                } else {
                    skipBlanks()
                }
                switch current {
                case ")" where inParentheses:
                    index += 1
                    return
                case nil, "\n", ";", "&", "|", ")":
                    guard !inParentheses else {
                        throw incomplete("The words of a loop are not closed.")
                    }
                    return
                case "<" where scalar(at: 1) != "(", ">" where scalar(at: 1) != "(":
                    throw incomplete("A redirection is out of place.")
                default:
                    let word = try readWord(.argument)
                    guard !word.isPlain("{"), !word.isPlain("}") else {
                        throw incomplete("A brace is out of place.")
                    }
                    noteKeptValue(word)
                }
            }
        }

        private mutating func readCase() throws {
            skipBlanks()
            _ = try readWord(.argument)
            try skipNewlinesInsideCommand()
            guard plainWord() == "in" else {
                throw incomplete("A `case` command is not in the usual form.")
            }
            index += 2
            while true {
                try skipNewlinesInsideCommand()
                if plainWord() == "esac" {
                    index += 4
                    break
                }
                if current == "(" {
                    index += 1
                }
                repeat {
                    skipBlanks()
                    guard !isWordEnd(current) || current == "(" else {
                        throw incomplete("A `case` pattern is not in the usual form.")
                    }
                    _ = try readWord(.argument)
                    skipBlanks()
                } while consume("|")
                guard consume(")") else {
                    throw incomplete("A `case` pattern is not in the usual form.")
                }
                if try readList(until: .caseBranch) {
                    break
                }
            }
            _ = try readTrailingRedirections()
        }

        private mutating func consume(_ scalar: Unicode.Scalar) -> Bool {
            guard current == scalar else {
                return false
            }
            index += 1
            return true
        }

        /// Reads the name after `function`. Its body is read as the command that
        /// follows, so what it runs is authorized even if it is never called.
        private mutating func readFunctionHeader() throws {
            skipBlanks()
            if plainWord() != "{", emptyParenthesesLength() == nil {
                _ = try readWord(.command)
                skipBlanks()
            }
            if let length = emptyParenthesesLength() {
                index += length
            }
            try skipNewlinesInsideCommand()
            guard plainWord() == "{" || current == "(" else {
                throw incomplete("A function definition is not in the usual form.")
            }
        }

        /// Skips blanks and newlines where a here-document cannot start.
        mutating func skipNewlinesInsideCommand() throws {
            skipBlanks()
            while current == "\n" {
                guard pendingHeredocs.isEmpty else {
                    throw incomplete("A here-document starts inside a command.")
                }
                index += 1
                skipBlanks()
            }
        }

        /// Reads `time` with its options. What follows is a command of any kind,
        /// compound commands included.
        private mutating func readTime() throws {
            let start = index
            index += 4
            let nameEnd = index
            skipBlanks()
            while current == "-" {
                let option = try readWord(.argument)
                guard option.isStatic, let operands = timeOperandCount(of: option.text) else {
                    throw incomplete("An option of `time` is not known.")
                }
                skipBlanks()
                if operands > 0 {
                    _ = try readWord(.argument)
                    skipBlanks()
                }
            }
            if isWordEnd(current), current != "(", current != "<", current != ">" {
                try inventory.add(
                    "time",
                    invocation: string(start..<index),
                    positions: Array(origins[start..<nameEnd])
                )
            }
        }

        // MARK: Simple commands

        /// Reads a simple command and authorizes it, or the name of a function
        /// whose body follows. Returns whether a lone `}` ended it, as zsh does.
        private mutating func readSimpleCommand() throws -> Bool {
            var command = SimpleCommand(start: index)
            var detachesWithAmpersand = false
            loop: while true {
                skipBlanks()
                switch current {
                case nil, "\n", ";", "|", ")":
                    break loop
                case "&" where scalar(at: 1) != ">":
                    break loop
                case "(" where emptyParenthesesLength() != nil:
                    guard command.words.count == 1, command.assignments.isEmpty, command.redirections.isEmpty,
                          command.words[0].isStatic else {
                        throw incomplete("A function definition is not in the usual form.")
                    }
                    index += emptyParenthesesLength() ?? 0
                    return false
                case "(" where command.words.isEmpty:
                    throw incomplete("A parenthesis is out of place.")
                default:
                    break
                }
                if let redirection = try readRedirection() {
                    detachesWithAmpersand = detachesWithAmpersand
                        || (redirection.operation.hasPrefix("&") && !command.words.isEmpty)
                    command.redirections.append(redirection)
                    continue
                }
                if detachesWithAmpersand {
                    // dash reads `cmd &>file more` as two commands.
                    throw incomplete("Words follow an `&>` redirection.")
                }
                if command.words.isEmpty {
                    if !command.assignments.isEmpty || !command.redirections.isEmpty,
                       let word = plainWord(), reservedWords.contains(word) {
                        throw incomplete("A compound command follows an assignment or a redirection.")
                    }
                    let word = try readWord(.command)
                    if word.assignment != nil {
                        command.assignments.append(word)
                    } else {
                        command.words.append(word)
                    }
                    continue
                }
                let word = try readWord(command.isDeclaration ? .declaration : .argument)
                if word.isPlain("}") {
                    command.end = word.start
                    try authorize(command)
                    try authorizeGroupRedirections(readTrailingRedirections())
                    return true
                }
                command.words.append(word)
            }
            command.end = index
            try authorize(command)
            return false
        }

        // MARK: Redirections

        struct Redirection {
            /// The operator with its file descriptor, such as `2>>`.
            let operation: String
            /// `nil` for a here-document.
            let target: Word?
            let isAttached: Bool
            let positions: Range<Int>

            var writes: Bool {
                operation.contains(">")
            }

            /// Whether the shell itself writes a file, or one that is not known.
            var writesFile: Bool {
                guard writes, let target else {
                    return false
                }
                guard target.isStatic else {
                    return true
                }
                // `>&1` and `>&-` are about a descriptor, `>&name` writes a file.
                let isDescriptor = operation.hasSuffix("&")
                    && (target.text == "-" || target.value.allSatisfy { "0"..."9" ~= $0 })
                return !isDescriptor && !["/dev/null", "/dev/stdout", "/dev/stderr"].contains(target.text)
            }
        }

        /// Reads the redirections after a compound command.
        mutating func readTrailingRedirections() throws -> [Redirection] {
            var redirections: [Redirection] = []
            while true {
                skipBlanks()
                guard let redirection = try readRedirection() else {
                    return redirections
                }
                redirections.append(redirection)
            }
        }

        /// Reads the redirection at the cursor, if there is one.
        private mutating func readRedirection() throws -> Redirection? {
            let start = index
            var offset = 0
            while let scalar = scalar(at: offset), "0"..."9" ~= scalar {
                offset += 1
            }
            if offset == 0, current == "&" {
                offset = 1
            }
            guard let arrow = scalar(at: offset), arrow == "<" || arrow == ">",
                  scalar(at: offset + 1) != "(" else {
                return nil
            }
            index += offset + 1
            var operation = string(start..<index)
            switch (arrow, current) {
            case ("<", "<"):
                index += 1
                if current == "<" {
                    index += 1
                    operation += "<<"
                } else {
                    let stripsTabs = current == "-"
                    index += stripsTabs ? 1 : 0
                    try readHeredocDelimiter(stripsTabs: stripsTabs)
                    return Redirection(
                        operation: operation + "<",
                        target: nil,
                        isAttached: false,
                        positions: start..<index
                    )
                }
            case ("<", ">"), ("<", "&"), (">", "&"), (">", "|"), (">", ">"):
                operation.unicodeScalars.append(text[index])
                index += 1
                if arrow == ">", text[index - 1] != "|", current == "|" || current == "&" {
                    throw incomplete("A redirection operator is not known to every shell.")
                }
            default:
                // zsh reads `<1-9>` as a pattern.
                var offset = 0
                while let scalar = scalar(at: offset), "0"..."9" ~= scalar || scalar == "-" {
                    offset += 1
                }
                if arrow == "<", offset > 0, scalar(at: offset) == ">" {
                    throw incomplete("A numeric pattern looks like a redirection.")
                }
            }
            // zsh reads `>!` as an operator, bash as a file name.
            if current == "!", isWordEnd(scalar(at: 1)) {
                throw incomplete("A redirection operator is not known to every shell.")
            }
            let isAttached = !isBlank(current)
            if isAttached, current == "\\", scalar(at: 1) == "\n" {
                throw incomplete("A line continuation splits an operator.")
            }
            // A comment here leaves the redirection without a target.
            skipBlanks()
            guard !isWordEnd(current) || (current == "<" || current == ">") && scalar(at: 1) == "(" else {
                throw incomplete("A redirection has no target.")
            }
            let target = try readWord(.argument)
            let redirection = Redirection(
                operation: operation,
                target: target,
                isAttached: isAttached,
                positions: start..<index
            )
            if redirection.writesFile {
                inventory.writesFile = true
            }
            return redirection
        }

        // MARK: Text

        func string(_ range: Range<Int>) -> String {
            string(text[range])
        }

        func string(_ scalars: some Sequence<Unicode.Scalar>) -> String {
            var view = String.UnicodeScalarView()
            view.append(contentsOf: scalars)
            return String(view)
        }
    }
}
