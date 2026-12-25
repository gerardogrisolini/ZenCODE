//
//  ACPV2SharedChatMentionRaceTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  An ACP v2 prompt for a sub-agent against what can come while it is on its
//  way: a cancellation, a retry, a read of the shared chat, a replay of the
//  session, and other turns. Every step the test depends on is held by hand
//  (`PlayedRoom`).
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

private extension ZenCODEACPBridge {
    func promptedSharedChatMessageCountForTesting(sessionID: String) -> Int? {
        sessions[sessionID]?.promptedSharedChatMessageIDs.count
    }

    /// Builds the state of the session again, as the end of a turn does.
    func rebuildSessionStateForTesting(sessionID: String) {
        guard let live = sessions[sessionID] else { return }
        sessions[sessionID] = sessionState(
            configuration: live.configuration, selectedAgent: live.selectedAgent, inheriting: live
        )
    }
}

@Suite(.timeLimit(.minutes(1)))
struct ACPV2SharedChatMentionRaceTests {
    private typealias Session = ACPV2PromptTestSession

    // MARK: - Cancellations

    enum End: CaseIterable, Sendable { case cancel, cancelRequest, close, delete, shutdown }

    /// Whatever drops the prompt while its handle is looked up answers it, and
    /// nothing is sent.
    @Test(arguments: End.allCases)
    func aMentionDroppedBeforeItIsSentIsNeverSent(end: End) async throws {
        try await Session.run(withAgent: "Worker") { session, _ in
            let (reached, release) = (Gate(), Gate())
            session.room.holdNext(.read, reached: reached, until: release)
            let start = session.transport.messageCount
            let mention = try await session.prompt("@worker Hi", id: 3)
            await reached.pass()
            let ending: Task<Void, Never>
            switch end {
            case .cancel: ending = try await session.cancel()
            case .cancelRequest: ending = try await session.cancelRequest(3)
            case .close: ending = try await session.deliver("session/close", id: .number(9), params: [:])
            case .delete: ending = try await session.deliver("session/delete", id: .number(9), params: [:])
            case .shutdown:
                ending = Task { await session.bridge.shutdown() }
                while await !session.bridge.isShutDown { await Task.yield() }
            }
            await release.open()
            await mention.value
            await ending.value

            let expected = switch end {
            case .cancel, .cancelRequest: ["error 3 -32800"]
            case .close, .delete: ["error 3 -32800", "ok 9"]
            case .shutdown: [String]()
            }
            #expect(session.lifecycle(from: start) == expected)
            #expect(session.room.sendCount == 0)
        }
    }

    /// Once it leaves for the room the message is the agent's: the cancellation
    /// stops the turn, and the mention is inserted.
    @Test
    func aCancellationDoesNotReachAMentionOnItsWay() async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            let work = session.work(of: agent)
            let running = try await session.prompt("Work", id: 3)
            _ = try await session.played.nextRootTurn()
            let (reached, release) = (Gate(), Gate())
            session.room.holdNext(.send, reached: reached, until: release)
            let start = session.transport.messageCount
            let mention = try await session.prompt("@worker Hi", id: 4)
            await reached.pass()
            try await session.cancelRequest(4).value
            try await session.cancel().value
            await running.value
            // A close waits for the message, which it does not drop either.
            let close = try await session.deliver("session/close", id: .number(9), params: [:])
            await session.settle()
            await release.open()
            await mention.value
            await close.value
            #expect(session.lifecycle(from: start) == [
                "idle cancelled [\(work)]",
                "inserted 4", "user @worker Hi", "running [\(work)]", "idle end_turn [\(work)]", "ok 9",
            ])
            #expect(session.room.sendCount == 1)
        }
    }

    // MARK: - Retries

    @Test(arguments: [PlayedRoom.Moment.read, .send, .sent])
    func aRetryIsAnsweredWithTheFirstRequest(moment: PlayedRoom.Moment) async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            let work = session.work(of: agent)
            let (reached, release) = (Gate(), Gate())
            session.room.holdNext(moment, reached: reached, until: release)
            let start = session.transport.messageCount
            let mention = try await session.prompt("@worker Hi", id: 3, key: "key")
            await reached.pass()
            try await session.prompt("@worker Hi", id: 4, key: "key").value
            await session.settle()
            #expect(session.lifecycle(from: start).isEmpty)
            await release.open()
            await mention.value
            #expect(session.lifecycle(from: start) == [
                "inserted 3", "inserted 4", "user @worker Hi", "running [\(work)]", "idle end_turn [\(work)]",
            ])

            // The conversation never holds the message, but its key stays known
            // while a turn runs, and once it has ended.
            let handler = try await session.prompt("Work", id: 5)
            let turn = try await session.played.nextRootTurn()
            try await session.prompt("@worker Hi", id: 6, key: "key").value
            turn.finish("Done")
            await handler.value
            try await session.prompt("@worker Hi", id: 7, key: "key").value
            #expect(Set([3, 4, 6, 7].map { session.messageID(ofPrompt: $0) }).count == 1)
            #expect(session.messageID(ofPrompt: 7) != nil)
            #expect(session.room.sendCount == 1)
        }
    }

    @Test
    func aRetryOfAMentionThatFailsFailsWithIt() async throws {
        try await Session.run(withAgent: "Worker") { session, _ in
            let (reached, release) = (Gate(), Gate())
            session.room.onNext(.send) {
                await reached.open()
                await release.pass()
                throw AgentSharedChat.Error.unavailable
            }
            let start = session.transport.messageCount
            let mention = try await session.prompt("@worker Hi", id: 3, key: "key")
            await reached.pass()
            try await session.prompt("@worker Hi", id: 4, key: "key").value
            await release.open()
            await mention.value
            #expect(session.trace(from: start) == ["error 3 -32603", "error 4 -32603"])
            try await session.prompt("@worker Hi", id: 5, key: "key").value
            #expect(try await session.roomMessages().map(\.text) == ["Hi"])
        }
    }

    // MARK: - The prompts behind it

    /// The second message does not overtake the first, whose handle takes
    /// longer to look up.
    @Test
    func mentionsAreDeliveredInTheOrderTheyArrived() async throws {
        try await Session.run(withAgent: "Worker") { session, _ in
            let (reached, release) = (Gate(), Gate())
            session.room.holdNext(.read, reached: reached, until: release)
            let start = session.transport.messageCount
            let first = try await session.prompt("@worker One", id: 3)
            await reached.pass()
            let others = [
                try await session.prompt("@worker Two", id: 4),
                try await session.prompt("@worker Three", id: 5),
            ]
            await session.settle()
            #expect(session.room.sendCount == 0)
            // One that is dropped holds nobody back.
            try await session.cancelRequest(4).value
            await release.open()
            for handler in [first] + others { await handler.value }
            #expect(session.lifecycle(from: start).filter { !$0.contains("[") } == [
                "error 4 -32800", "inserted 3", "user @worker One", "inserted 5", "user @worker Three",
            ])
            #expect(try await session.roomMessages().map(\.text) == ["One", "Three"])
        }
    }

    /// A mention holds the queue only while its handle is looked up.
    @Test
    func thePromptBehindAMentionDoesNotWaitForItsDelivery() async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            let work = session.work(of: agent)
            let (looking, look) = (Gate(), Gate())
            session.room.holdNext(.read, reached: looking, until: look)
            let (sending, send) = (Gate(), Gate())
            session.room.holdNext(.send, reached: sending, until: send)
            let start = session.transport.messageCount
            let mention = try await session.prompt("@worker Hi", id: 3)
            await looking.pass()
            let handler = try await session.prompt("Work", id: 4)
            await session.settle()
            #expect(session.lifecycle(from: start).isEmpty)
            await look.open()
            await sending.pass()
            let turn = try await session.played.nextRootTurn()
            #expect(session.lifecycle(from: start) == ["inserted 4", "user Work", "running [\(work)]"])
            await send.open()
            await mention.value
            #expect(session.lifecycle(from: start).dropFirst(3) == ["inserted 3", "user @worker Hi"])
            turn.finish("Done")
            await handler.value
        }
    }

    // MARK: - Reads of the room

    /// The room is read, as a prompt that ends does, after it got the message
    /// and before its sender knows: the message shows in the session of the
    /// agent, once.
    @Test(arguments: [false, true])
    func aReadThatComesFirstWritesNoMessageOfItsOwn(isAgentIdle: Bool) async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            if isAgentIdle { await session.finish(agent) }
            let (bridge, sessionID) = (session.bridge, session.sessionID)
            let epoch = await bridge.sessionEpochForTesting(sessionID: sessionID)
            session.room.onNext(.sent) {
                for _ in 0..<2 {
                    await bridge.presentSharedChatMessages(sessionID: sessionID, epoch: epoch, endsPrompt: true)
                }
            }
            try await session.prompt("@worker Look here.", id: 3).value
            await bridge.presentSharedChatMessages(sessionID: sessionID, epoch: epoch, endsPrompt: true)
            func shown() -> Int {
                session.messages(to: agent).count { $0.contains("Look here.") }
            }
            await session.transport.wait { shown() > 0 }
            await session.settle()
            #expect(shown() == 1)
            #expect(session.chunks.isEmpty)
            #expect(await bridge.promptedSharedChatMessageCountForTesting(sessionID: sessionID) == 0)
        }
    }

    /// The agent closes as soon as it gets the message: its session has it all the
    /// same, and the root session nothing but the prompt.
    @Test(arguments: [false, true])
    func aMessageWhoseAgentClosesIsNotWrittenOnItsOwn(isAgentIdle: Bool) async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            if isAgentIdle { await session.finish(agent) }
            let (bridge, sessionID) = (session.bridge, session.sessionID)
            let epoch = await bridge.sessionEpochForTesting(sessionID: sessionID)
            let runtime = try session.played.runtime
            let agentID = try #require(agent.agentID)
            session.room.onNext(.sent) {
                _ = await runtime.closeAgent(id: agentID)
                await bridge.rebuildSessionStateForTesting(sessionID: sessionID)
                await bridge.presentSharedChatMessages(sessionID: sessionID, epoch: epoch, endsPrompt: true)
            }
            try await session.prompt("@worker Look here.", id: 3).value
            await bridge.presentSharedChatMessages(sessionID: sessionID, epoch: epoch, endsPrompt: true)
            await session.settle()
            #expect(session.messageID(ofPrompt: 3) != nil)
            #expect(try await session.roomMessages().map(\.text) == ["Look here."])
            #expect(session.messages(to: agent).count { $0.contains("Look here.") } == 1)
            #expect(session.updates("session_message").isEmpty)
            #expect(session.chunks.isEmpty)
        }
    }

    // MARK: - Replays

    private static func resume(_ session: Session, id: Int) async throws {
        try await session.deliver("session/resume", id: .number(Double(id)), params: [
            "cwd": .string(session.played.workspace.path),
            "replayFrom": .object(["type": .string("start")]),
        ]).value
        #expect(session.transport.response(id: id)?["result"] != nil)
    }

    /// The mention has its own id in its own place, and takes neither from the
    /// message that opened the turn.
    @Test
    func aReplayDuringTheTurnKeepsTheIDOfEveryMessage() async throws {
        try await ACPSubAgentTestSession.run(version: .v2) { played in
            let session = Session(played: played)
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await played.nextRootTurn()
            _ = try await played.startAgent("Worker")
            await turn.emit(.content("A"))
            try await session.prompt("@worker Hi", id: 3).value
            await turn.emit(.content("B"))
            #expect(await session.bridge.writer.replayedTurn(sessionID: session.sessionID).turn.messageID
                == session.messageID(ofPrompt: 2))

            let start = session.transport.messageCount
            try await Self.resume(session, id: 4)
            let messages = session.transport.sessionUpdates(from: start, of: session.sessionID)
                .filter { $0["messageId"] != nil }
            let ids = messages.map { $0["messageId"] as? String }
            #expect(Set(ids).count == ids.count, "each message is whole, and there once")
            #expect(ids.first == session.messageID(ofPrompt: 2))
            // The row of the agent may have split the text of the turn in two.
            let userIDs = messages.filter { $0["sessionUpdate"] as? String == "user_message" }.map { $0["messageId"] as? String }
            #expect(userIDs == [session.messageID(ofPrompt: 2), session.messageID(ofPrompt: 3)])
            #expect(messages.dropFirst().first?["sessionUpdate"] as? String == "agent_message")
            #expect(session.updates("state_update").last?["state"] as? String == "running")
            turn.finish("AB")
            await handler.value
            #expect(await session.bridge.writer.replayedTurn(sessionID: session.sessionID).turn.messageID == nil)
        }
    }

    /// The turn of the chat has no message on the wire: the history tells of it,
    /// and the mention does not stand for it.
    @Test
    func aMentionOpensNoTurnDuringOneFromTelegram() async throws {
        try await ACPSubAgentTestSession.run(version: .v2) { played in
            let session = Session(played: played)
            let warmUp = try await session.prompt("Go", id: 2)
            let first = try await played.nextRootTurn()
            _ = try await played.startAgent("Worker")
            first.finish("Done")
            await warmUp.value
            let telegram = try await ACPV2SessionActivityTests.TelegramTurns(session)
            let task = telegram.start("From the chat")
            let turn = try await played.nextRootTurn()
            try await session.prompt("@worker Hi", id: 3).value
            #expect(await session.bridge.writer.replayedTurn(sessionID: session.sessionID).turn.messageID == nil)

            let start = session.transport.messageCount
            try await Self.resume(session, id: 4)
            let ids = session.transport.sessionUpdates(from: start).compactMap { $0["messageId"] as? String }
            #expect(!ids.contains(try #require(session.messageID(ofPrompt: 3))))
            #expect(session.updates("state_update").last?["state"] as? String == "running")
            turn.finish("Done")
            await task.value
        }
    }

    // MARK: - Every interleaving

    /// Mentions, some sent twice, among prompts, turns from Telegram, and
    /// cancellations, in a random order. `run` checks that no turn overlaps
    /// another and that every inserted message is reported once; here, that the
    /// room got exactly the messages that were inserted.
    @Test(arguments: [1, 2, 3, 4, 5, 6, 7, 8] as [UInt64])
    func racingMentionsNeverBreakTheRules(seed: UInt64) async throws {
        try await Session.run(withAgent: "Worker") { session, _ in
            var random = ACPV2TestRandom(seed: seed)
            let telegram = seed.isMultiple(of: 2)
                ? try await ACPV2SessionActivityTests.TelegramTurns(session) : nil
            let player = Task { await session.playEveryRootTurn() }
            var tasks: [Task<Void, Never>] = []
            var mentions: [Int] = []
            for id in 3..<80 {
                switch Int.random(in: 0..<10, using: &random) {
                case 0..<5:
                    mentions.append(id)
                    tasks.append(try await session.prompt("@worker M\(id)", id: id, key: "key \(id)"))
                    if Bool.random(using: &random) {
                        tasks.append(try await session.prompt("@worker M\(id)", id: 1_000 + id, key: "key \(id)"))
                    }
                case 5..<7:
                    tasks.append(try await session.prompt("P\(id)", id: id))
                case 7:
                    tasks.append(try await session.cancel())
                case 8:
                    tasks.append(try await session.cancelRequest(mentions.randomElement(using: &random) ?? 0))
                default:
                    if let telegram { tasks.append(telegram.start("T\(id)")) }
                }
                for _ in 0..<Int.random(in: 0..<15, using: &random) { await Task.yield() }
            }
            for task in tasks { await task.value }
            player.cancel()

            let sent = try await session.roomMessages().map(\.text)
            let inserted = session.trace().filter { $0.hasPrefix("user @worker ") }.map { String($0.dropFirst(13)) }
            #expect(sent.sorted() == inserted.sorted())
            #expect(Set(sent).count == sent.count, "a retry sends nothing again")
            for id in mentions {
                #expect(session.messageID(ofPrompt: id) != nil || session.transport.errorCode(id: id) == -32800)
            }
        }
    }
}
