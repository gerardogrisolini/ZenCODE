//
//  ACPAwaitedAgentCancellationTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  `session/cancel` of a session whose turn waits for sub-agents: they stop with
//  it, and the others go on. On ACP v2, and on v1 for a client that reads child
//  sessions. The agents run in a real runtime, and `run` checks the whole wire
//  against `ACPV2WireRules`.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct ACPAwaitedAgentCancellationTests {
    private typealias Session = ACPV2PromptTestSession

    private static let versions: [ACPProtocolVersion] = [.v2, .v1]

    private static func run(
        _ version: ACPProtocolVersion,
        isAssistant: Bool = false,
        _ body: (Session) async throws -> Void
    ) async throws {
        if version == .v2 {
            try await Session.run(isAssistant: isAssistant, body)
        } else {
            try await Session.runV1(isAssistant: isAssistant, body)
        }
    }

    private static func createTasks(_ ids: [String], in session: Session) async throws {
        _ = try await session.bridge.sessionRunner.taskOrchestrator.createTasks(
            sessionID: session.sessionID, tasks: ids.map { TaskDefinition(id: $0, title: "Task \($0)") }
        )
    }

    /// Waits until the runtime cancelled `turn`.
    private static func cancellation(of turn: PlayedTurn) async {
        while !turn.wasCancelled, !Task.isCancelled { await Task.yield() }
    }

    /// Waits until the cancelled turn has only the agents to wait for, and tells
    /// whether it does: `false` when it ended without them. `queuedPrompts` wait
    /// for it.
    private static func turnWaits(in session: Session, from start: Int = 0, queuedPrompts: Int = 0) async -> Bool {
        while !Task.isCancelled {
            if turnEnd(in: session, from: start) != nil { return false }
            if await session.bridge.promptQueue.foregroundWaiterCount == queuedPrompts + 1 { return true }
            await Task.yield()
        }
        return false
    }

    private static func inspect(_ agent: PlayedTurn, in session: Session) async throws -> String {
        try await session.played.runtime.getAgents(arguments: ["id": .string(agent.agentID ?? "")])
    }

    // MARK: - What the client reads

    /// The position on the wire of the end of the turn of the prompt 2: the idle
    /// state of the session, or the answer of the prompt on ACP v1.
    private static func turnEnd(in session: Session, from start: Int) -> Int? {
        guard session.version == .v2 else { return session.position(ofAnswer: 2) }
        return session.transport.decodedMessages.indices.dropFirst(start).first { index in
            let params = session.transport.decodedMessages[index]["params"] as? [String: Any]
            return params?["sessionId"] as? String == session.sessionID
                && (params?["update"] as? [String: Any])?["state"] as? String == "idle"
        }
    }

    /// Why that turn ended.
    private static func stopReason(in session: Session, from start: Int) -> String? {
        guard let end = turnEnd(in: session, from: start) else { return nil }
        let message = session.transport.decodedMessages[end]
        let update = (message["params"] as? [String: Any])?["update"] as? [String: Any]
        return (update ?? message["result"] as? [String: Any])?["stopReason"] as? String
    }

    /// What the client was told until the turn ended, without the call that waited.
    private static func tree(untilTurnEndIn session: Session, from start: Int) throws -> [String] {
        let end = try #require(turnEnd(in: session, from: start))
        let count = session.tree(from: end + (session.version == .v2 ? 1 : 0)).count
        return session.tree(from: start).dropLast(count).filter { !$0.hasPrefix("root: tool wait") }
    }

    /// The end of a cancelled turn that leaves nothing behind, as `tree` has it.
    private static func end(_ session: Session, background: String = "") -> [String] {
        session.version == .v2 ? ["root: idle cancelled" + background] : []
    }

    private static func idle(_ name: String, _ reason: String, in session: Session) -> [String] {
        (session.version == .v2 ? ["\(name): idle \(reason)"] : []) + ["root: mirror \(name) idle \(reason)"]
    }

    // MARK: - The three kinds of agents

    /// An agent without a task ends its turn, with all it owes the client, before
    /// the turn that waited for it; it is there for the next message.
    @Test(arguments: versions, [nil, "worker"])
    func anAgentWithoutATaskStopsWithTheTurn(version: ACPProtocolVersion, name: String?) async throws {
        try await Self.run(version) { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let agent = try await session.played.startAgent("Worker")
            let row = session.played.rowID(of: agent)
            try await session.startWait(for: name, in: turn)
            await agent.emit(.toolCallStarted(Session.toolCall("open")))
            let start = session.transport.messageCount
            await agent.emit(.content("Unfi"))
            // A client can send it as a request, which is answered.
            try await session.deliver("session/cancel", id: .number(5), params: [:]).value
            await handler.value
            #expect(session.transport.response(id: 5)?["result"] != nil)

            #expect(Self.stopReason(in: session, from: start) == "cancelled")
            #expect(try Self.tree(untilTurnEndIn: session, from: start) == [
                "Worker: text Unfi", "Worker: tool open \(version == .v2 ? "cancelled" : "failed")",
            ] + Self.idle("Worker", "cancelled", in: session) + ["root: tool \(row) failed"] + Self.end(session))
            #expect(session.rowEnd(of: agent) == "failed: Turn cancelled by the operator.")
            #expect(try await Self.inspect(agent, in: session).contains("status=idle pending=false"))

            try await session.played.runtime.queuePrompt("Again", for: agent.agentID ?? "")
            try await session.played.nextAgentTurn().finish("Yes")
            await session.wait(for: "tool \(session.played.rowID(of: agent, execution: 2)) completed")
        }
    }

    /// An agent on a task ends with it: it is closed, and the last plan of the turn
    /// has its task cancelled.
    @Test(arguments: versions)
    func anAgentOnATaskIsClosedWithTheTurn(version: ACPProtocolVersion) async throws {
        try await Self.run(version) { session in
            try await Self.createTasks(["a", "b"], in: session)
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let agent = try await session.played.startAgent("Worker", taskID: "a")
            try await session.startWait(in: turn)
            let start = session.transport.messageCount
            try await session.cancel()
            await handler.value

            #expect(Self.stopReason(in: session, from: start) == "cancelled")
            let row = session.played.rowID(of: agent)
            #expect(try Self.tree(untilTurnEndIn: session, from: start)
                == Self.idle("Worker", "cancelled", in: session) + ["root: close Worker", "root: tool \(row) failed"]
                + Self.end(session))
            #expect(try await Self.inspect(agent, in: session).contains("status=closed pending=false"))
            let task = try await session.bridge.sessionRunner.taskOrchestrator
                .task(sessionID: session.sessionID, taskID: "a").task
            #expect(task.status == .cancelled)
            let end = try #require(Self.turnEnd(in: session, from: start))
            let plans = session.transport.decodedMessages.indices.filter { index in
                let params = session.transport.decodedMessages[index]["params"] as? [String: Any]
                let kind = (params?["update"] as? [String: Any])?["sessionUpdate"] as? String
                return kind == "plan" || kind == "plan_update"
            }
            await session.settle()
            #expect(plans.contains { start..<end ~= $0 }, "the plan changed with the task")
            #expect(plans.allSatisfy { $0 < end })
        }
    }

    /// A delegated coordinator is closed with its agents, whether the turn waited
    /// for them too or for it alone.
    @Test(arguments: versions, [nil, "lead"])
    func aDelegatedCoordinatorIsClosedWithTheTurn(version: ACPProtocolVersion, name: String?) async throws {
        try await Self.run(version, isAssistant: true) { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let lead = try await session.played.startCoordinator("Lead")
            let helper = try await session.played.startAgent("Helper", by: lead)
            try await session.startWait(for: name, in: turn)
            let start = session.transport.messageCount
            try await session.cancel()
            await handler.value

            #expect(Self.stopReason(in: session, from: start) == "cancelled")
            let tree = try Self.tree(untilTurnEndIn: session, from: start)
            for line in [
                "Lead: mirror Helper idle cancelled", "Lead: close Helper", "root: mirror Lead idle cancelled",
                "root: close Lead", "root: tool \(session.played.rowID(of: lead)) failed",
                "root: tool \(session.played.rowID(of: helper)) failed",
            ] {
                #expect(tree.contains { $0.hasPrefix(line) }, "\(line)")
            }
            #expect(version == .v1 || tree.last == "root: idle cancelled")
            for agent in [lead, helper] {
                #expect(try await Self.inspect(agent, in: session).contains("status=closed pending=false"))
            }
            // The session coordinates its task graph again.
            try await Self.createTasks(["a"], in: session)
        }
    }

    /// The same when the client cancels the child of a delegated coordinator that
    /// waits for its agent, and the turn of the session goes on.
    @Test(arguments: versions)
    func theChildOfACoordinatorThatWaitsIsClosedWithItsAgent(version: ACPProtocolVersion) async throws {
        try await Self.run(version, isAssistant: true) { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let lead = try await session.played.startCoordinator("Lead")
            let helper = try await session.played.startAgent("Helper", by: lead)
            await lead.emit(.toolCallStarted(Session.toolCall("wait", "agent.wait")))
            try await session.cancel(session.childID(of: lead)).value
            await session.transport.wait { session.tree().contains("Lead: close Helper") }
            #expect(session.tree().contains("root: close Lead"))
            for agent in [lead, helper] {
                #expect(try await Self.inspect(agent, in: session).contains("status=closed pending=false"))
            }
            turn.finish("Done")
            await handler.value
            #expect(Self.stopReason(in: session, from: 0) == "end_turn")
        }
    }

    // MARK: - Who is covered

    /// The turn waits for one of two agents: the other one is in the background,
    /// and goes on.
    @Test(arguments: versions)
    func onlyTheAgentsTheTurnWaitsForStop(version: ACPProtocolVersion) async throws {
        try await Self.run(version) { session in
            try await Self.createTasks(["a", "b"], in: session)
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let first = try await session.played.startAgent("First", taskID: "a")
            let second = try await session.played.startAgent("Second", taskID: "b")
            try await session.startWait(for: "first", in: turn)
            let start = session.transport.messageCount
            try await session.cancel()
            await handler.value
            #expect(try Self.tree(untilTurnEndIn: session, from: start)
                == Self.idle("First", "cancelled", in: session)
                + ["root: close First", "root: tool \(session.played.rowID(of: first)) failed"]
                + Self.end(session, background: " [\(session.work(of: second))]"))

            #expect(try await Self.inspect(second, in: session).contains("status=running pending=true"))
            await second.emit(.content("Still here"))
            second.finish("Still here")
            await session.wait(for: "tool \(session.played.rowID(of: second)) completed")
            await session.transport.wait { session.tree().contains("root: mirror Second idle end_turn") }
        }
    }

    /// A wait that is over, and one without names that began before the agent was
    /// there, cover nobody.
    @Test(arguments: versions)
    func anAgentTheTurnDoesNotWaitForGoesOn(version: ACPProtocolVersion) async throws {
        try await Self.run(version) { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let first = try await session.played.startAgent("First")
            let over = try await session.startWait("over", for: "first", in: turn)
            first.finish("Done")
            await over.value
            try await session.played.runtime.queuePrompt("Again", for: first.agentID ?? "")
            let again = try await session.played.nextAgentTurn()
            try await session.cancel().value
            await handler.value
            #expect(Self.stopReason(in: session, from: 0) == "cancelled")
            #expect(try await Self.inspect(first, in: session).contains("status=running pending=true"))
            again.finish("Done")
            await session.wait(for: "tool \(session.played.rowID(of: first, execution: 2)) completed")
        }
    }

    /// All of them, at once, when the turn names none.
    @Test(arguments: versions)
    func aWaitWithoutNamesCoversEveryAgentAtWork(version: ACPProtocolVersion) async throws {
        try await Self.run(version) { session in
            try await Self.createTasks((0..<5).map { "t\($0)" }, in: session)
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            var agents: [PlayedTurn] = []
            for index in 0..<5 {
                agents.append(try await session.played.startAgent("Agent\(index)", taskID: "t\(index)"))
            }
            agents[0].finish("Done")
            await session.wait(for: "tool \(session.played.rowID(of: agents[0])) completed")
            try await session.startWait(in: turn)
            let start = session.transport.messageCount
            try await session.cancel()
            await handler.value
            let tree = try Self.tree(untilTurnEndIn: session, from: start)
            #expect(tree.count { $0.hasPrefix("root: mirror") && $0.hasSuffix("idle cancelled") } == 4)
            #expect(version == .v1 || tree.last == "root: idle cancelled")
            #expect(!tree.contains { $0.contains("Agent0") })
        }
    }

    /// Two agents can have one name: the runtime waits for the first, or for the one
    /// whose id it is given.
    @Test
    func anIdentifierNamesOneAgent() {
        func agent(_ id: String, _ name: String, taskID: String? = nil, _ status: DirectSubAgentRuntime.Status)
            -> DirectSubAgentRuntime.AgentSnapshot {
            .init(
                id: id, taskID: taskID, name: name, status: status, pending: status.isPending, latestOutput: nil,
                latestError: nil, createdAt: .now, updatedAt: .now
            )
        }
        let agents = [
            agent("agent_1", "Worker", .running), agent("agent_2", "Worker", .running),
            agent("agent_3", "Perché", taskID: "lexer", .queued), agent("agent_4", "Resting", .idle),
        ]
        func awaited(_ arguments: [String: Any]) -> Set<String> {
            ZenCODEACPBridge.agentIDs(awaitedBy: DirectAgentToolCall(
                id: "wait", name: "agent.wait", argumentsObject: arguments, argumentsJSON: "{}"
            ), among: agents)
        }
        #expect(awaited([:]) == ["agent_1", "agent_2", "agent_3"])
        #expect(awaited(["name": " worker "]) == ["agent_1"])
        #expect(awaited(["ids": ["agent_2", "LEXER"]]) == ["agent_2", "agent_3"])
        #expect(awaited(["names": ["perche", "resting", "nobody"]]) == ["agent_3", "agent_4"])
    }

    /// A cancellation takes them once, and keeps them out of the background until
    /// they stopped: then only new work puts them there.
    @Test
    func theActivityGivesTheAwaitedAgentsOnce() {
        var activity = ACPSessionActivity()
        func take() -> Set<String> { activity.takeAwaitedAgents() }
        func wait(_ call: String, for agentIDs: Set<String>?) -> Bool {
            activity.setAwaitedAgentIDs(agentIDs, by: call)
        }
        #expect(take().isEmpty)
        _ = activity.begin(UUID())
        _ = activity.setBackgroundSessions([.init(id: "a", agentID: "a"), .init(id: "b", agentID: "b")])
        #expect(wait("wait", for: ["a"]))
        #expect(take() == ["a"])
        _ = activity.cancel()
        #expect(!wait("wait", for: nil))
        #expect(!wait("late", for: ["b"]), "a cancelled turn waits for nobody new")
        #expect(take().isEmpty)
        #expect(activity.isStoppingAgents)
        #expect(activity.backgroundSessionIDs == ["b"])
        let didChange = activity.didStopAgent("a")
        #expect(didChange)
        #expect(!activity.isStoppingAgents)
        #expect(activity.backgroundSessionIDs == ["a", "b"])
    }

    // MARK: - An agent that ends by itself

    /// The agent ended, and the client is about to be told: what it did stays, and
    /// an agent on a task is not closed. The turn ends after it all the same.
    @Test(arguments: versions, [nil, "a"])
    func anAgentThatEndedKeepsItsEnd(version: ACPProtocolVersion, taskID: String?) async throws {
        try await Self.run(version) { session in
            if let taskID { try await Self.createTasks([taskID, "b"], in: session) }
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let agent = try await session.played.startAgent("Worker", taskID: taskID)
            // The end of the turn of the agent reads the room first, for the message
            // it sent, and waits there.
            let (reached, release) = (Gate(), Gate())
            session.played.room.holdNext(.read, reached: reached, until: release)
            try await session.played.send("Bye", from: agent.agentID, to: .coordinator)
            await turn.emit(.toolCallStarted(Session.toolCall("wait", "agent.wait")))
            let start = session.transport.messageCount
            agent.finish("The answer.")
            await reached.pass()
            let cancel = try await session.cancel()
            await release.open()
            await cancel.value
            await handler.value
            #expect(Self.stopReason(in: session, from: start) == "cancelled")
            let tree = try Self.tree(untilTurnEndIn: session, from: start)
            #expect(tree.contains("root: mirror Worker idle end_turn"))
            #expect(tree.contains("root: tool \(session.played.rowID(of: agent)) completed"))
            #expect(version == .v1 || tree.last == "root: idle cancelled")
            #expect(!session.tree().contains("root: close Worker"))
            let snapshot = try #require(await session.played.runtime.snapshots().first)
            #expect(snapshot.status != .closed)
            #expect(snapshot.latestError == nil)
        }
    }

    /// A response that is there already wins over the cancellation.
    @Test(arguments: versions)
    func aResponseThatIsThereWins(version: ACPProtocolVersion) async throws {
        try await Self.run(version) { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let agent = try await session.played.startAgent("Worker")
            agent.windDownByHand()
            try await session.startWait(in: turn)
            let start = session.transport.messageCount
            let cancel = try await session.cancel()
            #expect(await Self.turnWaits(in: session, from: start))
            agent.finish("The answer.")
            await cancel.value
            await handler.value
            #expect(try Self.tree(untilTurnEndIn: session, from: start)
                == Self.idle("Worker", "end_turn", in: session)
                + ["root: tool \(session.played.rowID(of: agent)) completed"] + Self.end(session))
        }
    }

    /// Whichever comes first, the agent and the turn have one end each, in this
    /// order.
    @Test(arguments: versions)
    func aCancellationThatRacesWithTheEndLeavesOneEnd(version: ACPProtocolVersion) async throws {
        for _ in 0..<10 {
            try await Self.run(version) { session in
                let handler = try await session.prompt("Go", id: 2)
                let turn = try await session.played.nextRootTurn()
                let agent = try await session.played.startAgent("Worker")
                try await session.startWait(in: turn)
                let start = session.transport.messageCount
                async let cancelled: Void = session.cancel().value
                agent.finish("Answer")
                try await cancelled
                turn.finish("Done")
                await handler.value
                let tree = try Self.tree(untilTurnEndIn: session, from: start)
                #expect(tree.count { $0.hasPrefix("root: mirror Worker idle") } == 1)
                #expect(version == .v1 || tree.last?.hasPrefix("root: idle") == true)
                #expect(version == .v1 || tree.last?.contains("[") == false)
            }
        }
    }

    // MARK: - What waits for the agents

    /// What an awaited agent asked is withdrawn before the end of its turn, and
    /// nobody waits for the client to answer.
    @Test(arguments: versions)
    func whatAnAwaitedAgentAskedIsWithdrawn(version: ACPProtocolVersion) async throws {
        try await Self.run(version) { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let agent = try await session.played.startAgent("Worker")
            let child = session.childID(of: agent)
            try await session.startWait(in: turn)
            await agent.emit(.toolCallStarted(Session.toolCall("call_1")))
            let decision = await session.askPermission("call_1", in: agent, delegatedIdentity: .init(
                agentID: try #require(agent.agentID), rootSessionID: session.sessionID
            ))
            await session.waitForChild(child, line: "ask 1")
            let start = session.transport.messageCount
            try await session.cancel()
            await handler.value
            #expect(await decision.value == nil)
            let trace = session.trace(of: child, from: start)
            #expect(trace.first == (version == .v2 ? "withdraw 1" : "tool call_1 failed"))
            #expect(version == .v1 || trace.suffix(2) == ["tool call_1 cancelled", "idle cancelled"])
            #expect(try Self.tree(untilTurnEndIn: session, from: start).contains("root: mirror Worker idle cancelled"))

            // Too late: it permits nothing.
            let count = session.transport.messageCount
            try await session.answerPermission(1, "allow_once")
            await session.settle()
            #expect(session.transport.messageCount == count)
        }
    }

    /// A prompt that arrives after the cancellation starts when the agents and the
    /// turn are over; one that waited before it is dropped.
    @Test
    func thePromptAfterTheCancellationWaitsForTheAgents() async throws {
        try await Session.run { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let agent = try await session.played.startAgent("Worker")
            agent.windDownByHand()
            try await session.startWait(in: turn)
            let dropped = try await session.prompt("Before", id: 3)
            let start = session.transport.messageCount
            try await session.cancel()
            let next = try await session.prompt("After", id: 4)
            await dropped.value
            #expect(await Self.turnWaits(in: session, from: start, queuedPrompts: 1))
            #expect(session.lifecycle(from: start) == ["error 3 -32800"])
            agent.fail(CancellationError())
            await handler.value
            try await session.played.nextRootTurn().finish("Done")
            await next.value
            #expect(session.lifecycle(from: start) == [
                "error 3 -32800", "idle cancelled", "inserted 4", "user After", "running", "idle end_turn",
            ])
        }
    }

    /// Work that comes to an agent after the cancellation is new: the turn does not
    /// wait for it, and another cancellation of the turn does not cover it.
    @Test(arguments: versions)
    func newWorkOfAStoppedAgentIsNotCovered(version: ACPProtocolVersion) async throws {
        try await Self.run(version) { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let agent = try await session.played.startAgent("Worker")
            turn.windDownByHand()
            agent.windDownByHand()
            try await session.startWait(in: turn)
            let start = session.transport.messageCount
            let cancel = try await session.cancel()
            await Self.cancellation(of: agent)
            try await session.played.runtime.queuePrompt("Next", for: agent.agentID ?? "")
            agent.fail(CancellationError())
            let next = try await session.played.nextAgentTurn()
            await cancel.value
            try await session.cancel().value
            await session.settle()
            #expect(!next.wasCancelled)
            #expect(Self.turnEnd(in: session, from: start) == nil)
            turn.fail(CancellationError())
            await handler.value
            #expect(Self.stopReason(in: session, from: start) == "cancelled")
            let row = session.played.rowID(of: agent, execution: 2)
            let tree = try Self.tree(untilTurnEndIn: session, from: start)
            #expect(version == .v1 || tree.last == "root: idle cancelled [\(row), \(session.childID(of: agent))]")
            next.finish("Done")
            await session.wait(for: "tool \(row) completed")
        }
    }

    // MARK: - What frees the turn

    /// The session closes, or the agent goes with its backend or its bridge, while
    /// the turn waits for the end of an agent whose tool does not return.
    @Test(arguments: versions, ["close", "shutdown", "backend"])
    func nothingWaitsForAnAgentThatIsGone(version: ACPProtocolVersion, end: String) async throws {
        try await Self.run(version) { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let agent = try await session.played.startAgent("Worker")
            agent.windDownByHand()
            try await session.startWait(in: turn)
            let cancel = try await session.cancel()
            await Self.cancellation(of: agent)
            #expect(await Self.turnWaits(in: session))
            switch end {
            case "close":
                try await session.deliver("session/close", id: .number(9), params: [:]).value
                #expect(session.transport.response(id: 9)?["result"] != nil)
                #expect(version == .v1 || session.lifecycle().suffix(2) == ["idle cancelled", "ok 9"])
            case "shutdown":
                await session.bridge.shutdown()
            default:
                try await session.played.replaceBackend()
            }
            await handler.value
            agent.fail(CancellationError())
            await cancel.value
        }
    }

    // MARK: - What does not change

    /// A session that closes ends every agent by itself, after its turn.
    @Test
    func aCloseEndsTheTurnBeforeTheAgentsItWaitsFor() async throws {
        try await Session.run { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let agent = try await session.played.startAgent("Worker")
            try await session.startWait(in: turn)
            try await session.deliver("session/close", id: .number(9), params: [:]).value
            await handler.value
            #expect(session.lifecycle().suffix(2) == ["idle cancelled [\(session.work(of: agent))]", "ok 9"])
            #expect(agent.wasCancelled)
        }
    }

    /// A v1 client that does not read child sessions stops the turn alone.
    @Test
    func aClientWithoutChildSessionsStopsTheTurnAlone() async throws {
        try await ACPSubAgentTestSession.run { played in
            let session = Session(played: played, version: .v1)
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await played.nextRootTurn()
            let agent = try await played.startAgent("Worker")
            try await session.startWait(in: turn)
            try await session.cancel().value
            await handler.value
            #expect((played.transport.response(id: 2)?["result"] as? [String: Any])?["stopReason"] as? String == "cancelled")
            await session.settle()
            #expect(!agent.wasCancelled)
            #expect(try await Self.inspect(agent, in: session).contains("status=running pending=true"))
            agent.finish("Built")
            #expect(try await played.finalRow(of: agent).status == "completed")
        }
    }
}
