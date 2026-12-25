//
//  ACPChildSessionID.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//

import Foundation
import ToolCore

/// The id of the child session that shows a delegated agent: the root session,
/// `#`, and the runtime id of the agent (`agent_<uuid>`), which is never given
/// to another agent. It is flat for an agent of a delegated coordinator too:
/// whose child it is, is said by its announcement and not by its id.
enum ACPChildSessionID {
    private static let prefix = Array("#agent_".utf8)
    private static let uuidLength = 36

    static func make(rootSessionID: String, agentID: String) -> String {
        "\(rootSessionID)#\(agentID)"
    }

    /// The root session and the agent a child id names; `nil` for any other id.
    static func parse(_ sessionID: String) -> (rootSessionID: String, agentID: String)? {
        let bytes = sessionID.utf8
        guard bytes.count > prefix.count + uuidLength else { return nil }
        let separator = bytes.index(bytes.endIndex, offsetBy: -(prefix.count + uuidLength))
        let suffix = bytes[separator...]
        guard suffix.starts(with: prefix) else { return nil }
        for (offset, byte) in suffix.dropFirst(prefix.count).enumerated() {
            let isValid = switch offset {
            case 8, 13, 18, 23: byte == UInt8(ascii: "-")
            default: (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
                || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(byte)
            }
            guard isValid else { return nil }
        }
        return (
            String(sessionID[..<separator]),
            String(sessionID[sessionID.index(after: separator)...])
        )
    }

    /// The session the client opened: the root of a child, or the session
    /// itself.
    static func rootSessionID(of sessionID: String) -> String {
        parse(sessionID)?.rootSessionID ?? sessionID
    }

    /// The child sessions a client has to know to read `update`, a
    /// `session/update` of `sessionID`: the session itself, and every other one
    /// the update names. The child a `subagent_update` is about is not among
    /// them: that update announces it.
    static func childSessionIDs(namedBy update: JSONValue, of sessionID: String) -> [String] {
        var ids = [sessionID]
        let fields = update.objectValue ?? [:]
        switch fields["sessionUpdate"]?.stringValue {
        case "session_message":
            ids += ["senderSessionId", "recipientSessionId"].compactMap { fields[$0]?.stringValue }
        case "tool_call", "tool_call_update":
            ids += sessionIDs(of: fields["content"], type: "session")
        case "state_update":
            ids += sessionIDs(of: fields["background"], type: "subagent")
        case "subagent_update":
            ids += sessionIDs(of: fields["state"]?.objectValue?["background"], type: "subagent")
        default:
            break
        }
        return ids.filter { parse($0) != nil }
    }

    private static func sessionIDs(of items: JSONValue?, type: String) -> [String] {
        (items?.arrayValue ?? []).compactMap { item in
            guard let item = item.objectValue, item["type"]?.stringValue == type else { return nil }
            return item["sessionId"]?.stringValue
        }
    }
}
