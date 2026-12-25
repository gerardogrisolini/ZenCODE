//
//  TerminalStopConfirmation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//

import Foundation
import ZenCODERuntime

/// What `Esc` stops of a turn in progress.
enum TerminalStopDecision: Equatable, Sendable {
    /// No sub-agent works: the turn stops at once, without a question.
    case withoutAsking
    /// The turn stops; the sub-agents and the background processes go on.
    case coordinatorOnly
    /// The turn and every sub-agent of its session stop.
    case includingSubAgents
    /// Nothing stops.
    case continueTurn
}

/// The question `Esc` asks while sub-agents work: when it is asked and what
/// each key answers, as a pure value. The card that shows it is in
/// `TerminalStopConfirmation+Card.swift`; the keys come from whoever reads the
/// terminal.
struct TerminalStopConfirmation: Equatable, Sendable {
    /// The answer a key reader returns for `Esc`, which the consent card
    /// ignores and this one takes as "Cancel": the turn goes on.
    static let escapeAnswer = "\u{1B}"

    /// The sub-agents of the session at work, the delegated coordinator
    /// included.
    let workingSubAgentCount: Int

    /// `nil` when no sub-agent of `rootSessionID` works: there is nothing to
    /// ask.
    init?(
        snapshots: [DirectSubAgentRuntime.AgentSnapshot],
        rootSessionID: String
    ) {
        let count = snapshots.count { $0.rootSessionID == rootSessionID && $0.status.isPending }
        guard count > 0 else { return nil }
        workingSubAgentCount = count
    }

    /// The decision of one key, or `nil` for a key that answers nothing, which
    /// asks again. Unlike the consent card, Enter has no default: stopping work
    /// takes its own key.
    static func decision(forTerminalAnswer answer: String) -> TerminalStopDecision? {
        if answer == escapeAnswer {
            return .continueTurn
        }
        switch answer.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "o":
            return .coordinatorOnly
        case "s":
            return .includingSubAgents
        case "c":
            return .continueTurn
        default:
            return nil
        }
    }

    /// Asks until a key answers. The end of the input (`Ctrl+D`, a closed
    /// terminal, a cancelled read) stops nothing.
    nonisolated(nonsending) func ask(
        cardPrompt: String,
        readKey: ConsentKeyReader
    ) async -> TerminalStopDecision {
        var prompt = cardPrompt
        while let answer = await readKey(prompt) {
            if let decision = Self.decision(forTerminalAnswer: answer) {
                return decision
            }
            prompt = Self.terminalRetryPrompt()
        }
        return .continueTurn
    }
}
