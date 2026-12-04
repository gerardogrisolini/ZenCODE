//
//  ChatSessionController+ToolDetails.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 04/12/26.
//

import Foundation
import ToolCore

// MARK: - Tool call details

extension ChatSessionController {
    /// The result of the tool call `callID`, read on demand from the history the
    /// session already holds, for a surface that shows it when the operator asks
    /// for one call's detail.
    ///
    /// Nothing is retained for this: the call is looked up in the history of the
    /// session, which exists for the model, and the result is returned to the
    /// caller. A surface that shows no detail keeps no part of it.
    ///
    /// - Parameters:
    ///   - callID: The id of the tool call (`DirectAgentToolCall/id`), as the
    ///     completion carried it.
    ///   - agentID: The delegated agent that made the call; `nil` for the
    ///     coordinator's own calls. The read is limited to a delegated agent of
    ///     this session, and answers `nil` once the agent ended.
    /// - Returns: The result of the call, or `nil` when no call of the history
    ///     carries `callID`, when more than one does (an id such as `call_0` is
    ///     not unique across a history), or when the agent is gone.
    public func toolCallDetail(callID: String, agentID: String? = nil) async -> DirectAgentToolResult? {
        let callID = callID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !callID.isEmpty else { return nil }
        guard let agentID = agentID?.nilIfBlank else {
            return await coordinatorToolCallDetail(callID: callID)
        }
        guard let transcript = await subAgentTranscript(agentID: agentID) else { return nil }
        return Self.uniqueToolResult(callID: callID, in: transcript.kinds)
    }

    /// The result of the coordinator's call `callID`: the live history of the
    /// session's backend when it is there, so a call of the turn that is running
    /// answers too, then the transcript the controller retains (whose messages a
    /// finished turn adds).
    private func coordinatorToolCallDetail(callID: String) async -> DirectAgentToolResult? {
        if let snapshot = await runtime.snapshotSession(id: sessionID),
           let result = Self.uniqueToolResult(callID: callID, in: snapshot.history) {
            return result
        }
        return Self.uniqueToolResult(callID: callID, in: transcript)
    }

    /// The result of the only tool message of `history` that carries `callID`;
    /// `nil` without one, and with more than one.
    static func uniqueToolResult(
        callID: String,
        in history: [AgentRuntimeMessage]
    ) -> DirectAgentToolResult? {
        var found: DirectAgentToolResult?
        for message in history where message.role == .tool && message.toolCallID == callID {
            guard found == nil else { return nil }
            found = ChatTurnEntry.restoredToolResult(message)
        }
        return found
    }

    /// The result of the only completed call of `kinds` that carries `callID`;
    /// `nil` without one, and with more than one.
    static func uniqueToolResult(
        callID: String,
        in kinds: [ChatTurnEntry.Kind]
    ) -> DirectAgentToolResult? {
        var found: DirectAgentToolResult?
        for kind in kinds {
            guard case let .toolCallCompleted(call, result) = kind, call.id == callID else { continue }
            guard found == nil else { return nil }
            found = result
        }
        return found
    }
}
