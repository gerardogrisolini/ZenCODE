//
//  LocalExecCommandParser.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//
//  Tells which executables a `local.exec` command string runs, so that the
//  consent gate can ask for each of them. Pure (no side effects).
//

import Foundation

/// Inventories the executables of a `local.exec` command.
///
/// ``Reader`` reads the command once, the way the shells do, and hands every
/// simple command to the identity rules, which skip shell noise (harmless
/// built-ins, decorative `echo`/`printf`, wrappers, keywords) and name the
/// executable that would run. An approval of that name lasts forever and covers
/// any argument, so whatever cannot be told with certainty makes the whole
/// analysis incomplete: a partial list is never returned.
enum LocalExecCommandParser {
    /// An executable the authorization of a command must cover.
    struct AuthorizationCandidate: Equatable, Sendable {
        /// What an "Always" remembers: the executable, preceded by the
        /// environment and followed by the options that can make it run
        /// something else (`GIT_PAGER=cat git`, `git -c key=value`).
        let identity: String
        /// The text of the command that runs it, for display.
        let invocation: String
    }

    /// Outcome of authorization analysis.  In particular, an incomplete
    /// analysis is intentionally distinct from a command which is known to be
    /// safe: callers must obtain consent for the former rather than treating an
    /// empty candidate list as permission to execute.
    enum AuthorizationAnalysis: Equatable, Sendable {
        case safe
        case candidates([AuthorizationCandidate])
        case incomplete(reason: String)
    }

    /// Thrown when the commands a text runs cannot all be told.
    struct IncompleteAnalysis: Error {
        let reason: String
    }

    // MARK: - Limits

    /// Maximum depth of programs inside programs: substitutions and shell `-c`
    /// payloads.
    static let maxProgramDepth = 8

    /// Maximum depth of every nested construct, programs included. It bounds
    /// the recursion of the reader.
    static let maxNesting = 32

    /// Maximum number of distinct candidates of one command.
    static let maxCandidateCount = 64

    /// Stands for a command that was not fully inventoried. It may gate one
    /// exact command, but must never become a reusable or persisted executable
    /// permission.
    static let unanalyzedCommandIdentity = "<command-not-fully-analyzed>"

    static func isNonPersistableIdentity(_ identity: String) -> Bool {
        identity == unanalyzedCommandIdentity
    }

    // MARK: - Analysis

    /// Performs the fail-closed inventory for the local-exec consent gate.
    static func authorizationAnalysis(in command: String) -> AuthorizationAnalysis {
        guard !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .safe
        }
        do {
            let entries = try inventory(of: command)
            guard !entries.isEmpty else {
                // A non-empty shell program can still have effects through its
                // built-ins. Never make this fail open.
                return .incomplete(reason: "No executable could be determined with confidence.")
            }
            return .candidates(entries.map {
                AuthorizationCandidate(identity: $0.identity, invocation: $0.invocation)
            })
        } catch let error as IncompleteAnalysis {
            return .incomplete(reason: error.reason)
        } catch {
            return .incomplete(reason: "The command could not be analyzed.")
        }
    }

    /// The candidates of `command` in order of appearance, without duplicates:
    /// none when nothing in it needs an authorization of its own, only
    /// ``unanalyzedCommandIdentity`` when they cannot all be told or a
    /// redirection writes a file.
    static func authorizationCandidates(in command: String) -> [AuthorizationCandidate] {
        do {
            return try inventory(of: command).map {
                AuthorizationCandidate(identity: $0.identity, invocation: $0.invocation)
            }
        } catch {
            return [AuthorizationCandidate(
                identity: unanalyzedCommandIdentity,
                invocation: command.trimmingCharacters(in: .whitespacesAndNewlines)
            )]
        }
    }

    /// Returns the indices (in `Array(command)`) of the characters that name
    /// what the authorization of `command` covers, sorted and unique: every
    /// occurrence of the identities `authorizationCandidates(in:)` produces,
    /// with the assignments and options that are part of them. For a shell `-c`
    /// invocation the commands of a fixed payload are located, not the shell.
    ///
    /// When the analysis is incomplete the authorization covers the command as a
    /// whole. If that is only because of a file that a redirection writes, or of
    /// what an executable is given (`DIR=$(mktemp -d) swift test`), every
    /// executable is located all the same, the latter by its name alone;
    /// otherwise the result is empty, because a partial list would hide the
    /// executables that are not in it.
    static func executablePositions(in command: String) -> [Int] {
        guard let entries = (try? inventory(of: command))
                ?? (try? inventory(of: command, acceptsUnfixedValues: true)) else {
            return []
        }
        let scalarPositions = Set(entries.flatMap(\.positions))
        guard !scalarPositions.isEmpty else {
            return []
        }
        var positions: [Int] = []
        var scalarIndex = 0
        for (index, character) in command.enumerated() {
            let count = character.unicodeScalars.count
            if (scalarIndex..<(scalarIndex + count)).contains(where: scalarPositions.contains) {
                positions.append(index)
            }
            scalarIndex += count
        }
        return positions
    }

    /// `acceptsUnfixedValues` is for display only: see
    /// ``Inventory/acceptsUnfixedValues``.
    private static func inventory(
        of command: String,
        acceptsUnfixedValues: Bool = false
    ) throws -> [Inventory.Entry] {
        let text = Array(command.unicodeScalars)
        guard !text.contains("\0") else {
            // The shell would receive the text up to the NUL only.
            throw IncompleteAnalysis(reason: "The command contains a NUL character.")
        }
        let inventory = Inventory(textCount: text.count, acceptsUnfixedValues: acceptsUnfixedValues)
        var reader = Reader(text: text, origins: Array(text.indices), inventory: inventory)
        try reader.readList(until: .endOfText)
        try inventory.finish()
        // The programs nested in a command are found before the command itself.
        return inventory.entries
            .map { (first: $0.positions.min() ?? 0, entry: $0) }
            .sorted { $0.first < $1.first }
            .map(\.entry)
    }

    // MARK: - Inventory

    /// What the readers of one command, and of the programs nested in it, found.
    final class Inventory {
        struct Entry {
            let identity: String
            let invocation: String
            /// Positions, in the scalars of the root command, of every
            /// occurrence of the identity.
            var positions: [Int]
        }

        var entries: [Entry] = []
        /// Whether a value the shell keeps holds the text of a substitution
        /// (`x='a[$(cmd)]'`), and whether something evaluates values as
        /// arithmetic: bash runs the substitution when it evaluates that value.
        var keepsSubstitutionText = false
        var evaluatesArithmetic = false
        /// Whether something evaluates as arithmetic a value that is not a number
        /// for certain: the shells read it as an expression, and run the
        /// substitutions in it even if their text comes from a file, the
        /// environment, or the output of a command.
        var evaluatesUnfixedValue = false
        /// Whether a redirection writes a file. The shell does it, so no approval
        /// of an executable covers the command: it is approved as a whole.
        var writesFile = false
        /// Steps left for ``Reader/checkBashMatching(from:)``, so that its
        /// rescans stay proportional to the length of the command.
        var matchingBudget: Int
        /// Whether an executable whose environment or options are not fixed is
        /// listed by its name alone, and a file may be written, instead of making
        /// the analysis incomplete. Such a list must never reach an authorization.
        let acceptsUnfixedValues: Bool

        init(textCount: Int, acceptsUnfixedValues: Bool) {
            matchingBudget = 32 * textCount + 1024
            self.acceptsUnfixedValues = acceptsUnfixedValues
        }

        func add(_ identity: String, invocation: String, positions: [Int]) throws {
            if let index = entries.firstIndex(where: { $0.identity == identity }) {
                entries[index].positions += positions
                return
            }
            guard entries.count < LocalExecCommandParser.maxCandidateCount else {
                throw IncompleteAnalysis(reason: "The command runs too many executables.")
            }
            entries.append(Entry(identity: identity, invocation: invocation, positions: positions))
        }

        func finish() throws {
            if evaluatesUnfixedValue || keepsSubstitutionText && evaluatesArithmetic {
                throw IncompleteAnalysis(reason: "An arithmetic evaluation can run a value of the command.")
            }
            if writesFile, !acceptsUnfixedValues {
                throw IncompleteAnalysis(reason: "A redirection writes a file.")
            }
        }
    }
}
