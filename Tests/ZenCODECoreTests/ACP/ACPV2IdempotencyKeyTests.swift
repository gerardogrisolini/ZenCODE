//
//  ACPV2IdempotencyKeyTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  The `idempotencyKey` of an ACP v2 prompt: a retry never inserts a second
//  message, whether the first one was inserted, waits, or failed.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct ACPV2IdempotencyKeyTests {
    @Test
    func aRecordedKeyAnswersWithTheSameMessage() async throws {
        try await ACPV2PromptTestSession.run { session in
            let handler = try await session.prompt("A", id: 2, key: "k-secret")
            let turn = try await session.played.nextRootTurn()
            // While the turn runs, and once it ended.
            try await session.prompt("A", id: 3, key: "k-secret").value
            #expect(session.lifecycle() == ["inserted 2", "user A", "running", "inserted 3"])
            turn.finish("Done")
            await handler.value
            try await session.prompt("A", id: 4, key: "k-secret").value

            #expect(session.lifecycle().suffix(2) == ["idle end_turn", "inserted 4"])
            #expect(Set((2...4).map { session.messageID(ofPrompt: $0) }).count == 1)
            let wire = session.transport.decodedMessages.map { "\($0)" }.joined()
            #expect(!wire.contains("k-secret"), "keys stay private")
        }
    }

    @Test
    func aKeyOfAWaitingPromptIsAnsweredWithIt() async throws {
        try await ACPV2PromptTestSession.run { session in
            let first = try await session.prompt("A", id: 2)
            let turn = try await session.played.nextRootTurn()
            let held = try await session.prompt("B", id: 3, key: "key")
            try await session.prompt("B", id: 4, key: "key").value
            await session.settle()
            #expect(session.lifecycle() == ["inserted 2", "user A", "running"])
            turn.finish("Done")
            try await session.played.nextRootTurn().finish("Done")
            await first.value
            await held.value

            #expect(session.lifecycle().dropFirst(3) == [
                "idle end_turn", "inserted 3", "inserted 4", "user B", "running", "idle end_turn",
            ])
            #expect(session.messageID(ofPrompt: 3) == session.messageID(ofPrompt: 4))
        }
    }

    @Test
    func cancellingOneRequestOfAKeyCancelsThemAll() async throws {
        try await ACPV2PromptTestSession.run { session in
            let first = try await session.prompt("A", id: 2)
            let turn = try await session.played.nextRootTurn()
            let held = try await session.prompt("B", id: 3, key: "key")
            try await session.prompt("B", id: 4, key: "key").value
            try await session.cancelRequest(4).value
            await held.value
            #expect(session.lifecycle().dropFirst(3) == ["error 3 -32800", "error 4 -32800"])

            // The key is free: the same submission can be sent again.
            let retry = try await session.prompt("B", id: 5, key: "key")
            turn.finish("Done")
            try await session.played.nextRootTurn().finish("Done")
            await first.value
            await retry.value
            #expect(session.lifecycle().suffix(4) == ["inserted 5", "user B", "running", "idle end_turn"])
        }
    }

    @Test
    func aPromptRefusedBeforeItsInsertionLeavesItsKeyFree() async throws {
        try await ACPV2PromptTestSession.run { session in
            try await session.prompt("  ", id: 2, key: "key").value
            let retry = try await session.prompt("A", id: 3, key: "key")
            try await session.played.nextRootTurn().finish("Done")
            await retry.value
            #expect(session.lifecycle() == ["error 2 -32602", "inserted 3", "user A", "running", "idle end_turn"])
        }
    }

    /// Two JSON-RPC requests for one key belong to their session only.
    @Test
    func aKeyBelongsToItsSession() async throws {
        try await ACPV2PromptTestSession.run { session in
            try await session.prompt("/tasks", id: 2, key: "key").value
            try await session.bridge.deliver([
                "jsonrpc": .string("2.0"), "id": .number(3), "method": .string("session/new"),
                "params": .object(["cwd": .string(session.played.workspace.path)]),
            ]).value
            let other = try #require(session.transport.response(id: 3)?["result"] as? [String: Any])
            let otherID = try #require(other["sessionId"] as? String)
            try await session.deliver("session/prompt", id: .number(4), params: [
                "sessionId": .string(otherID),
                "idempotencyKey": .string("key"),
                "prompt": .array([.object(["type": .string("text"), "text": .string("/tasks")])]),
            ]).value
            #expect(session.messageID(ofPrompt: 4) != nil)
            #expect(session.messageID(ofPrompt: 4) != session.messageID(ofPrompt: 2))
        }
    }

    @Test(arguments: [
        (#""""#, false), (#""k""#, true), ("null", true), ("7", false), ("[]", false),
    ])
    func aKeyIsAStringOf1To255Characters(key: String, isValid: Bool) async throws {
        try await expect(key: try JSONDecoder().decode(JSONValue.self, from: Data(key.utf8)), isValid: isValid)
    }

    @Test(arguments: [(255, true), (256, false)])
    func aKeyIsMeasuredInCodePoints(length: Int, isValid: Bool) async throws {
        try await expect(key: .string(String(repeating: "\u{1F511}", count: length)), isValid: isValid)
    }

    private func expect(key: JSONValue, isValid: Bool) async throws {
        try await ACPV2PromptTestSession.run { session in
            try await session.deliver("session/prompt", id: .number(2), params: [
                "idempotencyKey": key,
                "prompt": .array([.object(["type": .string("text"), "text": .string("/tasks")])]),
            ]).value
            #expect(session.lifecycle().first == (isValid ? "inserted 2" : "error 2 -32602"))
            #expect(session.updates("user_message").isEmpty != isValid)
        }
    }
}
