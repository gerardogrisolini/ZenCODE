//
//  ACPV2LiveTurnTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore

@Suite(.timeLimit(.minutes(1)))
struct ACPV2LiveTurnTests {
    private var turn = ACPV2LiveTurn()

    private static func text(_ text: String) -> JSONValue {
        .object(["type": .string("text"), "text": .string(text)])
    }

    private static func update(_ kind: String, _ fields: [String: JSONValue]) -> JSONValue {
        .object(fields.merging(["sessionUpdate": .string(kind)]) { $1 })
    }

    private static func toolCall(_ id: String, _ status: String, _ fields: [String: JSONValue] = [:]) -> JSONValue {
        update("tool_call_update", fields.merging([
            "toolCallId": .string(id), "status": .string(status)
        ]) { $1 })
    }

    private static let prompt = update("user_message", [
        "messageId": .string("u1"), "content": .array([text("Hello")])
    ])
    private static let idle = update("state_update", ["state": .string("idle")])

    @Test
    mutating func chunksOfAMessageBecomeOneUnderItsID() {
        let image = JSONValue.object(["type": .string("image"), "data": .string("AA==")])
        turn.record(Self.prompt)
        for content in [Self.text("A"), Self.text("B"), image, Self.text("C")] {
            turn.record(Self.update("agent_message_chunk", ["messageId": .string("a1"), "content": content]))
        }
        turn.record(Self.update("agent_thought_chunk", ["messageId": .string("a1"), "content": Self.text("why")]))

        #expect(turn.messageID == "u1")
        #expect(turn.updates == [
            Self.prompt,
            // The ids are unique within a kind only.
            Self.update("agent_message", [
                "messageId": .string("a1"), "content": .array([Self.text("AB"), image, Self.text("C")])
            ]),
            Self.update("agent_thought", ["messageId": .string("a1"), "content": .array([Self.text("why")])])
        ])
    }

    @Test
    mutating func updatesPatchWhatTheyName() {
        turn.record(Self.prompt)
        turn.record(Self.toolCall("t", "pending", [
            "title": .string("Read"), "content": .array([.string("old")]),
            "_meta": .object(["kept": .bool(true), "changed": .string("old")])
        ]))
        turn.record(Self.toolCall("t", "in_progress", [
            "content": .array([.string("new")]), "_meta": .object(["changed": .string("new")])
        ]))
        turn.record(Self.update("agent_message", ["messageId": .string("a"), "content": .array([Self.text("A")])]))
        turn.record(Self.update("agent_message", ["messageId": .string("a"), "_meta": .object([:])]))
        turn.record(Self.update("agent_message", ["messageId": .string("b"), "content": .array([Self.text("B")])]))
        turn.record(Self.update("agent_message", ["messageId": .string("b"), "content": .null]))

        #expect(turn.updates.dropFirst() == [
            Self.toolCall("t", "in_progress", [
                "title": .string("Read"), "content": .array([.string("new")]),
                "_meta": .object(["kept": .bool(true), "changed": .string("new")])
            ]),
            Self.update("agent_message", [
                "messageId": .string("a"), "content": .array([Self.text("A")]), "_meta": .object([:])
            ]),
            Self.update("agent_message", ["messageId": .string("b"), "content": .array([])])
        ])
    }

    /// Nothing of a turn stays once it ended, but the calls that go on.
    @Test
    mutating func onlyOpenToolCallsOutliveTheTurn() {
        turn.record(Self.prompt)
        turn.record(Self.toolCall("done", "completed"))
        turn.record(Self.toolCall("agent", "in_progress", ["title": .string("Worker")]))
        turn.record(Self.idle)
        #expect(turn.messageID == nil)
        #expect(turn.updates == [Self.toolCall("agent", "in_progress", ["title": .string("Worker")])])

        // Between two turns, what is not a call is not the turn's.
        turn.record(Self.update("agent_message_chunk", ["messageId": .string("x"), "content": Self.text("x")]))
        turn.record(Self.toolCall("other", "failed"))
        #expect(turn.updates.count == 1)

        // It goes on behind the next turn, which it comes before.
        turn.record(Self.update("user_message", ["messageId": .string("u2"), "content": .array([])]))
        turn.record(Self.toolCall("agent", "completed"))
        #expect(turn.updates.first == Self.toolCall("agent", "completed", ["title": .string("Worker")]))
        turn.record(Self.idle)
        #expect(turn.isEmpty)
    }

    @Test
    mutating func whatIsNotTheConversationIsNotRecorded() {
        turn.record(Self.prompt)
        for kind in ["usage_update", "session_info_update", "config_option_update", "available_commands_update",
                     "notice", "plan_update", "_example/unknown"] {
            turn.record(Self.update(kind, ["title": .string("x")]))
        }
        turn.record(Self.update("state_update", ["state": .string("running")]))
        turn.record(.string("not an update"))
        #expect(turn.updates == [Self.prompt])
    }
}
