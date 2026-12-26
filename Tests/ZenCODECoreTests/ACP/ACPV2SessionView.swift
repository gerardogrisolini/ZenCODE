//
//  ACPV2SessionView.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//

import Foundation
import ToolCore

/// What a client knows of one session, the root or a child, as `ACPV2WireRules`
/// reads it from the wire.
struct ACPV2SessionView {
    /// A message or a tool call of a turn, as far as it was told: its text, or its
    /// status.
    struct Entry: Equatable {
        let id: String
        var value: String
    }

    /// What the history of a child is made of.
    static let historyKinds: Set<String> = [
        "session_message", "agent_message", "agent_thought", "tool_call_update", "compaction_update", "subagent_update",
        "replay_complete",
    ]

    /// The last `state_update`, without its kind.
    var state: [String: JSONValue]?
    /// The state the parent mirrored last.
    var mirror: [String: JSONValue]?
    var toolStatuses: [String: String] = [:]
    var liveTerminals: [String] = []
    var endedTerminals = Set<String>()
    var messageIDs = Set<String>()

    /// Whether the client can cancel it; `nil` when it was not told, since it last
    /// asked to resume.
    var canCancel: Bool?
    private(set) var isClosed = false
    /// The cancellations the client sent and no turn ended for yet. One that
    /// meets the end of a turn covers the next one, if its work was there already.
    var cancelRequests = 0
    /// Whether its turn was cancelled, and not by the client: then its agent is
    /// gone, which comes next.
    var owesClose = false

    /// Whether ``state`` is what it does now. An ACP v1 client does not know it from
    /// the moment it asks to load or resume, until it is told again.
    var isConfirmed = true

    /// The rows of the root that link to it.
    var rowIDs = Set<String>()
    /// The row of the turn that ended since the last state of the root.
    var endingRowID: String?

    /// The turn that runs, as it was told live.
    private(set) var turn: [Entry] = []
    /// Whether a replay leaves out something it was told.
    private(set) var hasGap = false
    /// The same, as the replay in progress repeats it.
    var replayed: [Entry] = []
    var owesNotice = false

    private var wasActive = false

    var isActive: Bool { (state?["state"]?.stringValue ?? "idle") != "idle" }

    /// Whether nothing runs, as far as it was told.
    var isQuiet: Bool { !isActive && (state?["background"]?.arrayValue ?? []).isEmpty }

    /// Whether all that came since its last turn are messages.
    var isUnanswered: Bool {
        !isActive && !turn.isEmpty && turn.allSatisfy { $0.id.hasPrefix("session_message") }
    }

    var openToolCalls: [String] {
        toolStatuses.filter { !Self.isFinal($0.value) }.keys.sorted()
    }

    static func isFinal(_ status: String?) -> Bool {
        ["completed", "failed", "cancelled"].contains(status)
    }

    /// Whether `capabilities` let the client cancel the child.
    static func canCancel(_ capabilities: JSONValue?) -> Bool {
        capabilities?.objectValue?["cancel"]?.objectValue != nil
    }

    /// The number of the execution the row `id` shows: `acp:work:<agent>:<n>`.
    static func execution(ofRow id: String) -> Int {
        id.split(separator: ":").last.flatMap { Int($0) } ?? 0
    }

    /// What the turn showed last, if that is the text or the reasoning it streams:
    /// a message it receives does not end it.
    var lastStreamedID: String? {
        turn.last { !$0.id.hasPrefix("session_message") }.flatMap { $0.id.hasPrefix("agent_") ? $0.id : nil }
    }

    /// What came before is of a turn whose end the client may not have heard of.
    mutating func confirm() {
        guard !isConfirmed else { return }
        isConfirmed = true
        turn = []
    }

    /// Its agent is gone: what it had not answered it never will.
    mutating func close() {
        isClosed = true
        owesClose = false
        hasGap = hasGap || !turn.isEmpty
        turn = []
    }

    /// Adds `update` to the turn it belongs to: the one that runs, or its replay.
    mutating func record(_ update: [String: JSONValue], isReplayed: Bool) {
        let kind = update["sessionUpdate"]?.stringValue ?? ""
        switch kind {
        case "session_message", "agent_message", "agent_thought":
            let texts = (update["content"]?.arrayValue ?? []).compactMap { $0.objectValue?["text"]?.stringValue }
            set(texts.joined(), of: "\(kind) \(update["messageId"]?.stringValue ?? "")", isReplayed: isReplayed)
        case "agent_message_chunk", "agent_thought_chunk":
            let id = "\(kind.dropLast("_chunk".count)) \(update["messageId"]?.stringValue ?? "")"
            let text = (turn.first { $0.id == id }?.value ?? "")
                + (update["content"]?.objectValue?["text"]?.stringValue ?? "")
            set(text, of: id, isReplayed: isReplayed)
        case "tool_call", "tool_call_update":
            guard let status = update["status"]?.stringValue else { return }
            set(status, of: "call \(update["toolCallId"]?.stringValue ?? "")", isReplayed: isReplayed)
        case "compaction_update":
            let id = "compaction \(update["compactionId"]?.stringValue ?? "")"
            set(update["status"]?.stringValue ?? "", of: id, isReplayed: isReplayed)
        case "state_update":
            // What comes between two turns is what the next one answers.
            if wasActive, !isActive {
                turn = []
                hasGap = true
            }
            wasActive = isActive
        default:
            break
        }
    }

    private mutating func set(_ value: String, of id: String, isReplayed: Bool) {
        guard !isClosed || isReplayed else {
            hasGap = true
            return
        }
        var entries = isReplayed ? replayed : turn
        if let index = entries.firstIndex(where: { $0.id == id }) {
            entries[index].value = value
        } else {
            entries.append(Entry(id: id, value: value))
        }
        if isReplayed { replayed = entries } else { turn = entries }
    }
}
