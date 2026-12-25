//
//  ACPV1WireRulesTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  The checker of the wire finds, on ACP v1 too, what it is there for: a real wire
//  keeps the rules, and the same wire with one fault breaks them.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct ACPV1WireRulesTests {
    private typealias Session = ACPV2PromptTestSession

    /// The id of the `session/load` of the recorded wire.
    private static let loadID = 3

    /// An agent that is cancelled, works again, goes on while the session is loaded,
    /// asks a permission, and is closed.
    private static func record() async throws -> ACPRecordedWire {
        let recorded = Mutex<ACPRecordedWire?>(nil)
        try await Session.runV1(withAgent: "Worker") { session, agent in
            let (played, child) = (session.played, session.childID(of: agent))
            await agent.emit(.toolCallStarted(Session.toolCall("open")))
            try await session.cancel(child).value
            await session.wait(for: "tool \(played.rowID(of: agent)) failed")
            try await played.runtime.queuePrompt("Again.", for: agent.agentID ?? "")
            let next = try await played.nextAgentTurn()
            await next.emit(.content(String(repeating: "a", count: 2_000)))
            try await session.restore("session/load", id: loadID).value
            await next.emit(.content(String(repeating: "b", count: 2_000)))
            await next.emit(.content(String(repeating: "c", count: 2_000)))
            let decision = await session.askPermission("asked", in: next, delegatedIdentity: .init(
                agentID: try #require(agent.agentID), rootSessionID: session.sessionID
            ))
            await session.waitForChild(child, line: "ask 1")
            try await session.answerPermission(1, "allow_once")
            _ = await decision.value
            #expect(try await played.runtime.closeAgent(id: agent.agentID ?? ""))
            await session.wait(for: "tool \(played.rowID(of: agent, execution: 2)) failed")
            await session.settle()
            let wire = try ACPRecordedWire(session, childOf: agent)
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
        ("a child that speaks before it is announced", { wire in
            wire.swap(try wire.index { $0.kind == "subagent_update" }, try wire.index { $0.kind == "session_message" })
        }),
        ("a cancellation nobody asked for", { wire in
            wire.sent.removeAll { $0.childID != nil }
        }),
        ("a turn without an end", { wire in
            wire.remove(try wire.index { $0.hasState("idle") })
        }),
        ("a turn without a start", { wire in
            wire.remove(try wire.index { $0.hasState("running") })
        }),
        ("a state told twice", { wire in
            wire.repeatLine(try wire.index { $0.hasState("running") })
        }),
        ("text after the end of its turn", { wire in
            let end = try wire.index { $0.hasState("idle") }
            let text = try wire.index { $0.kind == "agent_message_chunk" && $0.sessionID == wire.childID }
            wire.lines.insert(wire.lines[text], at: end + 1)
        }),
        ("a state of ACP v2", { wire in
            var line = wire.lines[try wire.index { $0.kind == "session_message" }]
            line.update = ["sessionUpdate": .string("state_update"), "state": .string("running"), "background": .array([])]
            wire.lines.append(line)
        }),
        ("a background", { wire in
            wire.change(try wire.index { $0.hasState("running") }) { update in
                update["state"] = .object(["state": .string("running"), "background": .array([])])
            }
        }),
        ("a marker", { wire in
            var line = wire.lines[try wire.index { $0.kind == "session_message" }]
            line.update = ["sessionUpdate": .string("replay_complete")]
            wire.lines.append(line)
        }),
        ("a request that is withdrawn", { wire in
            wire.lines.append(.init(message: [
                "jsonrpc": .string("2.0"), "method": .string("$/cancel_request"),
                "params": .object(["requestId": .number(1)]),
            ]))
        }),
        ("a request about a call nobody knows", { wire in
            wire.remove(try wire.index { $0.kind == "tool_call" && $0.update["toolCallId"] == .string("asked") })
        }),
        ("a call that is cancelled", { wire in
            wire.change(try wire.index { $0.sessionID == wire.childID && $0.update["status"] == .string("failed") }) {
                $0["status"] = .string("cancelled")
            }
        }),
        ("a call that stays open", { wire in
            wire.remove(try wire.index { $0.sessionID == wire.childID && $0.update["status"] == .string("failed") })
        }),
        ("a call that changes after its end", { wire in
            wire.repeatLine(try wire.index { $0.sessionID == wire.childID && $0.update["status"] == .string("failed") })
        }),
        ("a call that is never created", { wire in
            wire.change(try wire.index { $0.sessionID == wire.childID && $0.kind == "tool_call" }) {
                $0["sessionUpdate"] = .string("tool_call_update")
            }
        }),
        ("a terminal", { wire in
            wire.change(try wire.index { $0.sessionID == wire.childID && $0.kind == "tool_call" }) {
                $0["content"] = .array([.object(["type": .string("terminal"), "terminalId": .string("t")])])
            }
        }),
        ("capabilities before the answer of the load", { wire in
            var line = wire.lines[try wire.currentAnnouncement()]
            line.update["state"] = nil
            wire.lines.insert(line, at: try wire.index { $0.kind == "user_message_chunk" } + 1)
        }),
        ("a state before the answer of the load", { wire in
            var line = wire.lines[try wire.currentAnnouncement()]
            line.update["capabilities"] = nil
            wire.lines.insert(line, at: try wire.index { $0.kind == "user_message_chunk" } + 1)
        }),
        ("a child nothing is told of after the answer", { wire in
            // Without its end, which would tell it.
            wire.lines.removeSubrange(try wire.currentAnnouncement()...)
        }),
        ("a child that speaks before it is announced again", { wire in
            let current = try wire.currentAnnouncement()
            wire.remove(try wire.replayedAnnouncement())
            let text = try #require(wire.lines.indices.dropFirst(current).first { wire.lines[$0].kind == "agent_message_chunk" })
            wire.swap(current, text)
        }),
        ("text that goes on under another id", { wire in
            let last = try #require(wire.lines.indices.last { wire.lines[$0].kind == "agent_message_chunk" })
            wire.change(last) { $0["messageId"] = .string("other") }
        }),
        ("a row that outlives its child", { wire in
            let row = try #require(wire.lines.indices.last {
                wire.lines[$0].sessionID == wire.rootID && wire.lines[$0].update["status"] == .string("failed")
            })
            wire.remove(row)
            // An agent that is gone has nothing to agree with.
            wire.remove(try wire.index { $0.update["capabilities"] == .object([:]) })
            let current = try wire.currentAnnouncement()
            wire.sent.append(.init(index: current + 1, method: "session/cancel", id: nil, replays: false, childID: wire.childID))
        }),
        ("work after the end of the agent", { wire in
            wire.lines.append(wire.lines[try wire.index { $0.hasState("running") }])
        }),
        ("a child of another parent", { wire in
            let current = try wire.currentAnnouncement()
            var params = wire.lines[current].message["params"]?.objectValue
            params?["sessionId"] = .string("\(wire.rootID)#agent_0c0c0c0c-1111-2222-3333-444444444444")
            wire.lines[current].message["params"] = params.map(JSONValue.object)
        }),
    ]

    @Test(arguments: faults.map(\.name))
    func aFaultIsFound(name: String) async throws {
        var wire = try await Self.record()
        try #require(Self.faults.first { $0.name == name }).apply(&wire)
        withKnownIssue { try wire.check() }
    }

    // MARK: - An agent that stops with the turn

    /// An agent the turn waits for, and the cancellation of that turn.
    private static func recordCancelledTurn() async throws -> ACPRecordedWire {
        let recorded = Mutex<ACPRecordedWire?>(nil)
        try await Session.runV1 { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let agent = try await session.played.startAgent("Awaited")
            try await session.startWait(in: turn)
            try await session.cancel()
            await handler.value
            await session.settle()
            let wire = try ACPRecordedWire(session, childOf: agent)
            recorded.withLock { $0 = wire }
        }
        let wire = recorded.withLock(\.self)
        return try #require(wire)
    }

    /// The answer of the prompt comes after the end of the agent, which nobody else
    /// stopped.
    @Test
    func aTurnThatEndsBeforeTheAgentItWaitedForIsFound() async throws {
        let wire = try await Self.recordCancelledTurn()
        try wire.check()

        var early = wire
        let answer = try early.index { $0.message["id"] == .number(2) }
        early.move(answer, before: try early.index { $0.hasState("idle") })
        withKnownIssue { try early.check() }

        var unasked = wire
        for index in unasked.sent.indices { unasked.sent[index].awaitedIDs = [] }
        withKnownIssue { try unasked.check() }
    }
}

private extension ACPRecordedWire.Line {
    /// Whether the message tells that a child is in the state `state`.
    func hasState(_ state: String) -> Bool {
        kind == "subagent_update" && update["state"]?.objectValue?["state"] == .string(state)
    }
}

private extension ACPRecordedWire {
    /// The announcement the load repeats before its answer.
    func replayedAnnouncement() throws -> Int {
        try index(1) { $0.kind == "subagent_update" && $0.update["title"] != nil }
    }

    /// The one that follows the answer.
    func currentAnnouncement() throws -> Int {
        try index(2) { $0.kind == "subagent_update" && $0.update["title"] != nil }
    }
}
