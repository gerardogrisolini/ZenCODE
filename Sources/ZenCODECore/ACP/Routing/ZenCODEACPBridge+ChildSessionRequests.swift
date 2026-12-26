//
//  ZenCODEACPBridge+ChildSessionRequests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  What a client that reads child sessions can send for the one of a delegated
//  agent: a `session/cancel`, on ACP v2 the `terminal/cancel` of a terminal it shows
//  (`ZenCODEACPBridge+SessionTerminals.swift`), and nothing else. A child is the
//  agent's own to run, and the client writes to it through the session
//  (`ZenCODEACPBridge+SharedChatMention.swift`), on ACP v2. To any other client the
//  form of the id means nothing.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODEACPBridge {
    /// Refuses `method` when its `params` name a child session, also one that is
    /// gone or never was: the form of the id is reserved (``ACPChildSessionID``),
    /// so no session to open can have it.
    func refuseChildSession(in params: [String: Any], of method: String) throws {
        let sessionID: String?
        if protocolVersion == .v2 {
            guard method != "terminal/cancel" else { return }
            sessionID = Self.sessionIDV2(from: params)
        } else {
            sessionID = Self.sessionID(from: params)
        }
        guard method != "session/cancel", sessionID.flatMap(ACPChildSessionID.parse) != nil else { return }
        throw ACPError.invalidParams("\(method) is not available for the session of a sub-agent.")
    }

    /// `session/cancel` of the child session of the agent `agentID`: stops what
    /// the agent does, and nothing of its parent or of the other agents. The
    /// child says how its turn ended when the runtime does, and a turn that ended
    /// by itself meanwhile keeps its own end.
    ///
    /// An agent that works on a task, and a delegated coordinator, end with their
    /// turn: the agent is closed, and its task attempt, or the agents it created,
    /// with it. Any other one is there for the next message.
    ///
    /// Ignored for a child the client can cancel nothing of: its agent is gone, or
    /// its root is not active any more.
    func cancelChildSession(ofAgent agentID: String, rootSessionID: String) async {
        guard sessionRestores[rootSessionID] == nil, !isClosing(rootSessionID) else { return }
        _ = await stopSubAgent(agentID, rootSessionID: rootSessionID)
    }

    /// Stops what the agent of a child session does, as above. Returns the
    /// execution that ends for it; `nil` for an agent that was closed, and for one
    /// that had nothing to stop.
    func stopSubAgent(_ agentID: String, rootSessionID: String) async -> UInt64? {
        guard let endsWithItsTurn = sessions[rootSessionID]?.childSessions.endsWithItsTurn(agentID: agentID) else {
            return nil
        }
        // Whether it works is decided there, in the step that stops it.
        if endsWithItsTurn {
            _ = await sessionRunner.closeSubAgentIfWorking(id: agentID, rootSessionID: rootSessionID)
            return nil
        }
        return await sessionRunner.cancelSubAgentTurn(id: agentID, rootSessionID: rootSessionID)
    }
}
