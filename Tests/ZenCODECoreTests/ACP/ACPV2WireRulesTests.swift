//
//  ACPV2WireRulesTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  The checker of the wire finds what it is there for: a real wire keeps the
//  rules, and the same wire with one fault breaks them.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct ACPV2WireRulesTests {
    private typealias Session = ACPV2PromptTestSession

    private typealias Wire = ACPRecordedWire

    /// An agent that is cancelled, works again, is replayed while it writes, and
    /// is closed; then one that stops with the turn that waits for it.
    private static func record() async throws -> Wire {
        let recorded = Mutex<Wire?>(nil)
        try await ACPSubAgentTestSession.run(version: .v2) { played in
            let session = Session(played: played)
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await played.nextRootTurn()
            let agent = try await played.startAgent("Worker")
            let child = session.childID(of: agent)
            await agent.emit(.toolCallStarted(Session.toolCall("open")))
            try await session.cancel(child).value
            await session.waitForChild(child, line: "idle cancelled")
            await session.wait(for: "tool \(played.rowID(of: agent)) failed")
            try await played.runtime.queuePrompt("Again.", for: agent.agentID ?? "")
            let next = try await played.nextAgentTurn()
            await next.emit(.content(String(repeating: "a", count: 2_000)))
            await next.emit(.content(String(repeating: "b", count: 2_000)))
            try await session.deliver("session/resume", id: .number(3), params: [
                "cwd": .string(played.workspace.path), "replayFrom": .object(["type": .string("start")]),
            ]).value
            await next.emit(.content(String(repeating: "c", count: 2_000)))
            #expect(try await played.runtime.closeAgent(id: agent.agentID ?? ""))
            await session.transport.wait { session.tree().contains("root: close Worker") }
            await session.wait(for: "tool \(played.rowID(of: agent, execution: 2)) failed")
            _ = try await played.startAgent("Awaited")
            try await session.startWait(in: turn)
            try await session.cancel()
            await handler.value
            await session.settle()
            let wire = try Wire(session, childOf: agent)
            recorded.withLock { $0 = wire }
        }
        let wire = recorded.withLock(\.self)
        return try #require(wire)
    }

    @Test
    func aRealWireKeepsTheRules() async throws {
        try await Self.record().check()
    }

    /// What is done to the wire, by what it breaks.
    private static let faults: [(name: String, apply: @Sendable (inout ACPRecordedWire) throws -> Void)] = [
        ("a child nobody can cancel", { wire in
            wire.change(try wire.index { $0.kind == "subagent_update" }) { $0["capabilities"] = nil }
        }),
        ("a cancellation nobody asked for", { wire in
            wire.sent.removeAll { $0.childID != nil }
        }),
        ("a call that changes after its end", { wire in
            let index = try wire.index { $0.sessionID == wire.childID && $0.update["status"] == .string("cancelled") }
            wire.repeatLine(index)
            wire.change(index + 1) { $0["status"] = .string("completed") }
        }),
        ("a turn without an end", { wire in
            let child = wire.childID
            wire.remove(try wire.index { $0.sessionID == child && $0.update["stopReason"] == .string("cancelled") })
            wire.remove(try wire.index { $0.update["state"]?.objectValue?["stopReason"] == .string("cancelled") })
        }),
        ("a row that ends after the state without it", { wire in
            let row = try wire.index { $0.sessionID == wire.rootID && $0.update["status"] == .string("failed") }
            let state = try #require(wire.lines.indices.dropFirst(row).first { wire.lines[$0].kind == "state_update" })
            wire.swap(row, state)
        }),
        ("a row that ends before its child", { wire in
            let child = wire.childID
            let end = try wire.index { $0.sessionID == child && $0.update["state"] == .string("idle") }
            let row = try wire.index { $0.sessionID == wire.rootID && $0.update["status"] == .string("failed") }
            let state = try #require(wire.lines.indices.dropFirst(row).first { wire.lines[$0].kind == "state_update" })
            wire.lines.insert(contentsOf: [wire.lines[row], wire.lines[state]], at: end)
        }),
        ("capabilities in the history", { wire in
            wire.change(try wire.replayedAnnouncement()) { $0["capabilities"] = .object(["cancel": .object([:])]) }
        }),
        ("a state in the history", { wire in
            wire.change(try wire.replayedAnnouncement()) { $0["state"] = .object(["state": .string("running")]) }
        }),
        ("a state of the child before its marker", { wire in
            let marker = try wire.index { $0.sessionID == wire.childID && $0.kind == "replay_complete" }
            let state = try #require(wire.lines.indices.dropFirst(marker).first {
                wire.lines[$0].sessionID == wire.childID && wire.lines[$0].kind == "state_update"
            })
            wire.lines.insert(wire.lines[state], at: marker)
        }),
        ("two markers", { wire in
            wire.repeatLine(try wire.index { $0.sessionID == wire.childID && $0.kind == "replay_complete" })
        }),
        ("no marker", { wire in
            wire.remove(try wire.index { $0.sessionID == wire.childID && $0.kind == "replay_complete" })
        }),
        ("a history that hides what it lacks", { wire in
            wire.remove(try wire.index { $0.kind == "notice" })
        }),
        ("text that is lost", { wire in
            wire.change(try wire.index { $0.kind == "agent_message" }) { update in
                update["content"] = .array([.object([
                    "type": .string("text"), "text": .string(String(repeating: "a", count: 2_000)),
                ])])
            }
        }),
        ("text under another id", { wire in
            wire.change(try wire.index { $0.kind == "agent_message" }) { $0["messageId"] = .string("other") }
        }),
        ("text that goes on under another id", { wire in
            let replayed = try wire.index { $0.kind == "agent_message" }
            let chunk = try #require(wire.lines.indices.dropFirst(replayed).first {
                wire.lines[$0].kind == "agent_message_chunk"
            })
            wire.change(chunk) { $0["messageId"] = .string("other") }
        }),
        ("a message that is not replayed", { wire in
            let replayed = try wire.index { $0.kind == "agent_message" }
            let message = try #require(wire.lines.indices.prefix(replayed).last {
                wire.lines[$0].kind == "session_message"
            })
            wire.remove(message)
        }),
        ("a child that cannot be cancelled after a resume", { wire in
            let marker = try wire.index { $0.sessionID == wire.rootID && $0.kind == "replay_complete" }
            let current = try #require(wire.lines.indices.dropFirst(marker).first {
                wire.lines[$0].update["capabilities"] != nil
            })
            wire.change(current) { $0["capabilities"] = nil }
        }),
        ("work after the end of the agent", { wire in
            let close = try wire.index { $0.update["capabilities"] == .object([:]) }
            let running = try wire.index { $0.sessionID == wire.childID && $0.update["state"] == .string("running") }
            wire.lines.insert(wire.lines[running], at: close + 1)
        }),
        ("a turn that ends before the agent it waited for", { wire in
            let awaited = try wire.awaitedID()
            let agentEnd = try wire.index { $0.sessionID == awaited && $0.update["state"] == .string("idle") }
            let turnEnd = try wire.index { $0.sessionID == wire.rootID && $0.update["stopReason"] == .string("cancelled") }
            wire.move(turnEnd, before: agentEnd)
        }),
        ("an agent that stops with a turn that did not wait for it", { wire in
            for index in wire.sent.indices { wire.sent[index].awaitedIDs = [] }
        }),
    ]

    @Test(arguments: faults.map(\.name))
    func aFaultIsFound(name: String) async throws {
        var wire = try await Self.record()
        try #require(Self.faults.first { $0.name == name }).apply(&wire)
        withKnownIssue { try wire.check() }
    }
}

private extension ACPRecordedWire {
    /// The announcement that begins the replay.
    func replayedAnnouncement() throws -> Int {
        try index(1) { $0.kind == "subagent_update" && $0.update["title"] != nil }
    }
}
