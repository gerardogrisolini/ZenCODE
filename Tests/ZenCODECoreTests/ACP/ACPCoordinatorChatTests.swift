//
//  ACPCoordinatorChatTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/12/26.
//
//  An ACP v2 prompt for the coordinator, `@coordinator …`: it goes to the live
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
}
