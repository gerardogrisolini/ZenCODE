//
//  ACPV2SessionActivityTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  The states of an ACP v2 session besides its prompts: a foreground that waits
//  for the user, the work of the sub-agents in the background, and the turns
//  from the linked Telegram chat.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct ACPV2SessionActivityTests {
    private typealias Session = ACPV2PromptTestSession

    // MARK: - Waiting for the user

    @Test
    func aPermissionThatBlocksTheTurnIsReported() async throws {
        try await Session.run { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            await turn.emit(.toolCallStarted(Session.toolCall("call_1")))
            let decision = await session.askPermission("call_1", in: turn)
            await session.wait(for: "ask 1")
            try await session.answerPermission(1, "allow_once")
            #expect(await decision.value == .allowOnce)
            await turn.emit(.toolCallCompleted(Session.toolCall("call_1"), Session.toolResult))
            turn.finish("Done")
            await handler.value

            #expect(session.trace() == [
                "inserted 2", "user Go", "running", "tool call_1 pending", "requires_action", "ask 1",
                "running", "tool call_1 in_progress", "tool call_1 completed", "idle end_turn",
            ])
        }
    }

    @Test
    func aPermissionBesideWorkThatGoesOnDoesNotBlockTheTurn() async throws {
        try await Session.run { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            await turn.emit(.toolCallStarted(Session.toolCall("call_1")))
            await turn.emit(.toolCallStarted(Session.toolCall("call_2")))
            let decision = await session.askPermission("call_1", in: turn)
            await session.wait(for: "ask 1")
            #expect(session.lifecycle().last == "ask 1", "call_2 still runs")
            #expect(!session.lifecycle().contains("requires_action"))

            // Nothing else can go on now; the answer lets the turn go on.
            await turn.emit(.toolCallCompleted(Session.toolCall("call_2"), Session.toolResult))
            #expect(session.lifecycle().last == "requires_action")
            try await session.answerPermission(1, "reject_once")
            #expect(await decision.value == .denyOnce)
            #expect(session.lifecycle().last == "running")
            turn.finish("Done")
            await handler.value
        }
    }

    @Test
    func anAnswerThatLeavesTheTurnBlockedDoesNotChangeTheState() async throws {
        try await Session.run { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            var decisions: [Task<ChatConsentDecision?, Never>] = []
            for id in 1...2 {
                await turn.emit(.toolCallStarted(Session.toolCall("call_\(id)")))
                decisions.append(await session.askPermission("call_\(id)", in: turn))
                await session.wait(for: "ask \(id)")
            }
            // The refused call only has to end: the turn still waits for the
            // other one.
            try await session.answerPermission(1, "reject_once")
            #expect(await decisions[0].value == .denyOnce)
            await turn.emit(.toolCallCompleted(Session.toolCall("call_1"), Session.toolResult))
            #expect(session.lifecycle().last == "ask 2")
            try await session.answerPermission(2, "allow_once")
            #expect(await decisions[1].value == .allowOnce)
            turn.finish("Done")
            await handler.value

            #expect(session.lifecycle() == [
                "inserted 2", "user Go", "running", "requires_action", "ask 1",
                "running", "requires_action", "ask 2", "running", "idle end_turn",
            ])
        }
    }

    @Test
    func aCancelOfABlockedTurnGoesStraightToIdle() async throws {
        try await Session.run { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            await turn.emit(.toolCallStarted(Session.toolCall("call_1")))
            let decision = await session.askPermission("call_1", in: turn)
            await session.wait(for: "ask 1")
            try await session.cancel()
            await handler.value
            #expect(await decision.value == nil)
            // Too late: the request ended with the turn.
            try await session.answerPermission(1, "allow_once")
            await session.settle()

            #expect(session.trace() == [
                "inserted 2", "user Go", "running", "tool call_1 pending", "requires_action", "ask 1",
                "withdraw 1", "tool call_1 cancelled", "idle cancelled",
            ])
        }
    }

    @Test
    func aPermissionOfASubAgentDoesNotChangeTheState() async throws {
        try await Session.run { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let agent = try await session.played.startAgent("Worker")
            let agentID = try #require(agent.agentID)
            let decision = await session.askPermission(
                "call_1", in: agent,
                delegatedIdentity: .init(agentID: agentID, rootSessionID: session.sessionID)
            )
            // Its own session says that it waits, and the parent repeats it.
            await session.waitForChild(session.childID(of: agent), line: "ask 1")
            #expect(session.tree().suffix(4) == [
                "Worker: tool call_1 pending", "Worker: requires_action", "root: mirror Worker requires_action",
                "Worker: ask 1",
            ])
            turn.finish("Done")
            await handler.value
            try await session.answerPermission(1, "allow_once")
            #expect(await decision.value == .allowOnce)
            agent.finish("Done")
            _ = try await finalStatus(of: agent, in: session)

            #expect(!session.lifecycle().contains { $0.hasPrefix("requires_action") })
        }
    }

    // MARK: - Background

    @Test
    func aSubAgentIsInTheBackgroundUntilItsFinalState() async throws {
        try await Session.run { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let agent = try await session.played.startAgent("Worker")
            let row = session.played.rowID(of: agent)
            turn.finish("Done")
            await handler.value
            // The work goes on, and the list says so when the turn ends.
            #expect(session.lifecycle().last == "idle end_turn [\(session.work(of: agent))]")

            agent.finish("Built")
            await session.wait(for: "idle end_turn")
            let trace = session.trace()
            #expect(trace.suffix(2) == ["tool \(row) completed", "idle end_turn"])
            #expect(trace.firstIndex { $0.contains("tool \(row)") } ?? .max
                < trace.firstIndex { $0.contains("[\(session.work(of: agent))]") } ?? .max)
        }
    }

    /// Also the agent the cancelled turn was waiting for: it goes on without it.
    @Test(arguments: [false, true])
    func aCancelLeavesTheBackgroundAlone(isAwaited: Bool) async throws {
        try await Session.run { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            await turn.emit(.toolCallStarted(Session.toolCall("create", "agent.create")))
            let agent = try await session.played.startAgent("Worker")
            await turn.emit(.toolCallCompleted(Session.toolCall("create", "agent.create"), Session.toolResult))
            let (row, work) = (session.played.rowID(of: agent), session.work(of: agent))
            await session.wait(for: "running [\(work)]")
            if isAwaited {
                await turn.emit(.toolCallStarted(Session.toolCall("wait", "agent.wait")))
                #expect(session.lifecycle().last == "running")
            }
            try await session.cancel()
            await handler.value
            #expect(session.lifecycle().last == "idle cancelled [\(work)]")
            agent.finish("Built")
            await session.wait(for: "idle cancelled")
            #expect(session.trace().suffix(2) == ["tool \(row) completed", "idle cancelled"])
        }
    }

    /// While the turn waits for an agent, its work is the turn's.
    @Test
    func anAgentTheTurnWaitsForIsNotInTheBackground() async throws {
        try await Session.run { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            _ = try await session.bridge.sessionRunner.taskOrchestrator.createTasks(
                sessionID: session.sessionID,
                tasks: ["a", "b"].map { TaskDefinition(id: $0, title: $0) }
            )
            await turn.emit(.toolCallStarted(Session.toolCall("create", "agent.create")))
            let first = try await session.played.startAgent("First", taskID: "a")
            let second = try await session.played.startAgent("Second", taskID: "b")
            await turn.emit(.toolCallCompleted(Session.toolCall("create", "agent.create"), Session.toolResult))
            let (firstWork, secondWork) = (session.work(of: first), session.work(of: second))
            await session.wait(for: "running [\(session.work(of: first, second))]")
            let start = session.transport.messageCount

            let wait = DirectAgentToolCall(
                id: "wait", name: "agent.wait", argumentsObject: ["name": "first"], argumentsJSON: "{}"
            )
            await turn.emit(.toolCallStarted(wait))
            #expect(session.lifecycle().last == "running [\(secondWork)]")
            first.finish("Built")
            _ = try await finalStatus(of: first, in: session)
            await turn.emit(.toolCallCompleted(wait, Session.toolResult))
            // Without a name it waits for every agent that works.
            let waitForAll = Session.toolCall("wait_all", "agent.wait")
            await turn.emit(.toolCallStarted(waitForAll))
            #expect(session.lifecycle().last == "running")
            await turn.emit(.toolCallCompleted(waitForAll, Session.toolResult))
            #expect(session.lifecycle().last == "running [\(secondWork)]")
            turn.finish("Done")
            await handler.value
            #expect(session.lifecycle().last == "idle end_turn [\(secondWork)]")
            #expect(!session.lifecycle(from: start).contains { state in
                firstWork.components(separatedBy: ", ").contains { state.contains($0) }
            })
            second.finish("Built")
            await session.wait(for: "idle end_turn")
        }
    }

    @Test
    func aToolCallOfASubAgentIsNotInTheBackgroundOfTheSession() async throws {
        try await Session.run { session in
            try await session.prompt("/tasks", id: 2).value
            let warmUp = try await session.prompt("Go", id: 3)
            let turn = try await session.played.nextRootTurn()
            let agent = try await session.played.startAgent("Worker")
            turn.finish("Done")
            await warmUp.value
            let (row, child) = (session.played.rowID(of: agent), session.childID(of: agent))
            let edit = DirectAgentToolCall(
                id: "edit", name: "local.edit", argumentsObject: ["path": "App.swift"], argumentsJSON: "{}"
            )
            var start = session.transport.messageCount
            await agent.emit(.toolCallStarted(edit))
            await agent.emit(.toolCallCompleted(edit, Session.toolResult))
            #expect(session.trace(of: child, from: start) == ["tool edit pending", "tool edit completed"])
            #expect(session.trace(from: start).isEmpty)

            // A client that resumes hears of the child and of the row again,
            // whole, and then of the states.
            start = session.transport.messageCount
            let epoch = await session.bridge.sessionEpochForTesting(sessionID: session.sessionID)
            await session.bridge.presentCurrentActivity(sessionID: session.sessionID, epoch: epoch)
            #expect(session.tree(from: start) == [
                "root: update Worker", "root: tool \(row) in_progress", "Worker: running",
                "root: mirror Worker running", "root: idle end_turn [\(row), \(child)]",
            ])
            #expect(session.updates("tool_call_update").last?["title"] as? String == "Worker")
            agent.finish("Built")
            await session.wait(for: "idle end_turn", from: start)
        }
    }

    // MARK: - Telegram

    @Test
    func aTurnFromTelegramIsForegroundWork() async throws {
        try await Session.run { session in
            let telegram = try await TelegramTurns(session)
            let task = telegram.start("From the chat")
            let turn = try await session.played.nextRootTurn()
            #expect(session.lifecycle() == ["running"])
            // A prompt of the editor waits for it, instead of being refused.
            let handler = try await session.prompt("Hello", id: 2)
            await session.settle()
            #expect(session.lifecycle() == ["running"])
            turn.finish("Done")
            await task.value
            await handler.value
            #expect(session.lifecycle() == [
                "running", "idle end_turn", "inserted 2", "user Hello", "running", "idle end_turn",
            ])
        }
    }

    @Test
    func aTurnFromTelegramWaitsForTheCancelledTurnBeforeIt() async throws {
        try await Session.run { session in
            let first = try await session.prompt("A", id: 2)
            let turn = try await session.played.nextRootTurn()
            turn.windDownByHand()
            try await session.cancel().value
            let telegram = try await TelegramTurns(session)
            let task = telegram.start("From the chat")
            await session.settle()
            #expect(session.lifecycle() == ["inserted 2", "user A", "running"])
            turn.finish("Too late")
            await first.value
            try await session.played.nextRootTurn().finish("Done")
            await task.value
            #expect(session.lifecycle() == [
                "inserted 2", "user A", "running", "idle cancelled", "running", "idle end_turn",
            ])
        }
    }

    /// The turn stops to the end, its model request and its tools; the agent
    /// in the background goes on.
    @Test
    func aCancelStopsATurnFromTelegramAndKeepsTheBackground() async throws {
        try await Session.run { session in
            let warmUp = try await session.prompt("Go", id: 2)
            let first = try await session.played.nextRootTurn()
            let agent = try await session.played.startAgent("Worker")
            let work = session.work(of: agent)
            first.finish("Done")
            await warmUp.value

            let telegram = try await TelegramTurns(session)
            let task = telegram.start("From the chat")
            let turn = try await session.played.nextRootTurn()
            let tool = turn.runTool {
                try? await Task.sleep(for: .seconds(3_600))
                return Task.isCancelled
            }
            try await session.cancel().value
            await task.value
            #expect(await tool.value, "the tool of the turn was cancelled")
            #expect(session.lifecycle().last == "idle cancelled [\(work)]")

            agent.finish("Built")
            #expect(try await finalStatus(of: agent, in: session) == "completed")
        }
    }

    @Test
    func aCloseEndsATurnFromTelegram() async throws {
        try await Session.run { session in
            let telegram = try await TelegramTurns(session)
            let task = telegram.start("From the chat")
            _ = try await session.played.nextRootTurn()
            try await session.deliver("session/close", id: .number(9), params: [:]).value
            await task.value
            await session.settle()
            #expect(session.lifecycle() == ["running", "idle cancelled", "ok 9"])
        }
    }

    /// The turn waits for a cancelled one that does not end: the close, or the
    /// shutdown, frees it.
    @Test(arguments: [false, true])
    func theEndOfTheSessionFreesATurnFromTelegramThatWaits(isShutdown: Bool) async throws {
        try await Session.run { session in
            let first = try await session.prompt("A", id: 2)
            let turn = try await session.played.nextRootTurn()
            turn.windDownByHand()
            try await session.cancel().value
            let telegram = try await TelegramTurns(session)
            let task = telegram.start("From the chat")
            await session.settle()
            let end = isShutdown
                ? Task { await session.bridge.shutdown() }
                : try await session.deliver("session/close", id: .number(9), params: [:])
            await task.value
            turn.finish("Too late")
            await first.value
            await end.value
            let ending = isShutdown ? [] : ["idle cancelled", "ok 9"]
            #expect(session.lifecycle() == ["inserted 2", "user A", "running"] + ending)
        }
    }

    /// The turns of the chat, the prompts of the editor (which the chat leaves
    /// only an answer), and cancellations, in a random order: `run` checks that
    /// no turn starts before the state that ends the one before it.
    @Test(arguments: [1, 2, 3, 4, 5, 6] as [UInt64])
    func turnsOfBothChannelsNeverOverlap(seed: UInt64) async throws {
        try await Session.run { session in
            var random = ACPV2TestRandom(seed: seed)
            let telegram = try await TelegramTurns(session)
            let player = Task { await session.playEveryRootTurn() }
            var tasks: [Task<Void, Never>] = []
            for id in 2..<60 {
                switch Int.random(in: 0..<10, using: &random) {
                case 0..<4: tasks.append(try await session.prompt("P\(id)", id: id))
                case 4..<8: tasks.append(telegram.start("T\(id)"))
                default: tasks.append(try await session.cancel())
                }
                for _ in 0..<Int.random(in: 0..<20, using: &random) { await Task.yield() }
            }
            for task in tasks { await task.value }
            player.cancel()
            let states = session.updates("state_update").compactMap { $0["state"] as? String }
            #expect(states.count(where: { $0 == "running" }) == states.count(where: { $0 == "idle" }))
        }
    }

    // MARK: - Version 1

    /// A v1 client gets none of it.
    @Test
    func aV1ConnectionReportsNoState() async throws {
        try await ACPSubAgentTestSession.run { played in
            let session = Session(played: played)
            let (turn, request) = try await played.startPrompt()
            let agent = try await played.startAgent("Worker")
            await turn.emit(.toolCallStarted(Session.toolCall("call_1")))
            let decision = await session.askPermission("call_1", in: turn)
            await played.transport.wait { session.trace().contains { $0.hasPrefix("ask ") } }
            try await session.answerPermission(1, "allow_once")
            #expect(await decision.value == .allowOnce)
            turn.finish("Done")
            await request.value
            agent.finish("Built")
            _ = try await played.finalRow(of: agent)

            let kinds = Set(played.transport.sessionUpdates().compactMap { $0["sessionUpdate"] as? String })
            #expect(kinds.isDisjoint(with: ["state_update", "user_message", "plan_update"]))
            let statuses = played.transport.sessionUpdates().filter { $0["toolCallId"] as? String == "call_1" }
            #expect(statuses.compactMap { $0["status"] as? String } == ["pending"])
            let result = played.transport.response(id: 100)?["result"] as? [String: Any]
            #expect(result?["stopReason"] as? String == "end_turn")
            #expect(result?["messageId"] == nil)
        }
    }

    // MARK: - Support

    /// The final status of the row of `agent`, once it is written.
    private func finalStatus(of agent: PlayedTurn, in session: Session) async throws -> String {
        let row = "tool \(session.played.rowID(of: agent)) "
        func status() -> String? {
            session.trace().last { $0.hasPrefix(row) }.map { String($0.dropFirst(row.count)) }
        }
        await session.transport.wait { ["completed", "failed"].contains(status()) }
        return try #require(status())
    }

    /// Runs turns as the linked chat does, on a slot it drives without a link.
    struct TelegramTurns {
        let host: ChatSessionHost
        let slotID: ChatSlotID
        let channel: TelegramChannel

        init(_ session: ACPV2PromptTestSession) async throws {
            host = await session.bridge.host
            slotID = try #require(await session.bridge.slotIDForTesting(sessionID: session.sessionID))
            channel = try #require(await host.telegramChannelCreatingIfNeeded(in: slotID))
            _ = await session.bridge.setTelegramDrivingForTesting(true, sessionID: session.sessionID)
        }

        func start(_ prompt: String) -> Task<Void, Never> {
            Task { @ChatSessionActor in
                let turn = Task { @ChatSessionActor in
                    _ = try? await host.runTelegramTurn(in: slotID, prompt: prompt)
                }
                channel.activeTurnTask = turn
                await turn.value
                channel.activeTurnTask = nil
            }
        }
    }
}
