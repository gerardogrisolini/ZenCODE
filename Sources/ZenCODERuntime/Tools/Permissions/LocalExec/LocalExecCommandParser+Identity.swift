//
//  LocalExecCommandParser+Identity.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  From a simple command to the identity its authorization covers.
//

import Foundation

extension LocalExecCommandParser {
    /// Built-ins without effects outside the shell, which need no authorization
    /// unless they are redirected.
    static let harmlessBuiltins: Set<String> = [
        "true", "false", ":", "cd", "pwd", "pushd", "popd", "dirs", "test", "["
    ]

    /// Words the shell reads as the start of a compound command, or as a prefix
    /// of the command that follows.
    static let reservedWords: Set<String> = [
        "if", "then", "elif", "else", "fi", "for", "select", "while", "until", "do", "done",
        "case", "esac", "function", "!", "{", "}", "[[", "always", "repeat", "foreach", "coproc"
    ]

    /// Built-ins whose arguments name the variables they assign.
    private static let declaringBuiltins: Set<String> = [
        "typeset", "declare", "local", "readonly", "integer", "float"
    ]
    private static let readingBuiltins: Set<String> = ["read", "mapfile", "readarray", "getopts"]
    private static let shellNames: Set<String> = ["sh", "bash", "zsh", "dash", "ksh"]

    struct SimpleCommand {
        let start: Int
        var end: Int
        var assignments: [Word] = []
        var words: [Word] = []
        var redirections: [Reader.Redirection] = []

        init(start: Int) {
            self.start = start
            end = start
        }

        /// Whether the arguments can be assignments with an array.
        var isDeclaration: Bool {
            guard let name = words.first?.text else {
                return false
            }
            return name == "export" || declaringBuiltins.contains(name)
        }
    }

    // MARK: - Text of an identity

    /// `value` as a shell word: as it is when nothing in it is special, in
    /// single quotes otherwise. Reading it back gives the same text.
    static func quoted(
        _ value: some Collection<Unicode.Scalar>,
        allowingEquals: Bool = false
    ) throws(IncompleteAnalysis) -> String {
        guard !value.contains(where: isInvisible) else {
            throw IncompleteAnalysis(reason: "A name or a value contains invisible characters.")
        }
        let isPlain = !value.isEmpty && value.first != "=" && value.allSatisfy { scalar in
            isPlainNameScalar(scalar)
                || allowingEquals && scalar == "="
                || !scalar.isASCII && scalar.properties.isAlphabetic
        }
        // Scalar by scalar: a quote can be part of a grapheme cluster.
        var text = String.UnicodeScalarView()
        for scalar in value {
            if scalar == "'" {
                text.append(contentsOf: #"'\''"#.unicodeScalars)
            } else {
                text.append(scalar)
            }
        }
        return isPlain ? String(text) : "'" + String(text) + "'"
    }

    /// Whether the operator could not see `scalar` in the text of an identity.
    private static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator: true
        default: false
        }
    }

    private static func isPlainNameScalar(_ scalar: Unicode.Scalar) -> Bool {
        isNameScalar(scalar) || "@%+:,./-".unicodeScalars.contains(scalar)
    }

    /// Whether an approval of `approved` covers `identity`. The plain name of an
    /// executable is compared ignoring case, as macOS does with files; any other
    /// identity is a piece of shell text and must be the same.
    static func identity(_ identity: String, isCoveredBy approved: String) -> Bool {
        if approved.utf8.elementsEqual(identity.utf8) {
            return true
        }
        guard isPlainExecutableName(identity) else {
            // Earlier versions saved a path with blanks without its quotes.
            return identity == "'\(approved)'" && approved.hasPrefix("/")
        }
        return isPlainExecutableName(approved) && approved.caseInsensitiveCompare(identity) == .orderedSame
    }

    /// Whether `identity` is only the name of an executable.
    static func isPlainExecutableName(_ identity: String) -> Bool {
        identity.unicodeScalars.allSatisfy(isPlainNameScalar)
    }

    /// The identities that an entry of the permissions manifest stands for: an
    /// identity stands for itself, a command for the executables it runs.
    static func identities(ofSavedEntry entry: String) -> [String] {
        let entry = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        let isIdentityThatIsNoCommand = harmlessBuiltins.contains(entry)
            || ["echo", "printf", "((", "[["].contains(entry)
            || entry.wholeMatch(of: #/[0-9]*&?[<>]+[&|]?/#) != nil
        return isIdentityThatIsNoCommand ? [entry] : authorizationCandidates(in: entry).map(\.identity)
    }
}

extension LocalExecCommandParser.Reader {
    typealias SimpleCommand = LocalExecCommandParser.SimpleCommand

    private typealias Parser = LocalExecCommandParser

    /// The positions in the root command of the text from `start` to `end`.
    private func positions(_ start: Int, _ end: Int) -> [Int] {
        Array(origins[start..<end])
    }

    // MARK: Compound commands

    /// Authorizes a `((…))` or `[[…]]` command that starts at `start`: it is
    /// harmless unless it is redirected.
    mutating func authorizeCompound(from start: Int) throws {
        let end = index
        guard try !readTrailingRedirections().isEmpty else {
            return
        }
        try inventory.add(
            string(start..<(start + 2)),
            invocation: string(start..<end),
            positions: positions(start, start + 2)
        )
    }

    /// Lists the files that the redirections of a group write. They are marked in
    /// the consent card: the command is approved as a whole
    /// (``LocalExecCommandParser/Inventory/writesFile``).
    func authorizeGroupRedirections(_ redirections: [Redirection]) throws {
        for redirection in redirections where redirection.writesFile {
            try authorizeRedirection(redirection, includingTarget: true)
        }
    }

    private func authorizeRedirection(_ redirection: Redirection, includingTarget: Bool) throws {
        var identity = redirection.operation
        if includingTarget, let target = redirection.target, target.isStatic {
            identity += try name(of: target)
        }
        let range = redirection.positions
        try inventory.add(identity, invocation: string(range), positions: Array(origins[range]))
    }

    // MARK: Simple commands

    /// How the shell reaches the executable of a simple command.
    private struct Invocation {
        /// Index in the words of the command of the executable.
        var index = 0
        /// The assignments of its environment.
        var environment: [Word] = []
        /// Whether a wrapper starts an executable, so that a name is never the
        /// built-in or the reserved word of the shell.
        var startsProcess = false
        var isWrapped = false
    }

    /// Authorizes what `command` runs.
    mutating func authorize(_ command: SimpleCommand) throws {
        command.assignments.forEach(noteKeptValue)
        if command.words.contains(where: \.holdsSubstitutionInSubscript) {
            inventory.keepsSubstitutionText = true
        }
        guard !command.words.isEmpty else {
            for word in command.assignments {
                try checkAssignedName(word.assignment?.name ?? "")
            }
            if command.assignments.isEmpty, let redirection = command.redirections.first {
                try authorizeRedirection(redirection, includingTarget: redirection.isAttached)
            }
            return
        }

        var invocation = Invocation(environment: command.assignments)
        guard try unwrap(command.words, into: &invocation) else {
            return
        }
        let word = command.words[invocation.index]
        let name = word.text
        guard word.isStatic, !name.isEmpty, !word.hasPlainEquals else {
            throw incomplete("The name of an executable is not fixed.")
        }
        guard !name.hasPrefix("-") else {
            // Where `time` is an executable, this is an option of it.
            throw incomplete("An option is where an executable should be.")
        }
        guard word.isQuoted || invocation.startsProcess || invocation.isWrapped && name == "[["
                || !Parser.reservedWords.contains(name) else {
            throw incomplete("`\(name)` is out of place.")
        }
        let arguments = Array(command.words[(invocation.index + 1)...])
        try checkVariables(assignedBy: name, arguments: arguments, of: command)

        let isDecorative = name == "echo" || name == "printf"
        if isDecorative || Parser.harmlessBuiltins.contains(name) {
            try authorizeBuiltin(name, word: word, command: command, invocation: invocation)
            return
        }

        let text = string(command.start..<command.end)
        var parts: [IdentityPart]
        do {
            parts = try environmentParts(invocation.environment, of: name)
            parts.append((try self.name(of: word), word.origins))
            parts += try gitOptionParts(name: name, arguments: arguments)
        } catch where inventory.acceptsUnfixedValues
            // The shell can split what `env` gets, and run another executable.
            && invocation.environment.dropFirst(command.assignments.count).allSatisfy(\.isStatic) {
            _ = try authorizeShellProgram(name: name, arguments: arguments)
            try inventory.add(self.name(of: word), invocation: text, positions: word.origins)
            return
        }

        if try authorizeShellProgram(name: name, arguments: arguments), parts.count == 1 {
            return
        }
        try inventory.add(
            parts.map(\.text).joined(separator: " "),
            invocation: text,
            positions: parts.flatMap(\.positions)
        )
    }

    private func authorizeBuiltin(
        _ name: String,
        word: Word,
        command: SimpleCommand,
        invocation: Invocation
    ) throws {
        for assignment in invocation.environment.compactMap(\.assignment?.name)
        where !Parser.isHarmlessEnvironmentName(assignment) {
            // The executable of the same name would get the environment.
            guard !invocation.startsProcess else {
                throw incomplete("A command changes the environment of `\(name)`.")
            }
            if name == ":" {
                // In POSIX mode the assignment outlives this built-in.
                try checkAssignedName(assignment)
            }
        }
        let isDecorative = name == "echo" || name == "printf"
        guard command.redirections.contains(where: { !isDecorative || $0.writes }) else {
            return
        }
        try inventory.add(name, invocation: string(command.start..<command.end), positions: word.origins)
    }

    /// The text that names the executable `word` in an identity.
    private func name(of word: Word) throws -> String {
        guard word.startsWithTilde else {
            let name = try Parser.quoted(word.value)
            return Parser.reservedWords.contains(name) ? "'\(name)'" : name
        }
        // The tilde and the user after it are special only without quotes.
        let user = string(word.value.dropFirst().prefix(while: { $0 != "/" }))
        guard Parser.isPlainExecutableName(user) else {
            throw incomplete("A home directory is not in the usual form.")
        }
        let path = word.value.dropFirst(user.unicodeScalars.count + 2)
        return "~" + user + (word.value.contains("/") ? "/" : "") + (path.isEmpty ? "" : try Parser.quoted(path))
    }

    // MARK: Wrappers

    /// Finds the executable behind the commands that only start another one,
    /// with the environment they give it. Returns `false` when nothing runs.
    private func unwrap(_ words: [Word], into invocation: inout Invocation) throws -> Bool {
        while invocation.index < words.count {
            let start = invocation.index
            let word = words[start]
            // macOS finds `ENV` as well.
            let wrapper = word.isStatic ? word.text.lowercased() : ""
            var next = start + 1
            switch wrapper {
            case "command":
                while let option = optionText(at: next, in: words) {
                    guard option.isEmpty || option.allSatisfy({ "pvV".contains($0) }) else {
                        throw incomplete("An option of `command` is not known.")
                    }
                    next += 1
                    if option.isEmpty {
                        break
                    }
                    if option != "p" {
                        // Only tells what would run.
                        return false
                    }
                }
            case "exec", "nohup":
                if let option = optionText(at: next, in: words) {
                    guard option.isEmpty else {
                        throw incomplete("An option of `\(wrapper)` changes what it runs.")
                    }
                    next += 1
                }
                invocation.startsProcess = invocation.startsProcess || next < words.count
            case "time":
                while let option = optionText(at: next, in: words) {
                    guard let operands = timeOperandCount(of: words[next].text) else {
                        throw incomplete("An option of `time` is not known.")
                    }
                    next += 1 + operands
                    if option.isEmpty {
                        break
                    }
                }
                // Not a reserved word here, so an executable.
                invocation.startsProcess = invocation.startsProcess || next < words.count
            case "env":
                next = try readEnvironment(words, from: next, into: &invocation)
                invocation.startsProcess = invocation.startsProcess || next < words.count
            case "noglob", "nocorrect", "builtin":
                break
            default:
                return true
            }
            guard next < words.count else {
                // The wrapper alone, such as `env` that prints the environment.
                return true
            }
            invocation.index = next
            invocation.isWrapped = true
        }
        return true
    }

    /// The letters of the option at `index`: empty for `--`, `nil` when the word
    /// is no option. A long option keeps a leading dash, as `-` alone does.
    private func optionText(at index: Int, in words: [Word]) -> Substring? {
        guard index < words.count, words[index].value.first == "-" else {
            return nil
        }
        let text = words[index].text
        return text == "-" ? "-" : text == "--" ? "" : text.dropFirst()
    }

    /// Adds the assignments of `env` to `invocation` and returns the index of
    /// what follows them. Its options change what is run or where.
    private func readEnvironment(
        _ words: [Word],
        from start: Int,
        into invocation: inout Invocation
    ) throws -> Int {
        var index = start
        if let option = optionText(at: index, in: words) {
            guard option.isEmpty else {
                throw incomplete("An option of `env` changes what it runs.")
            }
            index += 1
        }
        while index < words.count, words[index].value.contains("=") || !words[index].isStatic {
            var word = words[index]
            if word.assignment == nil {
                // `env` also takes a quoted name.
                let name = word.value.prefix(while: { $0 != "=" })
                guard name.count < word.value.count, Parser.isVariableName(name) else {
                    throw incomplete("An argument of `env` is not in the usual form.")
                }
                word.assignment = Word.Assignment(
                    name: string(name),
                    valueStart: name.count + 1,
                    isPartial: false
                )
            }
            invocation.environment.append(word)
            index += 1
        }
        return index
    }

    /// How many words the option `text` of `time` takes, or `nil` when it is not
    /// known.
    func timeOperandCount(of text: String) -> Int? {
        switch text {
        case "--": 0
        case "-o", "-f": 1
        default: text.dropFirst().allSatisfy { "plhavq".contains($0) } ? 0 : nil
        }
    }

    // MARK: Environment

    private typealias IdentityPart = (text: String, positions: [Int])

    /// The assignments that belong to the identity of `name`: none when all of
    /// them are harmless.
    private func environmentParts(_ environment: [Word], of name: String) throws -> [IdentityPart] {
        let assignments = environment.compactMap { word in word.assignment.map { (word, $0) } }
        let isRelevant = assignments.contains { _, assignment in
            // `IFS= read` is the usual way to read a line as it is.
            !Parser.isHarmlessEnvironmentName(assignment.name) && !(name == "read" && assignment.name == "IFS")
        }
        guard isRelevant else {
            return []
        }
        return try assignments.map { word, assignment in
            let value = word.value[assignment.valueStart...]
            guard word.isStatic, !assignment.isPartial else {
                throw incomplete("The value of `\(assignment.name)` is not fixed.")
            }
            return (
                "\(assignment.name)=\(try Parser.quoted(value, allowingEquals: true))",
                positions(word.start, word.end)
            )
        }
    }

    /// Checks the variables that a built-in assigns through its arguments.
    private func checkVariables(assignedBy name: String, arguments: [Word], of command: SimpleCommand) throws {
        let texts = arguments.map(\.text)
        switch name {
        case "printf" where texts.first?.hasPrefix("-v") == true:
            guard let target = texts.first == "-v" ? arguments.dropFirst().first : nil,
                  target.isStatic, Parser.isVariableName(target.value) else {
                throw incomplete("The variable that `printf` sets is not a plain name.")
            }
            try checkAssignedName(target.text)
            arguments.forEach(noteKeptValue)
        case "print" where texts.prefix(while: { $0.hasPrefix("-") }).contains(where: { $0.contains("v") }):
            throw incomplete("`print` sets a variable.")
        case "test", "[":
            if texts.contains(where: Parser.arithmeticTests.contains) {
                inventory.evaluatesArithmetic = true
                arguments.forEach(noteKeptValue)
                noteEvaluatedOperands(of: arguments)
            }
            guard arguments.allSatisfy(isOneWord), !hasUnfixedOperator(arguments) else {
                throw incomplete("The operators of a test are not fixed.")
            }
        case "set":
            // `-k` makes assignments of all arguments; zsh sets an array with `-A`.
            let options = texts.prefix(while: { $0.hasPrefix("-") && $0 != "--" })
            guard !options.contains(where: { $0.contains("k") }), !texts.contains("keyword") else {
                throw incomplete("`set` changes how the command is read.")
            }
            try texts.forEach(checkAssignedName)
            arguments.forEach(noteKeptValue)
        case _ where Parser.readingBuiltins.contains(name) || Parser.declaringBuiltins.contains(name):
            for text in texts {
                // The value matters too: `declare -n name=PATH` makes an alias.
                try text.split(separator: "=", maxSplits: 1).forEach {
                    try checkAssignedName(String($0.prefix(while: { !"+[?".contains($0) })))
                }
            }
            arguments.forEach(noteKeptValue)
            command.redirections.compactMap(\.target).forEach(noteKeptValue)
        default:
            break
        }
    }

    /// Whether `test` gets `word` as one argument, so that it cannot bring an
    /// operator with it: an expansion must be in one string in double quotes,
    /// without `@` or a flag of zsh, which make more words even there.
    private func isOneWord(_ word: Word) -> Bool {
        guard !word.isStatic, word.expandsText else {
            // `=` is not static for zsh, a number such as `$?` is never split.
            return word.isStatic || !word.value.contains { "*?[{(".unicodeScalars.contains($0) }
        }
        let string = text[word.start..<word.end]
        let content = string.dropFirst().dropLast()
        return string.first == "\"" && string.last == "\""
            && !content.contains { $0 == "\"" || $0 == "@" }
            && !zip(content, content.dropFirst()).contains { opening, flag in
                (opening == "$" || opening == "{") && "=^+~\\".unicodeScalars.contains(flag)
                    || opening == "{" && flag == "("
            }
    }

    /// Whether an expansion stands where `test` expects an operator, which can
    /// then be an arithmetic one: first of two words, or second of three.
    private func hasUnfixedOperator(_ arguments: [Word]) -> Bool {
        let hasExpansion = { (word: Word) in word.value.contains(Parser.expansionMark) }
        return arguments
            .split { $0.isStatic && ["-a", "-o", "!", "(", ")", "]"].contains($0.text) }
            .contains { words in
                switch words.count {
                case 1: false
                case 2, 3: hasExpansion(words[words.startIndex + words.count - 2])
                default: words.contains(where: hasExpansion)
                }
            }
    }

    // MARK: Git

    /// The options of `git` that can make any of its commands run something
    /// else. They come before the command, which must be fixed to find them.
    private func gitOptionParts(name: String, arguments: [Word]) throws -> [IdentityPart] {
        guard (name.lowercased() as NSString).lastPathComponent == "git" else {
            return []
        }
        var parts: [IdentityPart] = []
        var index = 0
        func operand() throws -> Word {
            index += 1
            guard index < arguments.count, arguments[index].isStatic else {
                throw incomplete("An option of `git` is not fixed.")
            }
            return arguments[index]
        }
        while index < arguments.count {
            let word = arguments[index]
            guard word.isStatic else {
                throw incomplete("The options of `git` are not fixed.")
            }
            let option = word.text
            switch option {
            case "-c", "--config-env":
                let value = try operand()
                let prefix = option == "-c" ? "-c " : "--config-env="
                parts.append((
                    prefix + (try Parser.quoted(value.value, allowingEquals: true)),
                    positions(word.start, value.end)
                ))
            case _ where option.hasPrefix("--config-env=") || option.hasPrefix("--exec-path="):
                parts.append((try Parser.quoted(word.value, allowingEquals: true), positions(word.start, word.end)))
            case "-C", "--git-dir", "--work-tree", "--namespace", "--super-prefix", "--attr-source":
                index += 1
            case _ where option.hasPrefix("--") && option.contains("=") || Parser.gitFlags.contains(option):
                break
            case _ where option.hasPrefix("-"):
                throw incomplete("An option of `git` is not known.")
            default:
                return parts
            }
            index += 1
        }
        return parts
    }

    // MARK: Shell programs

    /// Authorizes the commands of a shell `-c` program. Returns whether they are
    /// all the command runs: a program that contains expansions of the outer
    /// shell is not known, so the shell itself needs an authorization as well.
    private mutating func authorizeShellProgram(name: String, arguments: [Word]) throws -> Bool {
        guard Parser.shellNames.contains((name.lowercased() as NSString).lastPathComponent),
              let program = shellProgram(in: arguments) else {
            return false
        }
        guard !program.isStatic else {
            try readProgram(program.value, origins: program.origins)
            return true
        }
        let entries = inventory.entries
        do {
            try readProgram(program.value, origins: program.origins)
        } catch is Parser.IncompleteAnalysis {
            inventory.entries = entries
        }
        return false
    }

    /// The argument of `-c` in the arguments of a shell. Options with an
    /// argument of their own are not modeled: the shell is then authorized as
    /// any other executable.
    private func shellProgram(in arguments: [Word]) -> Word? {
        var hasProgram = false
        for word in arguments {
            let text = word.text
            guard let first = text.first, first == "-" || first == "+", text != "-", text != "--" else {
                return hasProgram && text != "-" && text != "--" ? word : nil
            }
            guard word.isStatic, text.hasPrefix("--") || !text.contains(where: { $0 == "o" || $0 == "O" }) else {
                return nil
            }
            hasProgram = hasProgram || first == "-" && !text.hasPrefix("--") && text.contains("c")
        }
        return nil
    }
}

private extension LocalExecCommandParser {
    /// The operators and options of a test that evaluate their operands.
    static let arithmeticTests: Set<String> = ["-eq", "-ne", "-lt", "-le", "-gt", "-ge", "-v"]

    /// The options of `git` without an argument.
    static let gitFlags: Set<String> = [
        "-p", "--paginate", "-P", "--no-pager", "--bare", "--no-replace-objects", "--no-lazy-fetch",
        "--no-optional-locks", "--no-advice", "--literal-pathspecs", "--no-literal-pathspecs", "--glob-pathspecs",
        "--noglob-pathspecs", "--icase-pathspecs", "--exec-path", "--html-path", "--man-path", "--info-path",
        "--version", "-v", "--help", "-h"
    ]
}
