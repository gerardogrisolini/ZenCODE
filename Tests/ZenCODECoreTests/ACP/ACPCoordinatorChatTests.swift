//
//  ACPCoordinatorChatTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/12/26.
//
//  An ACP prompt for the coordinator, `@coordinator …`: it goes to the live
//  chat, and the coordinator reads it in the turn that runs, or in a turn of
//  its own.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct ACPCoordinatorChatTests {
    private typealias Session = ACPV2PromptTestSession

    /// Reads the coordinator's mailbox as a tool round of a running turn does.
    private static func readInTheRunningTurn(_ played: ACPSubAgentTestSession) async throws -> [String] {
        try await played.runtime.drainCoordinatorSharedChatMessages(rootSessionID: played.sessionID).map(\.text)
    }

    private static func expectChatPrompt(_ prompt: String, with text: String) {
        #expect(prompt.contains("[Live chat messages]"))
        #expect(prompt.contains(text))
        #expect(!prompt.contains("@coordinator"), "the mention is no prompt of the turn")
    }

    // MARK: - ACP v2

    @Test(arguments: ["@coordinator Hi there", "  @Coordinator\nHi there\n"])
    func aCoordinatorAtRestReadsItsChatInATurnOfItsOwn(prompt: String) async throws {
        try await Session.run { session in
            let start = session.transport.messageCount
            let handler = try await session.prompt(prompt, id: 2)
            let turn = try await session.played.nextRootTurn()
            Self.expectChatPrompt(turn.prompt, with: "Hi there")
            turn.finish("Done")
            await handler.value

            #expect(session.lifecycle(from: start) == [
                "inserted 2", "user \(prompt)", "running", "idle end_turn",
            ])
            let messages = try await session.roomMessages()
            #expect(messages.map(\.text) == ["Hi there"])
            #expect(messages.first?.sender.kind == .operator)
            #expect(messages.first?.recipientIDs == [AgentSharedChat.coordinatorID(for: session.sessionID)])
            #expect(session.chunks.isEmpty, "the client shows the message already")
        }
    }

    @Test
    func aRunningTurnReadsTheMessageAndNoOtherTurnStarts() async throws {
        try await Session.run { session in
            let running = try await session.prompt("Work", id: 2)
            let turn = try await session.played.nextRootTurn()
            let start = session.transport.messageCount
            let mention = try await session.prompt("@coordinator Stop there.", id: 3)
            await session.wait(for: "user @coordinator Stop there.", from: start)

            // Answered at once, beside the turn.
            #expect(session.lifecycle(from: start) == ["inserted 3", "user @coordinator Stop there."])
            #expect(try await Self.readInTheRunningTurn(session.played) == ["Stop there."])
            turn.finish("Done")
            await running.value
            await mention.value
            #expect(session.lifecycle(from: start).dropFirst(2) == ["idle end_turn"])
        }
    }

    @Test
    func aMessageNoToolRoundReadStartsATurnBeforeTheLaterPrompts() async throws {
        try await Session.run { session in
            let running = try await session.prompt("Work", id: 2)
            let turn = try await session.played.nextRootTurn()
            let start = session.transport.messageCount
            let mention = try await session.prompt("@coordinator One more thing.", id: 3)
            await session.wait(for: "user @coordinator One more thing.", from: start)
            let next = try await session.prompt("Next", id: 4)
            turn.finish("Done")

            let chatTurn = try await session.played.nextRootTurn()
            Self.expectChatPrompt(chatTurn.prompt, with: "One more thing.")
            chatTurn.finish("Done")
            let later = try await session.played.nextRootTurn()
            #expect(later.prompt.contains("Next"))
            later.finish("Done")
            for handler in [running, mention, next] { await handler.value }
            #expect(session.lifecycle(from: start) == [
                "inserted 3", "user @coordinator One more thing.",
                "idle end_turn",
                "running", "idle end_turn",
                "inserted 4", "user Next", "running", "idle end_turn",
            ])
        }
    }

    @Test
    func aCancellationStartsNoTurnForTheMessage() async throws {
        try await Session.run { session in
            let running = try await session.prompt("Work", id: 2)
            _ = try await session.played.nextRootTurn()
            let start = session.transport.messageCount
            let mention = try await session.prompt("@coordinator Hi", id: 3)
            await session.wait(for: "user @coordinator Hi", from: start)
            try await session.cancel().value
            await running.value
            await mention.value

            #expect(session.lifecycle(from: start) == [
                "inserted 3", "user @coordinator Hi", "idle cancelled",
            ])
            // The message stays in the chat for the next turn.
            #expect(try await Self.readInTheRunningTurn(session.played) == ["Hi"])
        }
    }

    /// The client was shown the message: it is told how that ends also when the
    /// turn is cancelled on its way.
    @Test(arguments: ["@coordinator Hi", "@all Hi"])
    func aTurnCancelledBeforeItStartsIsReported(prompt: String) async throws {
        try await Session.run { session in
            let (reached, release) = (Gate(), Gate())
            session.room.holdNext(.drain, reached: reached, until: release)
            let start = session.transport.messageCount
            let mention = try await session.prompt(prompt, id: 2)
            await reached.pass()
            #expect(session.lifecycle(from: start) == ["inserted 2", "user \(prompt)"])
            try await session.cancel().value
            await release.open()
            await mention.value
            #expect(session.lifecycle(from: start) == [
                "inserted 2", "user \(prompt)", "running", "idle cancelled",
            ])
        }
    }

    // MARK: - ACP v1

    private static func send(_ text: String, id: Int, to played: ACPSubAgentTestSession) -> Task<Void, Never> {
        Task { [bridge = played.bridge, sessionID = played.sessionID] in
            await bridge.handleMessage([
                "jsonrpc": "2.0", "id": id, "method": "session/prompt",
                "params": [
                    "sessionId": sessionID,
                    "prompt": [["type": "text", "text": text]] as [[String: Any]],
                ] as [String: Any],
            ])
        }
    }

    private static func stopReason(of id: Int, in played: ACPSubAgentTestSession) -> String? {
        (played.transport.response(id: id)?["result"] as? [String: Any])?["stopReason"] as? String
    }

    /// Whether the room of `played` has the message `text`, waiting for it.
    private static func published(_ text: String, in played: ACPSubAgentTestSession) async throws {
        let runtime = try played.runtime
        while await !runtime.sharedChatTranscriptMessages(rootSessionID: played.sessionID)
            .contains(where: { $0.text == text }) {
            await Task.yield()
        }
    }

    @Test
    func aV1CoordinatorAtRestReadsItsChatInTheRequest() async throws {
        try await ACPSubAgentTestSession.run { played in
            let request = Self.send("@coordinator Hi", id: 2, to: played)
            let turn = try await played.nextRootTurn()
            Self.expectChatPrompt(turn.prompt, with: "Hi")
            turn.finish("Done")
            await request.value
            #expect(Self.stopReason(of: 2, in: played) == "end_turn")
        }
    }

    @Test
    func aV1MessageReadByTheRunningTurnEndsItsRequestWithoutATurn() async throws {
        try await ACPSubAgentTestSession.run { played in
            let (turn, running) = try await played.startPrompt("Work")
            let mention = Self.send("@coordinator Hi", id: 2, to: played)
            try await Self.published("Hi", in: played)
            #expect(try await Self.readInTheRunningTurn(played) == ["Hi"])
            turn.finish("Done")
            await running.value
            await mention.value
            #expect(Self.stopReason(of: 2, in: played) == "end_turn")
        }
    }

    @Test
    func aV1MessageTheRunningTurnDidNotReadGetsATurnAfterIt() async throws {
        try await ACPSubAgentTestSession.run { played in
            let (turn, running) = try await played.startPrompt("Work")
            let mention = Self.send("@coordinator Hi", id: 2, to: played)
            try await Self.published("Hi", in: played)
            #expect(played.transport.response(id: 2) == nil)
            turn.finish("Done")
            let chatTurn = try await played.nextRootTurn()
            Self.expectChatPrompt(chatTurn.prompt, with: "Hi")
            chatTurn.finish("Done")
            await running.value
            await mention.value
            #expect(Self.stopReason(of: 2, in: played) == "end_turn")
        }
    }

    @Test
    func aV1CancellationEndsTheRequestThatWaits() async throws {
        try await ACPSubAgentTestSession.run { played in
            let (_, running) = try await played.startPrompt("Work")
            let mention = Self.send("@coordinator Hi", id: 2, to: played)
            try await Self.published("Hi", in: played)
            await played.bridge.handleMessage([
                "jsonrpc": "2.0", "method": "session/cancel",
                "params": ["sessionId": played.sessionID] as [String: Any],
            ])
            await running.value
            await mention.value
            #expect(Self.stopReason(of: 2, in: played) == "cancelled")
        }
    }
}
