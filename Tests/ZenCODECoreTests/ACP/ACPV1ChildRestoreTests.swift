//
//  ACPV1ChildRestoreTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  `session/load` and `session/resume` of an ACP v1 session whose agents work: the
//  client forgets its children when it asks, hears of them again before anything
//  names them, and of what they do after the answer. `runV1` checks the whole wire
//  against `ACPV2WireRules`, in its form for ACP v1.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

private extension ZenCODEACPBridge {
    /// A `session/load` of the live session, whose history is `during`.
    func load(_ sessionID: String, id: Int, during: @Sendable () async throws -> Void) async throws {
        let session = try #require(sessions[sessionID])
        let operation = UInt64(id)
        try await restoringChildSessions(of: session, id: .number(Double(id)), isLoad: true, operation: operation) {
            await writer.replayChildSessions(of: sessionID)
            try await during()
            await writer.answerLoad(operation, of: sessionID, id: .number(Double(id)), result: .object([:]))
        }
    }
}

@Suite(.timeLimit(.minutes(1)))
struct ACPV1ChildRestoreTests {
    private typealias Session = ACPV2PromptTestSession

    /// What the client hears of the child `childID` before the answer `id` and
    /// after it, from the message at `start` on.
    private static func announcements(
        of childID: String, around id: Int, from start: Int, in session: Session
    ) throws -> (before: [[String: Any]], after: [[String: Any]]) {
        let answer = try #require(session.position(ofAnswer: id))
        return (
            session.announcements(of: childID, in: start..<answer),
            session.announcements(of: childID, in: answer..<session.transport.messageCount)
        )
    }

    private static func state(of update: [String: Any]?) -> String? {
        (update?["state"] as? [String: Any])?["state"] as? String
    }

    // MARK: - A child that works

    @Test(arguments: ["session/load", "session/resume"])
    func theClientHearsAgainOfAChildThatWorks(method: String) async throws {
        try await Session.runV1(withAgent: "Worker") { session, agent in
            let child = session.childID(of: agent)
            await agent.emit(.content(String(repeating: "a", count: 2_000)))
            let start = session.transport.messageCount
            try await session.restore(method, id: 3).value
            #expect(session.transport.response(id: 3)?["result"] != nil)

            let (before, after) = try Self.announcements(of: child, around: 3, from: start, in: session)
            // Before the answer of a load there is only the history: who it is.
            #expect(before.count == (method == "session/load" ? 1 : 0))
            for update in before {
                #expect(update["title"] as? String == "Worker")
                #expect(update["cwd"] as? String == session.played.workspace.path)
                #expect(update["capabilities"] == nil)
                #expect(update["state"] == nil)
            }
            // The history of the session follows its children.
            #expect(session.tree(from: start).first == "root: update Worker" || method == "session/resume")
            // After it, what it does and what can be sent for it.
            #expect(after.count == 1)
            #expect((after.first?["capabilities"] as? [String: Any])?["cancel"] is [String: Any])
            #expect(Self.state(of: after.first) == "running")
            #expect(after.first?["title"] as? String == "Worker")

            // The text goes on under the id it had, and nothing is announced twice.
            await agent.emit(.content(String(repeating: "b", count: 2_000)))
            let ids = session.updates("agent_message_chunk", of: child).map { $0["messageId"] as? String }
            #expect(ids.count == 2)
            #expect(Set(ids).count == 1)
            try await session.cancel(child).value
            await session.transport.wait { session.tree(from: start).contains("root: mirror Worker idle cancelled") }
            #expect(session.updates("subagent_update").filter { $0["title"] != nil }.count == 2 + before.count)
        }
    }

    /// A parent before its children, in the history and after it.
    @Test
    func aParentIsAnnouncedBeforeItsChildren() async throws {
        try await Session.runV1(isAssistant: true) { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let lead = try await session.played.startCoordinator("Lead")
            let helper = try await session.played.startAgent("Helper", by: lead)
            turn.finish("Done")
            await handler.value
            await session.waitForChild(session.childID(of: lead), line: "mirror Helper running")
            let start = session.transport.messageCount
            try await session.restore("session/load", id: 3).value
            let announcements = session.tree(from: start).filter { $0.contains("update") || $0.contains("current") }
            #expect(announcements == [
                "root: update Lead", "Lead: update Helper", "root: current Lead running", "Lead: current Helper running",
            ])
            helper.finish("Done")
            await session.waitForChild(session.childID(of: lead), line: "mirror Helper idle end_turn")
        }
    }

    // MARK: - A child that rests, and one that is gone

    @Test
    func aChildThatRestsSaysWhyAndOneThatIsGoneIsOnlyHistory() async throws {
        try await Session.runV1(withAgent: "Closed") { session, closed in
            #expect(try await session.played.runtime.closeAgent(id: closed.agentID ?? ""))
            await session.wait(for: "tool \(session.played.rowID(of: closed)) failed")
            let resting = try await session.played.startAgent("Resting")
            resting.finish("Done")
            await session.wait(for: "tool \(session.played.rowID(of: resting)) completed")
            let start = session.transport.messageCount
            try await session.restore("session/load", id: 3).value

            let gone = try Self.announcements(of: session.childID(of: closed), around: 3, from: start, in: session)
            #expect(gone.before.count == 1)
            #expect(Set(gone.before.first.map { Array($0.keys) } ?? []) == ["sessionUpdate", "sessionId", "title", "description"])
            #expect(gone.after.isEmpty, "nothing is known of it any more")
            let rest = try Self.announcements(of: session.childID(of: resting), around: 3, from: start, in: session)
            #expect(rest.after.count == 1)
            #expect(session.updates("config_option_update", of: session.childID(of: resting)).count == 2, "its model too")
            #expect((rest.after.first?["state"] as? [String: Any])?["stopReason"] as? String == "end_turn")
        }
    }

    /// A session that is opened again from what was saved has no children.
    @Test
    func aSavedSessionHasNoChildren() async throws {
        try await Session.runV1(withAgent: "Worker") { session, _ in
            try await session.deliver("session/close", id: .number(3), params: [:]).value
            let start = session.transport.messageCount
            try await session.restore("session/load", id: 4).value
            #expect(session.transport.response(id: 4)?["result"] != nil)
            let updates = session.transport.sessionUpdates(from: start)
            #expect(updates.contains { $0["sessionUpdate"] as? String == "user_message_chunk" })
            #expect(!updates.contains { $0["sessionUpdate"] as? String == "subagent_update" })
        }
    }

    // MARK: - What happens meanwhile

    /// What a child does before the answer is told after it, also when it is gone
    /// by then: the client would take it as history. Its text and its calls are not
    /// held back. The same goes when the request fails.
    @Test(arguments: [false, true])
    func whatAChildDoesBeforeTheAnswerIsToldAfterIt(fails: Bool) async throws {
        try await Session.runV1 { session in
            let played = session.played
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await played.nextRootTurn()
            _ = try await session.bridge.sessionRunner.taskOrchestrator.createTasks(
                sessionID: session.sessionID, tasks: ["a", "b", "c"].map { TaskDefinition(id: $0, title: $0) }
            )
            let first = try await played.startAgent("First", taskID: "a")
            let second = try await played.startAgent("Second", taskID: "b")
            let (firstID, secondID) = (session.childID(of: first), session.childID(of: second))
            await session.transport.wait {
                [firstID, secondID].allSatisfy { !session.updates("session_message", of: $0).isEmpty }
                    && session.tree().contains("root: mirror Second running")
            }
            let start = session.transport.messageCount
            played.willSend("session/load", id: 3)
            try await session.bridge.load(session.sessionID, id: 3) {
                await first.emit(.toolCallStarted(Session.toolCall("a")))
                await first.emit(.content("Built."))
                first.finish("Built.")
                await session.wait(for: "tool \(played.rowID(of: first)) completed", from: start)
                #expect(try await played.runtime.closeAgent(id: second.agentID ?? ""))
                await session.wait(for: "tool \(played.rowID(of: second)) failed", from: start)
                _ = try await played.startAgent("Third", taskID: "c")
                await session.transport.wait { session.tree(from: start).contains("root: announce Third") }
                if fails { throw ACPError.invalidParams("No.") }
            }
            let answer = try #require(session.position(ofAnswer: 3))
            #expect((session.transport.response(id: 3)?["error"] != nil) == fails)
            for update in session.transport.decodedMessages[start..<answer] {
                let fields = (update["params"] as? [String: Any])?["update"] as? [String: Any]
                #expect(fields?["state"] == nil && fields?["capabilities"] == nil)
            }
            let live = session.trace(of: firstID, from: start)
            #expect(Array(live.prefix(3)) == ["tool a pending", "text Built.", "tool a failed"]
                || Array(live.prefix(3)) == ["tool a pending", "tool a failed", "text Built."])
            #expect(session.tree(from: answer).filter { $0.hasPrefix("root: current") }.sorted() == [
                "root: current First idle end_turn", "root: current Second idle cancelled", "root: current Third running",
            ])
            let closed = session.announcements(of: secondID, in: answer..<session.transport.messageCount).first
            #expect((closed?["capabilities"] as? [String: Any])?.isEmpty == true)
            turn.finish("Done")
            await handler.value
        }
    }

    /// A second load that is not answered yet keeps what the first one is owed.
    @Test
    func twoLoadsAreAnsweredEachOnItsOwn() async throws {
        try await Session.runV1(withAgent: "Worker") { session, agent in
            let child = session.childID(of: agent)
            let start = session.transport.messageCount
            session.played.willSend("session/load", id: 3)
            session.played.willSend("session/load", id: 4)
            let bridge = session.bridge
            try await bridge.load(session.sessionID, id: 4) {
                try await bridge.load(session.sessionID, id: 3, during: {})
            }
            let answer = try #require(session.position(ofAnswer: 4))
            for update in session.announcements(of: child, in: start..<answer) {
                #expect(update["state"] == nil && update["capabilities"] == nil)
            }
            #expect(session.tree(from: answer).filter { !$0.contains("text") } == ["root: current Worker running"])
        }
    }

    /// A child asks while the session is being loaded: it is live, and the client
    /// knows who asks.
    @Test
    func aChildCanAskBeforeTheAnswer() async throws {
        try await Session.runV1(withAgent: "Worker") { session, agent in
            let child = session.childID(of: agent)
            let start = session.transport.messageCount
            session.played.willSend("session/resume", id: 3)
            await session.bridge.writer.forgetChildSessions(of: session.sessionID)
            let decision = await session.askPermission("call_1", in: agent, delegatedIdentity: .init(
                agentID: try #require(agent.agentID), rootSessionID: session.sessionID
            ))
            await session.waitForChild(child, line: "ask 1")
            #expect(session.tree(from: start) == [
                "root: update Worker", "Worker: tool call_1 pending", "root: mirror Worker requires_action", "Worker: ask 1",
            ])
            try await session.answerPermission(1, "allow_once")
            #expect(await decision.value == .allowOnce)
            try await session.restore("session/resume", id: 3).value
        }
    }
}
