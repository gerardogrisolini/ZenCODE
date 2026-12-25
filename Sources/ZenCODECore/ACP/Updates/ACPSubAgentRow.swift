//
//  ACPSubAgentRow.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//

import Foundation
import ToolCore

/// The row of one execution of a sub-agent, as it is owed to the client (see
/// ``ACPSubAgentRowPresentation``).
struct ACPSubAgentRow: Sendable {
    enum Status: String, Sendable {
        case pending
        case inProgress = "in_progress"
        case completed
        case failed

        var isFinal: Bool { self == .completed || self == .failed }
    }

    let id: String
    let agentID: String
    let revision: UInt64
    let title: String
    /// The child session that shows the agent's work, which the row links to;
    /// `nil` when the row shows it itself.
    let childSessionID: String?
    var status: Status
    var activity = ACPSubAgentActivity()
    /// The final output or the error, once the execution is over.
    var outcome: String?
    /// Whether the client received the row's `tool_call`.
    var isAnnounced = false
    /// Whether the client is owed an update.
    var hasChanges = true
    /// Whether the final state was taken to be written: nothing is added
    /// to the row any more.
    var isSealed = false

    /// The row's update: the whole content, because ACP replaces it, and
    /// what never changes of the row when `describesRow`.
    func update(describesRow: Bool) -> JSONValue {
        let link: [JSONValue] = childSessionID.map { id in
            [.object(["type": .string("session"), "sessionId": .string(id)])]
        } ?? []
        var fields: [String: JSONValue] = [
            "sessionUpdate": .string(isAnnounced ? "tool_call_update" : "tool_call"),
            "toolCallId": .string(id),
            "status": .string(status.rawValue),
            "content": .array(link + [activity.text, outcome].compactMap { $0?.nilIfBlank }.map { text in
                .object([
                    "type": .string("content"),
                    "content": .object(["type": .string("text"), "text": .string(text)])
                ])
            })
        ]
        if describesRow {
            fields["title"] = .string(title)
            fields["kind"] = .string(ACPToolKind.other.rawValue)
        }
        return .object(fields)
    }

    /// Gives the row its final state. `false` when it already had one.
    mutating func close(as status: Status, outcome: String?) -> Bool {
        guard !self.status.isFinal else { return false }
        self.status = status
        self.outcome = outcome ?? (status == .failed ? "Interrupted." : nil)
        hasChanges = true
        return true
    }
}
