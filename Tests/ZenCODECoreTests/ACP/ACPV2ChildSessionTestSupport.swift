//
//  ACPV2ChildSessionTestSupport.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  The child sessions of a test session, read as a client reads them.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

extension ZenCODEACPBridge {
    func rootActivityForTesting(sessionID: String) -> ACPSessionActivity? {
        sessions[sessionID]?.activity
    }
}

extension ACPV2PromptTestSession {
    /// Runs `body` with an open session and an agent that works while it rests.
    static func run(withAgent name: String, _ body: (ACPV2PromptTestSession, PlayedTurn) async throws -> Void) async throws {
        try await run { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let agent = try await session.played.startAgent(name)
            turn.finish("Done")
            await handler.value
            try await body(session, agent)
        }
    }

    /// Ends the first execution of `agent`, while the session is idle: it waits
    /// for a message.
    func finish(_ agent: PlayedTurn) async {
        let start = transport.messageCount
        agent.finish("First answer.")
        await wait(for: "idle end_turn", from: start)
    }

    /// The child session that shows the agent of `turn`.
    func childID(of turn: PlayedTurn) -> String {
        ACPChildSessionID.make(rootSessionID: sessionID, agentID: turn.agentID ?? "")
    }

    /// The items of the background list while the agents of `turns` work: their
    /// rows, then their sessions.
    func work(of turns: PlayedTurn...) -> String {
        (turns.map { played.rowID(of: $0) } + turns.map(childID)).joined(separator: ", ")
    }

    /// What the client received of the child session, as ``trace(from:)`` tells
    /// it of the root, and besides `message <text>`, `thought <text>`, `usage
    /// <used>` and `terminal <kind>`. Not its configuration: the played model is
    /// known only once it answers. A replay adds `whole text <text>`, `whole
    /// thought <text>`, `replay_complete`, and `notice <title>`. The chunks of a
    /// text are one line: how many there are depends on the time that passes
    /// between them.
    func trace(of childID: String, from index: Int = 0) -> [String] {
        messages(from: index).filter { $0.sessionID == childID }.map(\.line)
    }

    /// What the client received of the session and its children, one line per
    /// message after the title of the child, or `root`: as ``trace(of:from:)``,
    /// and besides `announce <title>`, `close <title>` when nothing more can be
    /// cancelled, `update <title>` for another change, and `mirror <title>
    /// <state>`; on ACP v1, `current <title> <state>` for the whole announcement
    /// that follows a load or a resume. Without the requests of the client.
    func tree(from index: Int = 0) -> [String] {
        var titles: [String: String] = [sessionID: "root"]
        for update in transport.sessionUpdates() where update["sessionUpdate"] as? String == "subagent_update" {
            guard let id = update["sessionId"] as? String, let title = update["title"] as? String else { continue }
            titles[id] = title
        }
        return messages(from: index).map { message in
            "\(titles[message.sessionID] ?? "?"): \(message.line)"
        }
    }

    /// The text of every message the child session of `turn` received.
    func messages(to turn: PlayedTurn) -> [String] {
        updates("session_message", of: childID(of: turn)).compactMap { update in
            (update["content"] as? [[String: Any]])?.first?["text"] as? String
        }
    }

    /// How the row of the agent's first execution ended, and the text after its
    /// link.
    func rowEnd(of agent: PlayedTurn) -> String? {
        let update = updates("tool_call_update").last { $0["toolCallId"] as? String == played.rowID(of: agent) }
        let texts = (update?["content"] as? [[String: Any]] ?? []).compactMap { item in
            (item["content"] as? [String: Any])?["text"] as? String
        }
        return (update?["status"] as? String).map { "\($0): \(texts.joined())" }
    }

    func waitForChild(_ childID: String, from index: Int = 0, line: String) async {
        await transport.wait { trace(of: childID, from: index).contains(line) }
    }

    /// Checks what the client received so far against ``ACPV2WireRules``.
    func expectChildSessionRules(isWhole: Bool) throws {
        try ACPV2WireRules.check(
            transport.rawMessages, sent: played.sentMessages, rootID: sessionID, version: version, isWhole: isWhole
        )
    }

    private func messages(from index: Int) -> [(sessionID: String, line: String)] {
        let wire = transport.decodedMessages
        var requests: [Int: String] = [:]
        var titles: [String: String] = [:]
        var lines: [(sessionID: String, line: String)] = []
        for (position, message) in wire.enumerated() {
            let params = message["params"] as? [String: Any] ?? [:]
            var line: (sessionID: String, line: String)?
            switch message["method"] as? String {
            case "session/request_permission":
                let (id, asking) = (message["id"] as? Int ?? 0, params["sessionId"] as? String ?? "")
                requests[id] = asking
                line = (asking, "ask \(id)")
            case "$/cancel_request":
                let id = params["requestId"] as? Int ?? 0
                line = (requests[id] ?? "?", "withdraw \(id)")
            case "session/update":
                guard let update = params["update"] as? [String: Any],
                      let sessionID = params["sessionId"] as? String else { break }
                line = Self.childLine(ofUpdate: update, titles: &titles).map { (sessionID, $0) }
            default:
                break
            }
            guard position >= index, let line else { continue }
            if let kind = ["text ", "thought "].first(where: { line.line.hasPrefix($0) }),
               let last = lines.lastIndex(where: { $0.sessionID == line.sessionID }), lines[last].line.hasPrefix(kind) {
                lines[last].line += line.line.dropFirst(kind.count)
            } else {
                lines.append(line)
            }
        }
        return lines
    }

    private static func childLine(ofUpdate update: [String: Any], titles: inout [String: String]) -> String? {
        switch update["sessionUpdate"] as? String {
        case "subagent_update":
            let id = update["sessionId"] as? String ?? ""
            let isNew = titles[id] == nil
            titles[id] = update["title"] as? String ?? titles[id]
            let title = titles[id] ?? "?"
            guard let state = update["state"] as? [String: Any] else {
                if update["title"] == nil, (update["capabilities"] as? [String: Any])?.isEmpty == true {
                    return "close \(title)"
                }
                return "\(isNew ? "announce" : "update") \(title)"
            }
            let kind = update["title"] != nil && update["capabilities"] != nil ? "current" : "mirror"
            return "\(kind) \(title) \(line(ofUpdate: state.merging(["sessionUpdate": "state_update"]) { $1 }) ?? "?")"
        case "session_message":
            return "message \((update["content"] as? [[String: Any]])?.first?["text"] ?? "")"
        case "agent_thought_chunk":
            return "thought \((update["content"] as? [String: Any])?["text"] ?? "")"
        case "usage_update":
            return "usage \(update["used"] ?? "")"
        case "compaction_update":
            return "compaction \(update["status"] ?? "")"
        case "terminal_update":
            return update["exitStatus"] == nil ? "terminal started" : "terminal ended"
        case "terminal_output_chunk":
            return "terminal output"
        case "agent_message", "agent_thought":
            let text = ((update["content"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }.joined()
            return "whole \(update["sessionUpdate"] as? String == "agent_thought" ? "thought" : "text") \(text)"
        case "notice":
            return "notice \(update["title"] ?? "")"
        case "replay_complete":
            return "replay_complete"
        default:
            return line(ofUpdate: update)
        }
    }
}
