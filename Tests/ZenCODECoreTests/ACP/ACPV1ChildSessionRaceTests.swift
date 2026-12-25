//
//  ACPV1ChildSessionRaceTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  The child sessions of an ACP v1 session against everything that can come while
//  the agents work, in a random order. `ACPV2WireRules`, in its form for ACP v1,
//  reads the whole wire.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct ACPV1ChildSessionRaceTests {
    private typealias Session = ACPV2PromptTestSession

    /// Agents that stream, call tools, ask permissions, read the client's files,
    /// write to each other, fail, and are closed, among prompts, loads, resumes, and
    /// cancellations of the session and of each agent; at the end the session closes,
    /// or rests. In half of the races the agents have no task, and outlive a
    /// cancellation.
    @Test(arguments: Array(1...24) as [UInt64])
    func racingAgentsNeverBreakTheRules(seed: UInt64) async throws {
        let isNested = seed.isMultiple(of: 3)
        try await Session.runV1(isAssistant: isNested, capabilities: [
            "fs": .object(["readTextFile": .bool(true)]),
        ]) { session in
            try await Self.race(session, seed: seed, isNested: isNested)
            #expect(session.tree().contains { $0.contains(": announce ") }, "the race has agents")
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
        var restore: Task<Void, Never>?
        var restoreID: Int?
        for id in 3..<80 {
            switch Int.random(in: 0..<16, using: &random) {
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
                if let agentID = agents.ids.randomElement(using: &random) {
                    try? await played.runtime.queuePrompt("Q\(id)", for: agentID)
                }
            case 8..<10:
                if let agentID = agents.ids.randomElement(using: &random) {
                    let destination = [AgentSharedChat.Destination.coordinator, .operator, .peers, .all]
                        .randomElement(using: &random) ?? .all
                    try? await played.send("S\(id)", from: Bool.random(using: &random) ? agentID : nil, to: destination)
                }
            case 10:
                if let agentID = agents.ids.randomElement(using: &random) {
                    _ = try await played.runtime.closeAgent(id: agentID)
                }
            case 11..<14:
                guard let agentID = agents.ids.randomElement(using: &random) else { break }
                let childID = ACPChildSessionID.make(rootSessionID: session.sessionID, agentID: agentID)
                if canCancel(childID, afterAnswer: restoreID, in: session) {
                    tasks.append(try await session.cancel(childID))
                }
            default:
                await restore?.value
                restoreID = id
                restore = try await session.restore(Bool.random(using: &random) ? "session/load" : "session/resume", id: id)
            }
            for _ in 0..<Int.random(in: 0..<30, using: &random) { await Task.yield() }
        }
        for task in tasks { await task.value }
        await restore?.value
        if seed.isMultiple(of: 2) {
            try await session.deliver("session/close", id: .number(900), params: [:]).value
            #expect(session.transport.response(id: 900)?["result"] != nil)
        } else {
            await agents.rest()
        }
        roots.cancel()
        players.cancel()
    }

    /// Whether the client knows that it can cancel the child: it was told, and
    /// since the answer to its last load or resume, if any.
    private static func canCancel(_ childID: String, afterAnswer id: Int?, in session: Session) -> Bool {
        var start = 0
        if let id {
            guard let answer = session.position(ofAnswer: id) else { return false }
            start = answer
        }
        let last = session.announcements(of: childID, in: start..<session.transport.messageCount)
            .last { $0["capabilities"] != nil }
        return (last?["capabilities"] as? [String: Any])?["cancel"] != nil
    }
}
