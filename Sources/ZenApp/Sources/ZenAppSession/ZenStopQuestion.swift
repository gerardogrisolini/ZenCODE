//
//  ZenStopQuestion.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  The question a stop asks during a turn, as the card of the terminal's Esc:
//  what it says, what each button answers, and the turn it is about.
//

import Foundation

/// What a stop stops of a turn in progress.
public enum ZenStopChoice: Sendable {
    /// No sub-agent works: the turn stops.
    case turn
    /// The turn stops; the sub-agents and the background processes go on.
    case coordinatorOnly
    /// The turn and every sub-agent of its session stop.
    case includingSubAgents
    /// Nothing stops.
    case continueTurn

    /// The button title.
    public var title: String {
        switch self {
        case .turn: "Stop"
        case .coordinatorOnly: "Stop Coordinator Only"
        case .includingSubAgents: "Stop Sub-Agents Too"
        case .continueTurn: "Cancel"
        }
    }
}

/// The question a window asks before it stops a turn.
public struct ZenStopQuestion: Identifiable, Equatable, Sendable {
    public static let title = "Stop the turn?"

    public let id: UUID
    /// The sub-agents of the session at work when it was asked, the delegated
    /// coordinator included.
    public let workingSubAgentCount: Int

    public var message: String {
        let goesOn = "The turn goes on until you choose."
        return switch workingSubAgentCount {
        case 0: goesOn
        case 1: "1 sub-agent is working. \(goesOn)"
        default: "\(workingSubAgentCount) sub-agents are working. \(goesOn)"
        }
    }

    /// The answers it offers, in the order of its buttons: what to stop only
    /// while sub-agents work.
    public var choices: [ZenStopChoice] {
        workingSubAgentCount > 0
            ? [.coordinatorOnly, .includingSubAgents, .continueTurn]
            : [.turn, .continueTurn]
    }
}

/// A stop asked during a turn, from the gesture until it is applied or
/// dropped: the turn it is about, and how far the question got.
struct ZenStopRequest {
    enum Target {
        /// The turn `turn` of the exclusive line with that stop and task.
        case line(ZenLineStop, Task<Void, Never>?, turn: UUID)
        /// The turn adopted from Telegram that reserved this prompt.
        case adoptedTelegramTurn(UUID)
    }

    let id = UUID()
    let target: Target
    /// The incarnation and the session of the turn.
    let epoch: UInt64
    let sessionID: String
    /// The requests open at the gesture: the question waits for their answers,
    /// so it never shows over them.
    let requestsAhead: Set<UUID>
    /// The question waits for ``requestsAhead``.
    var isWaiting = false
}
