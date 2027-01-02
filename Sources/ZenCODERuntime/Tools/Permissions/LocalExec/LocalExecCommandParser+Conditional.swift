//
//  LocalExecCommandParser+Conditional.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/12/26.
//

import Foundation

extension LocalExecCommandParser.Reader {
    /// Reads a conditional expression after its `[[`.
    ///
    /// Its operators separate commands in dash, which has no `[[`. The
    /// expression must therefore have the operands that `[[` requires, so that
    /// a command with arguments never passes for one.
    mutating func readConditional() throws {
        var operands: [Word] = []
        var hasGroup = false
        var openGroups = 0
        var followsOperator = false

        func finishOperands() throws {
            let texts = operands.map(\.text)
            let isExpression = switch operands.count {
            case 0: hasGroup
            case 1: !followsOperator || !operands[0].isStatic
            case 2: texts[0].hasPrefix("-")
            case 3: conditionalOperators.contains(texts[1]) && (!followsOperator || !operands[0].isStatic)
            default: false
            }
            guard isExpression else {
                throw incomplete("A conditional expression is not in the usual form.")
            }
            if texts.first == "-v" || operands.count == 3 && arithmeticOperators.contains(texts[1]) {
                inventory.evaluatesArithmetic = true
                operands.forEach(noteKeptValue)
                noteEvaluatedOperands(of: operands)
            }
            operands = []
            hasGroup = false
        }

        while true {
            try skipNewlinesInsideCommand()
            switch current {
            case "&" where scalar(at: 1) == "&", "|" where scalar(at: 1) == "|":
                index += 2
                try finishOperands()
                followsOperator = true
            case "(" where operands.count < 2:
                guard operands.isEmpty, !hasGroup else {
                    throw incomplete("A conditional expression is not in the usual form.")
                }
                index += 1
                openGroups += 1
            case ")":
                guard openGroups > 0 else {
                    throw incomplete("A parenthesis is not balanced.")
                }
                index += 1
                openGroups -= 1
                try finishOperands()
                hasGroup = true
            case nil, "&", "|", ";":
                throw incomplete("A conditional expression is not closed.")
            case "<" where scalar(at: 1) != "(", ">" where scalar(at: 1) != "(":
                var comparison = Word(start: index, end: index + 1)
                append(to: &comparison)
                operands.append(comparison)
            default:
                let isRegularExpression = operands.count == 2 && operands[1].text == "=~"
                let word = try isRegularExpression ? readRegularExpression() : readWord(.argument)
                if !word.isQuoted, word.value == ["]", "]"] {
                    guard openGroups == 0 else {
                        throw incomplete("A parenthesis is not balanced.")
                    }
                    try finishOperands()
                    return
                }
                if operands.isEmpty, word.isPlain("!") {
                    continue
                }
                operands.append(word)
            }
        }
    }

    /// Notes what a test evaluates: the operands of its arithmetic operators, and
    /// the subscript of the name that `-v` looks up.
    func noteEvaluatedOperands(of words: [Word]) {
        for (index, word) in words.enumerated() {
            let next = index + 1 < words.count ? words[index + 1] : nil
            if arithmeticOperators.contains(word.text) {
                // A pattern or a brace can stand for any text, so no other sign.
                [index > 0 ? words[index - 1] : nil, next].compactMap(\.self).forEach {
                    noteEvaluated($0, punctuation: "+- ")
                }
            } else if word.text == "-v", let next, next.text != "]",
                      !next.isStatic || !LocalExecCommandParser.isVariableName(next.value) {
                inventory.evaluatesUnfixedValue = true
            }
        }
    }

    /// Reads the regular expression after `=~`, where parentheses and `|` are
    /// not operators of the shell.
    private mutating func readRegularExpression() throws -> Word {
        let start = index
        var word = Word(start: start, end: start)
        var depth = 0
        loop: while let scalar = current {
            switch scalar {
            case " ", "\t":
                guard depth > 0 else {
                    break loop
                }
                append(to: &word)
            case "\n", ";", "&", "<", ">", "`":
                throw incomplete("A regular expression is not in the usual form.")
            case ")":
                guard depth > 0 else {
                    break loop
                }
                depth -= 1
                append(to: &word)
            case "(":
                depth += 1
                append(to: &word)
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
            default:
                append(to: &word)
            }
        }
        word.end = index
        return word
    }
}

private let arithmeticOperators: Set<String> = ["-eq", "-ne", "-lt", "-le", "-gt", "-ge"]
private let conditionalOperators = arithmeticOperators.union([
    "=", "==", "!=", "=~", "<", ">", "-nt", "-ot", "-ef"
])
