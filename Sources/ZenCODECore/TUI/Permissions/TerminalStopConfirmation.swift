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
    /// "Stop" of the question without a sub-agent at work: the turn stops,
    /// with whatever each loop always stops along with it.
    case turn
    /// The turn stops; the sub-agents and the background processes go on.
    case coordinatorOnly
    /// The turn and every sub-agent of its session stop.
    case includingSubAgents
    /// Nothing stops.
    case continueTurn
}

/// The question `Esc` asks during a turn: what it offers, which depends on
/// whether sub-agents work, and what each key answers, as a pure value. The
/// card that shows it is in `TerminalStopConfirmation+Card.swift`; the keys
/// come from whoever reads the terminal.
struct TerminalStopConfirmation: Equatable, Sendable {
    /// The answer a key reader returns for `Esc`, which the consent card
    /// ignores and this one takes as "Cancel": the turn goes on.
    static let escapeAnswer = "\u{1B}"

    /// The sub-agents of the session at work, the delegated coordinator
    /// included; with none the question is only whether to stop the turn.
    let workingSubAgentCount: Int

    /// Counts the sub-agents of `rootSessionID` at work.
    init(
        snapshots: [DirectSubAgentRuntime.AgentSnapshot],
        rootSessionID: String
    ) {
        workingSubAgentCount = snapshots.count {
            $0.rootSessionID == rootSessionID && $0.status.isPending
        }
    }

    /// The decision of one key, or `nil` for a key that answers nothing, which
    /// asks again. Unlike the consent card, Enter has no default: stopping work
    /// takes its own key.
    func decision(forTerminalAnswer answer: String) -> TerminalStopDecision? {
        if answer == Self.escapeAnswer {
            return .continueTurn
        }
        let subAgentsWork = workingSubAgentCount > 0
        switch answer.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "o":
            return subAgentsWork ? .coordinatorOnly : nil
        case "s":
            return subAgentsWork ? .includingSubAgents : .turn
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
            if let decision = decision(forTerminalAnswer: answer) {
                return decision
            }
            prompt = terminalRetryPrompt()
        }
        return .continueTurn
    }
}
