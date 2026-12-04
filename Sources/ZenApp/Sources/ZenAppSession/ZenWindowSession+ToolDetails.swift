//
//  ZenWindowSession+ToolDetails.swift
//  ZenApp
//
//  The tool call a row shows when its detail opens.
//

import Foundation
import ToolCore
import ZenCODECore

extension ZenWindowSession {
    /// The result of one tool call of the session the window follows, read when
    /// the operator opens that call's detail and never before: nothing is kept
    /// for a closed detail, and the read is the session's own history
    /// (`ChatSessionController.toolCallDetail(callID:agentID:)`).
    ///
    /// `agentID` names the delegated agent whose tab shows the call; `nil` for
    /// the coordinator's own calls. Answers `nil` for a call the history does
    /// not hold, for a history that is not the window's any more, and after the
    /// window closed.
    public func toolCallDetail(callID: String, agentID: String? = nil) async -> DirectAgentToolResult? {
        guard !isClosed else { return nil }
        return await ZenSubAgentSteps.toolCallDetail(
            callID: callID,
            agentID: agentID,
            in: sessionHost,
            slotID: slotID,
            epoch: current.epoch
        )
    }
}
