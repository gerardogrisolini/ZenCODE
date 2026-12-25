//
//  ACPV2ChildSessionRaceTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  The child sessions of an ACP v2 session against what can come while the agents
//  work: a resume, with and without its history, the close of the session, and
//  everything at once, in a random order. `ACPV2WireRules` reads the whole wire.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct ACPV2ChildSessionRaceTests {
    private typealias Session = ACPV2PromptTestSession

    private static func resume(_ session: Session, id: Int, replays: Bool) async throws -> Task<Void, Never> {
        try await session.deliver("session/resume", id: .number(Double(id)), params: [
            "cwd": .string(session.played.workspace.path),
            "replayFrom": replays ? .object(["type": .string("start")]) : .null,
        ])
    }

    // MARK: - Resume

    /// The client hears of the child again, with the turn it runs and its marker
    /// when it asked for the history, then of its state, and only then of the state
    /// that lists it; the text goes on under the id it had.
    @Test(arguments: [false, true])
    func aResumeHearsOfTheChildThatWorks(replays: Bool) async throws {
        try await ACPSubAgentTestSession.run(version: .v2) { played in
            let session = Session(played: played)
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await played.nextRootTurn()
            let agent = try await played.startAgent("Worker")
            turn.finish("Done")
            await handler.value
            let child = session.childID(of: agent)
            await agent.emit(.content(String(repeating: "a", count: 2_000)))
            let start = session.transport.messageCount
            try await Self.resume(session, id: 3, replays: replays).value
            #expect(session.transport.response(id: 3)?["result"] != nil)

            let tree = session.tree(from: start)
            #expect(tree.first == "root: update Worker")
            #expect(tree.dropFirst().prefix(3) == [
                "Worker: message Do the work.", "Worker: whole text \(String(repeating: "a", count: 2_000))",
                "Worker: replay_complete",
            ] || !replays)
            #expect(tree.suffix(3) == [
                "Worker: running", "root: mirror Worker running", "root: idle end_turn [\(session.work(of: agent))]",
            ])
            // Exactly one marker for each session, and none without a replay.
            #expect(tree.count { $0.hasSuffix("replay_complete") } == (replays ? 2 : 0))

            await agent.emit(.content(String(repeating: "b", count: 2_000)))
            let ids = session.updates("agent_message_chunk", of: child).map { $0["messageId"] as? String }
            #expect(ids.count == 2)
            #expect(Set(ids).count == 1)
            agent.finish("Done")
            await session.waitForChild(child, line: "idle end_turn")
        }
    }

    /// The agents go on while the history is on its way: what they do waits for
    /// it, in the order it happened.
    @Test
    func whatAnAgentDoesDuringAReplayFollowsIt() async throws {
        try await ACPSubAgentTestSession.run(version: .v2) { played in
            let session = Session(played: played)
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await played.nextRootTurn()
            let agent = try await played.startAgent("Worker")
            turn.finish("Done")
            await handler.value
            let (bridge, sessionID) = (session.bridge, session.sessionID)
            let epoch = await bridge.sessionEpochForTesting(sessionID: sessionID)

            session.played.willSend("session/resume", id: 3, replays: true)
            #expect(await bridge.writer.beginReplay(sessionID: sessionID))
            await bridge.writer.replayChildSessions(of: sessionID)
            let start = session.transport.messageCount
            await agent.emit(.toolCallStarted(Session.toolCall("a")))
            await agent.emit(.toolCallCompleted(Session.toolCall("a"), Session.toolResult))
            agent.finish("Done")
            // The end of the turn is held back too: the agent does not wait.
            while !Task.isCancelled, await bridge.rootActivityForTesting(sessionID: sessionID)?.isQuiet == false {
                await Task.yield()
            }
            #expect(session.tree(from: start).isEmpty)

            await bridge.writer.sendReplayUpdate(sessionID: sessionID, update: .object([
                "sessionUpdate": .string("replay_complete"),
            ]))
            await bridge.writer.endReplay(sessionID: sessionID)
            await bridge.presentCurrentActivity(sessionID: sessionID, epoch: epoch)
            await bridge.writer.answerReplay(sessionID: sessionID, id: .number(3), result: .object([:]))
            #expect(session.tree(from: start).prefix(6) == [
                "root: replay_complete", "Worker: tool a pending", "Worker: tool a completed", "Worker: idle end_turn",
                "root: mirror Worker idle end_turn", "root: tool \(session.played.rowID(of: agent)) completed",
            ])
        }
    }

    // MARK: - Close

    /// Everything the agents asked is withdrawn before the answer of the close,
    /// and nothing of the tree follows it.
    @Test(arguments: ["session/close", "session/delete"])
    func theEndOfTheSessionEndsItsChildren(method: String) async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            let child = session.childID(of: agent)
            let agentID = try #require(agent.agentID)
            await agent.emit(.toolCallStarted(Session.toolCall("call_1")))
            let decision = await session.askPermission(
                "call_1", in: agent, delegatedIdentity: .init(agentID: agentID, rootSessionID: session.sessionID)
            )
            await session.waitForChild(child, line: "ask 1")
            await agent.emit(.content("Unsent"))
            let start = session.transport.messageCount
            try await session.deliver(method, id: .number(9), params: [:]).value
            #expect(await decision.value == nil)
            await agent.emit(.content("Late"))
            agent.finish("Late")
            await session.settle()

            #expect(session.transport.decodedMessages.last?["id"] as? Int == 9)
            #expect(session.trace(of: child, from: start).contains("withdraw 1"))
            #expect(!session.tree().contains { $0.contains("Late") })
        }
    }

    // MARK: - Every interleaving

    /// Agents that stream, call tools, ask permissions, write to each other,
    /// fail, and are closed, among prompts, mentions, resumes with and without the
    /// history, and cancellations of the session and of each agent, in a random
    /// order; at the end the session closes, or rests. In half of the races the
    /// agents have no task, and outlive a cancellation.
    @Test(arguments: Array(1...24) as [UInt64])
    func racingAgentsNeverBreakTheRules(seed: UInt64) async throws {
        let isNested = seed.isMultiple(of: 3)
        try await ACPSubAgentTestSession.run(version: .v2, isAssistant: isNested) { played in
            let session = Session(played: played)
            try await withTaskCancellationHandler {
                try await Self.race(session, seed: seed, isNested: isNested)
            } onCancel: {
                Task { await played.abandon() }
            }
            try Task.checkCancellation()
            try session.expectChildSessionRules(isWhole: true)
        }
    }

    private static func race(_ session: Session, seed: UInt64, isNested: Bool) async throws {
        var random = ACPV2TestRandom(seed: seed)
        let played = session.played
        let hasTasks = seed % 4 < 2
        let agents = RacingAgents(session: session, seed: seed, hasTasks: hasTasks)
        let roots = Task { await agents.playRootTurns() }
        let players = Task { await agents.play() }
        try await session.prompt("Go", id: 2).value
        if hasTasks {
            _ = try await session.bridge.sessionRunner.taskOrchestrator.createTasks(
                sessionID: session.sessionID,
                tasks: (0..<8).map { TaskDefinition(id: "t\($0)", title: "Task \($0)") }
            )
        }
        if isNested { try await agents.create("Lead", isCoordinator: true) }

        var tasks: [Task<Void, Never>] = []
        var resume: Task<Void, Never>?
        var resumeID: Int?
        for id in 3..<80 {
            switch Int.random(in: 0..<17, using: &random) {
            case 0..<3:
                try? await agents.createNext(isNested: isNested)
            case 3..<5:
                tasks.append(try await session.prompt("P\(id)", id: id))
            case 5:
                if Bool.random(using: &random) {
                    tasks.append(try await session.prompt("W\(id)", id: 1_000 + id))
                    await agents.untilATurnWaits()
                }
                tasks.append(try await session.cancel())
            case 6..<8:
                let name = agents.names.randomElement(using: &random) ?? "nobody"
                tasks.append(try await session.prompt("@\(name) M\(id)", id: id))
            case 8:
                if let agentID = agents.ids.randomElement(using: &random) {
                    try? await played.runtime.queuePrompt("Q\(id)", for: agentID)
                }
            case 9..<11:
                if let agentID = agents.ids.randomElement(using: &random) {
                    let destination = [AgentSharedChat.Destination.coordinator, .operator, .peers, .all]
                        .randomElement(using: &random) ?? .all
                    try? await played.send("S\(id)", from: Bool.random(using: &random) ? agentID : nil, to: destination)
                }
            case 11:
                if let agentID = agents.ids.randomElement(using: &random) {
                    _ = try await played.runtime.closeAgent(id: agentID)
                }
            case 12..<15:
                guard let agentID = agents.ids.randomElement(using: &random) else { break }
                let childID = ACPChildSessionID.make(rootSessionID: session.sessionID, agentID: agentID)
                // The client knows a child once it is announced, and what it can
                // cancel, after a resume, once that is answered.
                if resumeID.map({ session.transport.response(id: $0) != nil }) ?? true,
                   session.transport.sessionUpdates().contains(where: { $0["sessionId"] as? String == childID }) {
                    tasks.append(try await session.cancel(childID))
                }
            default:
                // One at a time: a second replay is refused.
                await resume?.value
                resumeID = id
                resume = try await self.resume(session, id: id, replays: Bool.random(using: &random))
            }
            for _ in 0..<Int.random(in: 0..<30, using: &random) { await Task.yield() }
        }
        for task in tasks { await task.value }
        await resume?.value
        if seed.isMultiple(of: 2) {
            try await session.deliver("session/close", id: .number(900), params: [:]).value
            #expect(session.transport.response(id: 900)?["result"] != nil)
        } else {
            await agents.rest()
        }
        roots.cancel()
        players.cancel()
        await session.settle()
        #expect(session.tree().contains { $0.contains(": announce ") }, "the race has agents")
    }
}
