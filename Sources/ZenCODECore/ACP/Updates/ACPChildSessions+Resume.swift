//
//  ACPChildSessions+Resume.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  What a client that loads or resumes the root hears again of its children: as
//  they are now, and not what it was told of them.
//

import Foundation
import ToolCore

extension ACPChildSessions {
    /// The children whose last messages are no turn for a replay to repeat (see
    /// ``ACPChildSession/leavesMessagesUnanswered``).
    var unansweredSessionIDs: Set<String> {
        Set(children.values.filter { !$0.isRunning && $0.leavesMessagesUnanswered }.map(\.id))
    }

    /// The children a client that resumes the root hears of again: the ones
    /// that are not over, processes included.
    private var currentAgentIDs: [String] {
        agentIDs.filter { children[$0].map { !$0.isClosed || !$0.activity.isQuiet } ?? false }
    }

    /// Announces every current child again, as it is and with what the client can
    /// send for it, a parent before its children.
    mutating func repeatAnnouncements() {
        for agentID in currentAgentIDs {
            announceAgain(agentID)
        }
    }

    /// Reports the state of every current child again, a child before the parent
    /// that can list it.
    mutating func repeatStates() {
        for child in currentAgentIDs.reversed().compactMap({ children[$0] }) {
            write(child.activity.update, to: child.id)
            write(ACPChildSession.update(of: child.id, ["state": .object(child.activity.snapshot)]),
                  to: parentSessionID(of: child))
        }
    }

    /// Both for an ACP v1 client whose `session/load` or `session/resume` was
    /// answered, where the announcement carries the state too. `closedAgentIDs`
    /// are the agents that were gone when it asked: whoever ended since then is
    /// told here, because the client takes what came before the answer as history.
    mutating func repeatCurrent(except closedAgentIDs: Set<String>) {
        for agentID in agentIDs where !closedAgentIDs.contains(agentID) {
            announceAgain(agentID, state: children[agentID]?.foregroundState)
        }
    }
}
