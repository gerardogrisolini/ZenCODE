//
//  ACPV2ChildCancellationTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  `session/cancel` of a child session: what stops, what the client and the
//  coordinator are told, and what goes on. The agents run in a real runtime, and
//  `run` checks the whole wire against `ACPV2WireRules`.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct ACPV2ChildCancellationTests {
    private typealias Session = ACPV2PromptTestSession

    private static let failure = DirectAgentToolResult(output: "Tool error: No", summary: "")

    private static func createTasks(_ ids: [String], in session: Session) async throws {
        _ = try await session.bridge.sessionRunner.taskOrchestrator.createTasks(
            sessionID: session.sessionID, tasks: ids.map { TaskDefinition(id: $0, title: "Task \($0)") }
        )
    }

    /// What the coordinator reads of the agent, with `agent.get`.
    private static func inspect(_ agent: PlayedTurn, in session: Session) async throws -> String {
        try await session.played.runtime.getAgents(arguments: ["id": .string(agent.agentID ?? "")])
    }

    // MARK: - The three kinds of agents

    /// An agent without a task stops, and is there for the next message, in the
    /// same session. Whoever waits for it goes on.
    @Test
    func anAgentWithoutATaskTakesTheNextMessage() async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            let (row, child) = (session.played.rowID(of: agent), session.childID(of: agent))
            let runtime = try session.played.runtime
            let wait = Task {
                await runtime.waitForAgents(arguments: ["id": .string(agent.agentID ?? ""), "timeoutSeconds": .number(900)])
            }
            await agent.emit(.toolCallStarted(Session.toolCall("open")))
            let start = session.transport.messageCount
            await agent.emit(.content("Unfi"))
            try await session.cancel(child).value
            #expect(await wait.value.contains("status=idle pending=false"))
            await session.wait(for: "idle end_turn", from: start)
            #expect(session.tree(from: start) == [
                "Worker: text Unfi", "Worker: tool open cancelled", "Worker: idle cancelled",
                "root: mirror Worker idle cancelled", "root: tool \(row) failed", "root: idle end_turn",
            ])
            #expect(session.rowEnd(of: agent) == "failed: Turn cancelled by the operator.")
            #expect(try await Self.inspect(agent, in: session).contains("latest_error: Turn cancelled by the operator."))

            // Nothing runs: another one changes nothing.
            let count = session.transport.messageCount
            try await session.cancel(child).value
            await session.settle()
            #expect(session.transport.messageCount == count)

            try await session.prompt("@worker Again", id: 3).value
            let next = try await session.played.nextAgentTurn()
            next.finish("Yes")
            await session.wait(for: "tool \(session.played.rowID(of: agent, execution: 2)) completed")
            #expect(session.trace(of: child).suffix(2) == ["running", "idle end_turn"])
        }
    }

    /// The task attempt of an agent ends with its turn: the agent is closed, and
    /// nothing more of it can be cancelled. The others go on.
    @Test
    func anAgentOnATaskIsClosedAndTheOthersGoOn() async throws {
        try await Session.run { session in
            try await Self.createTasks(["a", "b"], in: session)
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let first = try await session.played.startAgent("First", taskID: "a")
            let second = try await session.played.startAgent("Second", taskID: "b")
            let (firstID, secondID) = (session.childID(of: first), session.childID(of: second))
            let start = session.transport.messageCount
            try await session.cancel(firstID).value
            await session.wait(for: "tool \(session.played.rowID(of: first)) failed", from: start)
            await session.settle()
            #expect(session.tree(from: start) == [
                "First: idle cancelled", "root: mirror First idle cancelled", "root: close First",
                "root: tool \(session.played.rowID(of: first)) failed", "root: running [\(session.work(of: second))]",
            ])
            #expect(try await Self.inspect(first, in: session).contains("status=closed pending=false"))
            let task = try await session.bridge.sessionRunner.taskOrchestrator
                .task(sessionID: session.sessionID, taskID: "a").task
            #expect(task.status == .cancelled)
            #expect(task.statusReason == "Delegated sub-agent closed.")
            #expect(task.attempts.last?.status == .cancelled)

            await second.emit(.content("Still here"))
            second.finish("Still here")
            await session.waitForChild(secondID, line: "idle end_turn")
            #expect(session.trace(of: secondID).suffix(2) == ["text Still here", "idle end_turn"])
            // Nobody stopped the turn of the session.
            turn.finish("Done")
            await handler.value
            #expect(session.lifecycle().last == "idle end_turn")
        }
    }

    /// The role of a delegated coordinator ends with its turn: its agents are
    /// closed with it, and the session coordinates its task graph again.
    @Test
    func aDelegatedCoordinatorIsClosedWithItsAgents() async throws {
        try await Session.run(isAssistant: true) { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let lead = try await session.played.startCoordinator("Lead")
            let helper = try await session.played.startAgent("Helper", by: lead)
            turn.finish("Done")
            await handler.value
            let (leadID, helperID) = (session.childID(of: lead), session.childID(of: helper))
            let start = session.transport.messageCount
            try await session.cancel(leadID).value
            await session.wait(for: "idle end_turn", from: start)
            for (agent, id) in [(lead, leadID), (helper, helperID)] {
                #expect(session.trace(of: id, from: start).contains { $0.hasPrefix("idle cancelled") })
                #expect(try await Self.inspect(agent, in: session).contains("status=closed pending=false"))
            }
            #expect(session.trace(of: leadID, from: start).contains("close Helper"))
            #expect(session.tree(from: start).contains("root: close Lead"))
            try await Self.createTasks(["a"], in: session)
        }
    }

    // MARK: - Tool calls

    /// A call that ended before the cancellation keeps its end, a call that fails
    /// after it was stopped, and one that succeeds all the same did not stop.
    @Test
    func aCallEndsAsTheCancellationFoundIt() async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            let child = session.childID(of: agent)
            agent.windDownByHand()
            await agent.run(Session.toolCall("done"), result: Session.toolResult)
            await agent.run(Session.toolCall("failed"), result: Self.failure)
            for id in ["stopped", "refused", "won", "earlier", "open"] {
                await agent.emit(.toolCallStarted(Session.toolCall(id)))
            }
            let start = session.transport.messageCount
            try await session.cancel(child).value
            await agent.emit(.toolCallCompleted(Session.toolCall("stopped"), Self.failure))
            await agent.emit(.toolCallCompleted(Session.toolCall("refused"), DirectAgentToolResult(
                output: "Operation cancelled.", summary: "", status: .permissionDenied
            )))
            await agent.emit(.toolCallCompleted(Session.toolCall("won"), Session.toolResult))
            // It failed among calls that ran together, and is told with them.
            await agent.emit(.toolCallCompleted(Session.toolCall("earlier"), Self.failure.ended(afterCancellation: false)))
            await agent.emit(.toolCallCompleted(
                Session.toolCall("never started"), Self.failure.ended(afterCancellation: true)
            ))
            agent.fail(AgentSharedChat.Error.unavailable)
            await session.waitForChild(child, from: start, line: "idle cancelled")
            #expect(session.trace(of: child, from: start) == [
                "tool stopped cancelled", "tool refused cancelled", "tool won completed", "tool earlier failed",
                "tool never started pending", "tool never started cancelled", "tool open cancelled", "idle cancelled",
            ])
            #expect(session.trace(of: child).contains("tool failed failed"))
        }
    }

    /// The request of a call that waits for the user is withdrawn before the end
    /// of the turn, and an answer that comes later permits nothing.
    @Test
    func whatACancelledTurnAskedIsWithdrawn() async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            let child = session.childID(of: agent)
            let identity = AgentToolAuthorizationRequest.DelegatedIdentity(
                agentID: try #require(agent.agentID), rootSessionID: session.sessionID
            )
            await agent.emit(.toolCallStarted(Session.toolCall("call_1")))
            let decision = await session.askPermission("call_1", in: agent, delegatedIdentity: identity)
            await session.waitForChild(child, line: "ask 1")
            let start = session.transport.messageCount
            try await session.cancel(child).value
            #expect(await decision.value == nil)
            await session.waitForChild(child, from: start, line: "idle cancelled")
            let trace = session.trace(of: child, from: start)
            #expect(trace.first == "withdraw 1")
            #expect(trace.suffix(2) == ["tool call_1 cancelled", "idle cancelled"])

            try await session.answerPermission(1, "allow_once")
            await session.settle()
            #expect(session.trace(of: child, from: start) == trace)
            // The agent is still there, and can ask again.
            try await session.prompt("@worker Again", id: 3).value
            let next = try await session.played.nextAgentTurn()
            await next.emit(.toolCallStarted(Session.toolCall("call_2")))
            let again = await session.askPermission("call_2", in: next, delegatedIdentity: identity)
            await session.waitForChild(child, line: "ask 2")
            try await session.answerPermission(2, "allow_once")
            #expect(await again.value == .allowOnce)
            next.finish("Done")
        }
    }

    // MARK: - What is ignored

    /// Nothing happens for a child that is over, for one that never was, and in a
    /// session that is closing. A client that sends a request is answered.
    @Test
    func aCancellationOfNothingIsIgnored() async throws {
        try await Session.run { session in
            try await Self.createTasks(["a", "b"], in: session)
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let closed = try await session.played.startAgent("Closed", taskID: "a")
            let agent = try await session.played.startAgent("Worker", taskID: "b")
            #expect(try await session.played.runtime.closeAgent(id: closed.agentID ?? ""))
            await session.transport.wait { session.tree().contains("root: close Closed") }
            await session.settle()
            var start = session.transport.messageCount
            for id in [session.childID(of: closed), "\(session.sessionID)#agent_\(UUID().uuidString.lowercased())",
                       ACPChildSessionID.make(rootSessionID: "unknown", agentID: agent.agentID ?? "")] {
                try await session.cancel(id).value
            }
            await session.settle()
            #expect(session.transport.messageCount == start)
            try await session.deliver("session/cancel", id: .number(8), params: [
                "sessionId": .string(session.childID(of: closed)),
            ]).value
            #expect(session.transport.response(id: 8)?["result"] != nil)

            // The close waits for the turn of the session, and ends the agents
            // after it.
            turn.windDownByHand()
            start = session.transport.messageCount
            let close = try await session.deliver("session/close", id: .number(9), params: [:])
            try await session.cancel(session.childID(of: agent)).value
            await session.settle()
            #expect(try await Self.inspect(agent, in: session).contains("status=running pending=true"))
            #expect(!session.tree(from: start).contains { $0.hasPrefix("Worker: ") })
            turn.finish("Done")
            await handler.value
            await close.value
        }
    }

    /// The turn ended by itself, and the client is about to be told: what it did
    /// stays, and an agent on a task is not closed.
    @Test(arguments: [nil, "a"])
    func aCancellationAfterTheEndChangesNothing(taskID: String?) async throws {
        try await Session.run { session in
            if let taskID { try await Self.createTasks([taskID, "b"], in: session) }
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let agent = try await session.played.startAgent("Worker", taskID: taskID)
            let child = session.childID(of: agent)
            turn.finish("Done")
            await handler.value
            let start = session.transport.messageCount

            // The end of the turn reads the room first, for the message the agent
            // sent, and waits there.
            let (reached, release) = (Gate(), Gate())
            session.played.room.holdNext(.read, reached: reached, until: release)
            try await session.played.send("Bye", from: agent.agentID, to: .coordinator)
            agent.finish("The answer.")
            await reached.pass()
            try await session.cancel(child).value
            await release.open()
            await session.wait(for: "idle end_turn", from: start)
            #expect(session.trace(of: child, from: start) == ["idle end_turn"])
            #expect(session.rowEnd(of: agent) == "completed: The answer.")
            let snapshot = try #require(await session.played.runtime.snapshots().first)
            #expect(snapshot.status != .closed)
            #expect(snapshot.latestError == nil)
            #expect(!session.tree(from: start).contains("root: close Worker"))
        }
    }

    /// The turn ends while its cancellation is on its way to the agent, which
    /// would end with it: nothing is closed, and the agents a delegated
    /// coordinator created go on.
    @Test
    func aTurnThatEndsBeforeItIsStoppedClosesNobody() async throws {
        try await Session.run(isAssistant: true) { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let lead = try await session.played.startCoordinator("Lead")
            let helper = try await session.played.startAgent("Helper", by: lead)
            turn.finish("Done")
            await handler.value
            let (leadID, helperID) = (session.childID(of: lead), session.childID(of: helper))
            let start = session.transport.messageCount
            session.played.room.onNext(.close) {
                lead.finish("Planned.")
                await session.waitForChild(leadID, from: start, line: "idle end_turn [\(helperID)]")
            }
            try await session.cancel(leadID).value
            await session.settle()
            #expect(session.trace(of: leadID, from: start).last == "idle end_turn [\(helperID)]")
            #expect(session.trace(of: helperID, from: start).isEmpty)
            #expect(!session.tree(from: start).contains("root: close Lead"))
            #expect(try await Self.inspect(lead, in: session).contains("status=idle pending=false"))
            try #require(await Self.inspect(helper, in: session).contains("status=running pending=true"))
            helper.finish("Done")
            await session.waitForChild(helperID, line: "idle end_turn")
        }
    }

    // MARK: - The end is one

    /// More work was sent to the agent while its turn wound down: the turn that
    /// was cancelled says so, and the next one is another. The row ends with the
    /// child although the agent goes on.
    @Test
    func theRowOfACancelledTurnEndsWithItsChild() async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            let (row, child) = (session.played.rowID(of: agent), session.childID(of: agent))
            agent.windDownByHand()
            try await session.cancel(child).value
            try await session.played.runtime.queuePrompt("Then this.", for: agent.agentID ?? "")
            let start = session.transport.messageCount
            agent.fail(CancellationError())
            let next = try await session.played.nextAgentTurn()
            let tree = session.tree(from: start)
            let end = try #require(tree.firstIndex(of: "Worker: idle cancelled"))
            #expect(tree[end...].prefix(3) == [
                "Worker: idle cancelled", "root: mirror Worker idle cancelled", "root: tool \(row) failed",
            ])
            #expect(session.rowEnd(of: agent) == "failed: Turn cancelled by the operator.")
            next.finish("Done")
            await session.waitForChild(child, line: "idle end_turn")
        }
    }

    /// The session waits for the agent, and hears that it stopped before the
    /// client is told: the agent does not go back to the background for that.
    @Test
    func anAgentTheSessionWaitsForDoesNotComeBack() async throws {
        try await Session.run { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let agent = try await session.played.startAgent("Worker")
            let (row, child) = (session.played.rowID(of: agent), session.childID(of: agent))
            let wait = Session.toolCall("wait", "agent.wait")
            await turn.emit(.toolCallStarted(wait))
            let start = session.transport.messageCount

            let (reached, release) = (Gate(), Gate())
            session.played.room.holdNext(.read, reached: reached, until: release)
            try await session.played.send("Bye", from: agent.agentID, to: .coordinator)
            try await session.cancel(child).value
            await reached.pass()
            // The end of the turn waits at the room: the wait ends first.
            await turn.emit(.toolCallCompleted(wait, Session.toolResult))
            await session.wait(for: "tool \(row) failed", from: start)
            #expect(session.tree(from: start).filter { $0 != "root: tool wait completed" }.prefix(3) == [
                "Worker: idle cancelled", "root: mirror Worker idle cancelled", "root: tool \(row) failed",
            ])
            await release.open()
            turn.finish("Done")
            await handler.value
            await session.settle()
            #expect(!session.lifecycle(from: start).contains { $0.contains(row) || $0.contains(child) })
        }
    }

    /// The runtime can tell the end of a turn when the agent is at the next one
    /// already: a task attempt that fails does not hold its agent.
    @Test
    func theEndOfAnEarlierTurnDoesNotEndTheNextOne() async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            let child = session.childID(of: agent)
            await session.finish(agent)
            try await session.played.runtime.queuePrompt("Next.", for: agent.agentID ?? "")
            let next = try await session.played.nextAgentTurn()
            let start = session.transport.messageCount
            await session.bridge.presentSubAgentStreamEvent(DirectSubAgentStreamEvent(
                agentID: agent.agentID ?? "", rootSessionID: session.sessionID, executionRevision: 1,
                kind: .turnEnded(.failed("Late"))
            ))
            #expect(session.tree(from: start).isEmpty)
            next.finish("Done")
            await session.wait(for: "tool \(session.played.rowID(of: agent, execution: 2)) completed", from: start)
            #expect(session.trace(of: child, from: start) == ["idle end_turn"])
        }
    }

    /// Whichever comes first, a turn ends once, its row with it, and the agent
    /// takes the next message.
    @Test
    func aCancellationThatRacesWithTheEndLeavesOneEnd() async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            let child = session.childID(of: agent)
            var turn = agent
            for execution in 1...20 {
                await turn.emit(.content("Text"))
                async let cancelled: Void = session.cancel(child).value
                turn.finish("Answer")
                try await cancelled
                let row = session.played.rowID(of: agent, execution: execution)
                await session.transport.wait { session.trace().contains { $0 == "tool \(row) completed" || $0 == "tool \(row) failed" } }
                let ends = session.trace(of: child).filter { $0.hasPrefix("idle") }
                #expect(ends.count == execution)
                #expect((ends.last == "idle end_turn") == session.trace().contains("tool \(row) completed"))
                try await session.played.runtime.queuePrompt("Next.", for: agent.agentID ?? "")
                turn = try await session.played.nextAgentTurn()
            }
            turn.finish("Done")
        }
    }
}
