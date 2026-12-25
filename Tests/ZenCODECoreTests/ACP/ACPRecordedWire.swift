//
//  ACPRecordedWire.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore

/// A real wire, for the tests of its rules (`ACPV2WireRules`): they change one
/// thing of it, and the rules must find it.
struct ACPRecordedWire {
    /// One message of the wire: who it is of, what it says.
    struct Line {
        var message: [String: JSONValue]

        var sessionID: String? { message["params"]?.objectValue?["sessionId"]?.stringValue }
        var update: [String: JSONValue] {
            get { message["params"]?.objectValue?["update"]?.objectValue ?? [:] }
            set {
                var params = message["params"]?.objectValue ?? [:]
                params["update"] = .object(newValue)
                message["params"] = .object(params)
            }
        }
        var kind: String? { update["sessionUpdate"]?.stringValue }
    }

    var lines: [Line]
    var sent: [ACPV2ClientMessage]
    let rootID: String
    let childID: String
    var version = ACPProtocolVersion.v2

    /// What `session` received so far, about the agent of `turn` among others.
    init(_ session: ACPV2PromptTestSession, childOf turn: PlayedTurn) throws {
        lines = try session.transport.rawMessages.map { data in
            Line(message: try #require(JSONDecoder().decode(JSONValue.self, from: data).objectValue))
        }
        sent = session.played.sentMessages
        rootID = session.sessionID
        childID = session.childID(of: turn)
        version = session.version
    }

    func check() throws {
        try ACPV2WireRules.check(
            lines.map { try JSONEncoder().encode(JSONValue.object($0.message)) },
            sent: sent, rootID: rootID, version: version, isWhole: true
        )
    }

    /// The child session of the agent the cancelled turn waited for.
    func awaitedID() throws -> String {
        try #require(sent.lazy.compactMap(\.awaitedIDs.first).first)
    }

    /// Moves the line at `index` before the one at `other`.
    mutating func move(_ index: Int, before other: Int) {
        lines.insert(lines.remove(at: index), at: other)
    }

    /// The position of the `number`th line that satisfies `condition`.
    func index(_ number: Int = 0, where condition: (Line) -> Bool) throws -> Int {
        let indices = lines.indices.filter { condition(lines[$0]) }
        return try #require(indices.dropFirst(number).first)
    }

    mutating func change(_ index: Int, _ change: (inout [String: JSONValue]) -> Void) {
        change(&lines[index].update)
    }

    /// Without changing where the client sent its messages.
    mutating func remove(_ index: Int) {
        lines[index].message = ["jsonrpc": .string("2.0"), "id": .string("removed"), "result": .null]
    }

    mutating func swap(_ first: Int, _ second: Int) { lines.swapAt(first, second) }

    mutating func repeatLine(_ index: Int) { lines.insert(lines[index], at: index + 1) }
}
