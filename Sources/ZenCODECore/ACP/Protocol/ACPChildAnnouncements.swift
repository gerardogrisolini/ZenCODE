//
//  ACPChildAnnouncements.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//

import Foundation
import ToolCore

/// What the client was told of the child sessions of a root session, as
/// ``ACPWriter`` wrote it: enough to announce a child again, and, on ACP v2, to
/// replay the turn it runs.
///
/// A client that loads or resumes the root forgets its children, so each has to be
/// announced again, after its parent, before anything that names it. Whoever
/// writes for a child cannot know that a resume came first, but the writer sees
/// every message in its final order: ``messages(for:of:)`` puts the missing
/// announcements before it.
///
/// A resume that replays the history begins with the children
/// (``replay(unansweredIDs:)``).
/// Each child announced until the answer also gets its own `replay_complete`,
/// once: after its history, or right after an announcement that is not part of
/// the replay.
///
/// ACP v1 has no markers: for its client, what comes before the answer of a
/// `session/load` is history. So no announcement says until then what a child does
/// or what can be sent for it (``beginLoad(_:)``), and whoever answers says it
/// next.
struct ACPChildAnnouncements: Sendable {
    typealias Message = (sessionID: String, update: JSONValue)

    private struct Child {
        let parentID: String
        /// What the parent said of the child, without what it was doing and what
        /// the client could do with it: both are current only when somebody
        /// reports them.
        var fields: [String: JSONValue] = [:]
        /// Whether the client can do nothing more with it: its agent is gone.
        var isClosed = false
        /// What the client was told of the turn it runs.
        var turn = ACPV2LiveTurn(of: .child)

        /// The announcement of a replay. The directory of an agent that is gone
        /// may be gone too, and nothing current follows to say it.
        var replayedFields: [String: JSONValue] {
            guard isClosed else { return fields }
            return fields.filter { ["sessionUpdate", "sessionId", "title", "description"].contains($0.key) }
        }
    }

    private var children: [String: Child] = [:]
    /// The children in the order they were announced: a parent comes before its
    /// own.
    private var ids: [String] = []
    /// The children announced since the client last forgot them.
    private var knownIDs = Set<String>()
    /// The children that had their marker in the replay in progress; `nil` when
    /// there is none.
    private var markedIDs: Set<String>?
    /// The `session/load` requests of an ACP v1 client nobody answered yet.
    private var loads = Set<UInt64>()

    /// Whether nothing is kept.
    var isEmpty: Bool { children.isEmpty && loads.isEmpty }

    /// The client resumes the root.
    mutating func forget() {
        knownIDs.removeAll()
    }

    /// Nothing more is told of the child `id`, now or in a replay.
    mutating func remove(_ id: String) {
        children[id] = nil
        knownIDs.remove(id)
        ids.removeAll { $0 == id }
    }

    // MARK: - Replay

    /// Whether the resume that asked for the history is not answered yet.
    var isReplaying: Bool { markedIDs != nil }

    /// The client resumes the root and asked for its history.
    mutating func beginReplay() {
        forget()
        markedIDs = []
    }

    /// An ACP v1 client loads the root with the request `id`.
    mutating func beginLoad(_ id: UInt64) {
        forget()
        loads.insert(id)
    }

    /// That request was answered, or failed.
    mutating func endLoad(_ id: UInt64) {
        loads.remove(id)
    }

    /// The history of the children, for the replay that began: the announcement
    /// of all of them, because a message can name any, and then, on ACP v2, for
    /// each, the turn it runs and its marker. A turn that ended is recorded nowhere: the
    /// child says so, once it is past its marker. So it does for messages that no
    /// turn answers: those of an agent that is gone, and of the children
    /// `unansweredIDs`.
    mutating func replay(unansweredIDs: Set<String> = []) -> [Message] {
        var messages: [Message] = []
        for id in ids {
            guard let child = children[id], knownIDs.insert(id).inserted else { continue }
            messages.append((child.parentID, .object(child.replayedFields)))
        }
        for id in ids {
            guard let child = children[id], markedIDs?.contains(id) == false else { continue }
            let turn = child.turn.updates
            // The end of a turn can still be on its way here: that turn is told.
            let isUnanswered = child.isClosed || unansweredIDs.contains(id) && !child.turn.isActive
            if !isUnanswered {
                messages += turn.map { (id, $0) }
            }
            mark(id, in: &messages)
            if child.turn.hasEndedTurn || isUnanswered && !turn.isEmpty {
                messages.append((id, Self.missingHistoryNotice))
            }
        }
        return messages
    }

    /// The resume was answered: nothing more is part of its replay.
    mutating func endReplay() {
        markedIDs = nil
    }

    private static let missingHistoryNotice = JSONValue.object([
        "sessionUpdate": .string("notice"),
        "severity": .string("info"),
        "title": .string("Earlier turns are not shown"),
        "description": .string("ZenCODE replays only the turn a sub-agent is running, not the ones it ended."),
    ])

    // MARK: - Live messages

    /// The messages that write `update` in `sessionID`: itself, after the
    /// announcement of every child it names that the client does not know.
    mutating func messages(for update: JSONValue, of sessionID: String) -> [Message] {
        var messages: [Message] = []
        for id in ACPChildSessionID.childSessionIDs(namedBy: update, of: sessionID) {
            announce(id, in: &messages)
        }
        guard var fields = update.objectValue, fields["sessionUpdate"]?.stringValue == "subagent_update",
              let childID = fields["sessionId"]?.stringValue else {
            messages.append((sessionID, update))
            return messages
        }
        let recorded = record(fields, of: childID, parentID: sessionID)
        let isKnown = knownIDs.contains(childID)
        if !loads.isEmpty {
            fields["state"] = nil
            fields["capabilities"] = nil
            // The kind and the id alone say nothing.
            if isKnown, fields.count == 2 { return messages }
        }
        // A patch would leave a client that forgot the child without the rest.
        messages.append((sessionID, .object(isKnown ? fields : recorded.merging(fields) { $1 })))
        if knownIDs.insert(childID).inserted {
            mark(childID, in: &messages)
        }
        return messages
    }

    /// Remembers `update`, written live in the child `id`, as part of the turn it
    /// runs.
    mutating func recordTurn(_ update: JSONValue, of id: String) {
        children[id]?.turn.record(update)
    }

    /// Whether the child `id` was ever announced, and is not forgotten for good.
    func contains(_ id: String) -> Bool {
        children[id] != nil
    }

    /// The announcement of the child `id`, for a request that names it.
    mutating func announcement(of id: String) -> [Message] {
        var messages: [Message] = []
        announce(id, in: &messages)
        return messages
    }

    private mutating func announce(_ id: String, in messages: inout [Message]) {
        guard !knownIDs.contains(id), let child = children[id] else { return }
        announce(child.parentID, in: &messages)
        messages.append((child.parentID, .object(child.fields)))
        knownIDs.insert(id)
        mark(id, in: &messages)
    }

    /// Adds the marker of `id` during a replay, unless it had it.
    private mutating func mark(_ id: String, in messages: inout [Message]) {
        guard markedIDs?.insert(id).inserted == true else { return }
        messages.append((id, .object(["sessionUpdate": .string("replay_complete")])))
    }

    private mutating func record(
        _ fields: [String: JSONValue],
        of childID: String,
        parentID: String
    ) -> [String: JSONValue] {
        if children[childID] == nil {
            children[childID] = Child(parentID: parentID)
            ids.append(childID)
        }
        for (name, value) in fields {
            switch name {
            case "state":
                break
            case "capabilities":
                children[childID]?.isClosed = value == .object([:])
            default:
                children[childID]?.fields[name] = value == .null ? nil : value
            }
        }
        return children[childID]?.fields ?? fields
    }
}
