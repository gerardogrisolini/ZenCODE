//
//  AgentSharedChat+Destination.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Whether a live mention still reaches the agent it names.
//

extension AgentSharedChat.Destination {
    /// Whether the destination still names a current recipient, for every
    /// channel that lets the operator mention an agent.
    ///
    /// The room also accepts a display name as a direct identifier, an
    /// ambiguous fallback a live mention must not use: a direct destination is
    /// current only when it names one active agent by its stable id in the
    /// roster. Any other destination (the coordinator, the broadcast, several
    /// recipients) is always current, and then `participants` is not called.
    public nonisolated(nonsending) func isCurrent(
        participants: () async -> [AgentSharedChat.Participant]
    ) async -> Bool {
        guard case let .direct(identifiers) = self,
              identifiers.count == 1,
              let identifier = identifiers.first else {
            return true
        }
        return await participants().contains {
            $0.kind == .agent && $0.isActive && $0.id == identifier
        }
    }
}
