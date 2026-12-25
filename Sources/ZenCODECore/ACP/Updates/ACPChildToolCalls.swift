//
//  ACPChildToolCalls.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//

import Foundation

/// The tool calls of a child session, by the id their provider gave them.
///
/// A provider can give the id of a finished call to another call, and ACP never
/// lets an id name two of them: the second use of `call_0` is `call_0#2`.
struct ACPChildToolCalls: Sendable {
    /// The id of a call whose provider gave it none.
    private static let unnamedCallID = "call"

    private struct OpenCall {
        let callID: String
        let id: String
    }

    /// The calls the client waits for, in the order they started.
    private var openCalls: [OpenCall] = []
    /// The calls that ended since the turn began: what the runtime tells of one
    /// after that is not another call.
    private var finishedCallIDs = Set<String>()
    private var usedIDs = Set<String>()
    /// How often each id that was given again has been used.
    private var useCounts: [String: Int] = [:]

    /// The ids of the calls that are not final, in the order they started.
    var openIDs: [String] { openCalls.map(\.id) }

    /// The id of the call `callID`, while it is not final.
    func openID(of callID: String) -> String? {
        let callID = Self.named(callID)
        return openCalls.last { $0.callID == callID }?.id
    }

    /// Forgets which calls ended: a new turn begins.
    mutating func beginTurn() {
        finishedCallIDs.removeAll()
    }

    /// Records the start of the call `callID`, and returns the id it has for
    /// the client; `nil` when the client already waits for it.
    mutating func start(_ callID: String) -> String? {
        let callID = Self.named(callID)
        guard !openCalls.contains(where: { $0.callID == callID }) else { return nil }
        finishedCallIDs.remove(callID)
        let id = unusedID(for: callID)
        openCalls.append(OpenCall(callID: callID, id: id))
        return id
    }

    /// Records the end of the call `callID`, and returns its id, and whether the
    /// client has not heard of it: the runtime completes a call it never
    /// started when the turn is cancelled. `nil` when it ended already.
    mutating func finish(_ callID: String) -> (id: String, isNew: Bool)? {
        let callID = Self.named(callID)
        if let index = openCalls.lastIndex(where: { $0.callID == callID }) {
            finishedCallIDs.insert(callID)
            return (openCalls.remove(at: index).id, false)
        }
        guard finishedCallIDs.insert(callID).inserted else { return nil }
        return (unusedID(for: callID), true)
    }

    /// Records the end of every call that is not final, and returns their ids.
    mutating func finishAll() -> [String] {
        finishedCallIDs.formUnion(openCalls.map(\.callID))
        defer { openCalls.removeAll() }
        return openIDs
    }

    private mutating func unusedID(for callID: String) -> String {
        var id = callID
        while !usedIDs.insert(id).inserted {
            useCounts[callID, default: 1] += 1
            id = "\(callID)#\(useCounts[callID] ?? 2)"
        }
        return id
    }

    private static func named(_ callID: String) -> String {
        callID.isEmpty ? unnamedCallID : callID
    }
}
