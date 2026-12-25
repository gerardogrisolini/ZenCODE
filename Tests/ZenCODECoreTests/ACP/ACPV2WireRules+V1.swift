//
//  ACPV2WireRules+V1.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  What the rules of `ACPV2WireRules` are on ACP v1, for a client that declared
//  `subagents`: the state of a child is the one its parent tells, and nothing is
//  told of the background; there are no terminals, no markers, and no withdrawn
//  requests; what comes before the answer of a `session/load` is history.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore

extension ACPV2WireRules {
    /// What a session can be told on ACP v1, as far as ZenCODE does.
    private static let kinds: Set<String> = [
        "user_message_chunk", "agent_message_chunk", "agent_thought_chunk", "tool_call", "tool_call_update", "plan",
        "available_commands_update", "config_option_update", "session_info_update", "usage_update",
        "subagent_update", "session_message",
    ]
    private static let childKinds: Set<String> = [
        "agent_message_chunk", "agent_thought_chunk", "tool_call", "tool_call_update", "config_option_update",
        "usage_update", "subagent_update", "session_message",
    ]

    /// Checks what no message of the wire is on ACP v1.
    func requireV1(_ message: [String: JSONValue]) {
        #expect(message["method"] != .string("$/cancel_request"), "nothing is withdrawn on ACP v1")
        let params = message["params"]?.objectValue ?? [:]
        guard let update = params["update"]?.objectValue else { return }
        let kind = update["sessionUpdate"]?.stringValue ?? "?"
        // The client can have another session.
        let isChild = params["sessionId"]?.stringValue.flatMap(ACPChildSessionID.parse) != nil
        #expect((isChild ? Self.childKinds : Self.kinds).contains(kind), "\(kind) is not of ACP v1")
    }

    /// A call is created once, and first; it has the content and the statuses of
    /// ACP v1. The history of the root repeats its own calls.
    func requireV1(toolCall update: [String: JSONValue], id: String, of sessionID: String) {
        let status = update["status"]?.stringValue
        #expect(status == nil || ["pending", "in_progress", "completed", "failed"].contains(status), "\(update)")
        for item in (update["content"]?.arrayValue ?? []).compactMap(\.objectValue) {
            let type = item["type"]?.stringValue ?? "?"
            #expect(["content", "diff", "session"].contains(type), "\(type) is not of ACP v1")
            #expect(type != "diff" || item["newText"]?.stringValue != nil && item["oldText"] != nil, "\(item)")
        }
        guard sessionID != rootID || id.hasPrefix("acp:") else { return }
        let known = sessions[sessionID]?.toolStatuses[id]
        #expect((known == nil) == (update["sessionUpdate"] == .string("tool_call")), "\(id) is created once, and first")
        #expect(!ACPV2SessionView.isFinal(known), "\(id) of \(sessionID) does not change once final")
    }

    // MARK: - What the parent says

    /// Reads what the parent says of the child `id`: the state is all the client
    /// hears of what it does. What it can do comes last, because the end of an
    /// agent explains why its turn was cancelled.
    mutating func readV1(announcement update: [String: JSONValue], of id: String, answered: Set<Int>) {
        if isLoading, isResumeRead {
            #expect(update["capabilities"] == nil, "what \(id) can do is no history")
            #expect(update["state"] == nil, "what \(id) does is no history")
        }
        if let state = update["state"]?.objectValue {
            #expect(["running", "requires_action", "idle"].contains(state["state"]?.stringValue))
            #expect(Set(state.keys).isSubset(of: ["state", "stopReason", "error"]), "\(state)")
            #expect(state["state"] == .string("idle") || state.count == 1, "\(state)")
            // The whole announcement repeats it.
            if update["title"] == nil, sessions[id]?.isConfirmed != false {
                #expect(sessions[id]?.state != state, "\(id) says what is new")
            }
            if !isLoading { sessions[id]?.confirm() }
            changeState(of: id, to: state, answered: answered)
            sessions[id]?.record(["sessionUpdate": .string("state_update")], isReplayed: false)
        }
        read(capabilities: update["capabilities"], of: id)
    }

    /// The end of the wire of a session that goes on: the client knows what every
    /// child does and what it can send for it, and the rows say the same.
    func endV1() {
        for (id, session) in sessions where id != rootID && parents[id] != nil {
            #expect(!session.owesClose, "\(id) was cancelled by nobody, and is still open")
            guard !session.isClosed else { continue }
            #expect(session.canCancel == true, "the client knows that it can cancel \(id)")
            #expect(session.isConfirmed || session.state == nil, "the client knows what \(id) does")
            #expect(session.rowIDs.isEmpty || openRowIDs(of: session).isEmpty != session.isActive, "\(id) and its rows agree")
        }
    }

    // MARK: - Cancellation

    mutating func promptWasSent(_ id: Int) { cancelledPromptIDs.insert(id) }

    /// The state of the session is told by the answer of its prompts. The client
    /// does not hear of a child while it loads the session.
    mutating func promptWasAnswered(_ id: Int?) {
        guard let id, cancelledPromptIDs.remove(id) != nil, cancelledPromptIDs.isEmpty else { return }
        if restore != nil { stoppingIDs = [] }
        requireStopped()
    }

    // MARK: - Load and resume

    /// Whether a `session/load` is not answered yet.
    var isLoading: Bool { restore?.isLoad == true }

    /// Whether the announcement `update` of the child `id` shows that the agent has
    /// read the load: it does not say what the child can do. Nor does the one of an
    /// agent that is gone, or of one that spoke since the answer before.
    func showsThatLoadWasRead(_ update: [String: JSONValue], of id: String) -> Bool {
        restore?.isLoad == true && restore?.followsAnother == false && sessions[id]?.isClosed != true
            && update["capabilities"] == nil
    }

    /// Nothing is on its way any more: every child that was named since the client
    /// asked was announced again, and from here on it says what it does now.
    mutating func restoreWasAnswered(_ id: Int?) {
        guard let restore, restore.id == id else { return }
        self.restore = nil
        isResumeRead = true
        forgotten.removeAll()
    }
}
