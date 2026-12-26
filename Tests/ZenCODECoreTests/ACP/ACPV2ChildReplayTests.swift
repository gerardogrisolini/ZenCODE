//
//  ACPV2ChildReplayTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  What a client that resumes a session, and asks for its history, hears of the
//  child sessions: the turn each runs, and never how a turn ended that it was not
//  told. The end of `ACPSubAgentTestSession.run` checks the whole wire against
//  `ACPV2WireRules`, replayed text included.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct ACPChildAnnouncementsTests {
    private static let first = "s#agent_00000000-0000-0000-0000-00000000000a"
    private static let second = "s#agent_00000000-0000-0000-0000-00000000000b"
    private static let third = "s#agent_00000000-0000-0000-0000-00000000000c"

    private static func announcement(of id: String, _ fields: [String: JSONValue] = [:]) -> JSONValue {
        ACPChildSession.update(of: id, [
            "title": .string("Title"), "description": .string("Role"), "cwd": .string("/work"),
            "additionalDirectories": .array([]), "capabilities": .object(["cancel": .object([:])]),
        ].merging(fields) { $1 })
    }

    private static func state(_ state: String) -> JSONValue {
        .object(["sessionUpdate": .string("state_update"), "state": .string(state), "background": .array([])])
    }

    private static func chunk(_ text: String) -> JSONValue {
        ZenCODEACPBridge.textChunkJSONUpdate(kind: "agent_message_chunk", text: text, messageID: "m")
    }

    /// The messages, as `<session> <kind>`.
    private static func kinds(_ messages: [ACPChildAnnouncements.Message]) -> [String] {
        let names = [first: "1", second: "2", third: "3"]
        return messages.map { message in
            let update = message.update.objectValue ?? [:]
            let kind = update["sessionUpdate"]?.stringValue ?? "?"
            return "\(names[message.sessionID] ?? message.sessionID) "
                + (kind == "subagent_update" ? "announce \(names[update["sessionId"]?.stringValue ?? ""] ?? "?")" : kind)
        }
    }

    /// Announces `first`, and `second` as its child, on a live connection.
    private static func announced() -> ACPChildAnnouncements {
        var children = ACPChildAnnouncements()
        #expect(kinds(children.messages(for: announcement(of: first), of: "s")) == ["s announce 1"])
        #expect(kinds(children.messages(for: announcement(of: second), of: first)) == ["1 announce 2"])
        return children
    }

    /// Every announcement comes before the turns, because a message can name any
    /// child, and says neither what the client could do nor what the child did.
    @Test
    func aReplayAnnouncesEveryChildAndRepeatsTheTurnItRuns() throws {
        var children = Self.announced()
        for update in [ACPChildSession.message(id: "p", from: Self.first, to: Self.second, text: "Go"), Self.state("running"),
                       Self.chunk("A"), ACPChildSession.toolCallUpdate("t", status: "pending"), Self.chunk("B")] {
            children.recordTurn(update, of: Self.second)
        }
        children.beginReplay()
        let messages = children.replay()
        #expect(Self.kinds(messages) == [
            "s announce 1", "1 announce 2", "1 replay_complete",
            "2 session_message", "2 agent_message", "2 tool_call_update", "2 replay_complete",
        ])
        for message in messages.prefix(2) {
            let fields = try #require(message.update.objectValue)
            #expect(Set(fields.keys) == ["sessionUpdate", "sessionId", "title", "description", "cwd", "additionalDirectories"])
        }
        #expect(messages.first { $0.update.objectValue?["messageId"] == .string("m") }?.update == .object([
            "sessionUpdate": .string("agent_message"), "messageId": .string("m"),
            "content": .array([.object(["type": .string("text"), "text": .string("AB")])]),
        ]))
        // Once: what comes after it is live, and its marker with it only for a
        // child the client never heard of.
        #expect(children.replay().isEmpty)
        #expect(Self.kinds(children.messages(for: Self.announcement(of: Self.first), of: "s")) == ["s announce 1"])
        #expect(Self.kinds(children.messages(for: Self.announcement(of: Self.third), of: "s"))
            == ["s announce 3", "3 replay_complete"])
        children.endReplay()
    }

    /// A turn that ended is recorded nowhere, and the client is told: not how it
    /// ended, which nobody can say of an agent that is gone.
    @Test
    func aTurnThatEndedIsAGapOfTheHistory() throws {
        var children = Self.announced()
        for id in [Self.first, Self.second] {
            for update in [Self.state("running"), Self.chunk("A"), Self.state("idle")] {
                children.recordTurn(update, of: id)
            }
        }
        _ = children.messages(for: ACPChildSession.update(of: Self.second, ["capabilities": .object([:])]), of: Self.first)
        children.beginReplay()
        let messages = children.replay()
        #expect(Self.kinds(messages) == [
            "s announce 1", "1 announce 2", "1 replay_complete", "1 notice", "2 replay_complete", "2 notice",
        ])
        // Where a closed agent worked may be gone, and nothing current follows.
        let closed = try #require(messages.first { $0.sessionID == Self.first }?.update.objectValue)
        #expect(Set(closed.keys) == ["sessionUpdate", "sessionId", "title", "description"])
        let notice = try #require(messages.last?.update.objectValue)
        #expect(notice["severity"] == .string("info"))
        #expect(notice["title"]?.stringValue?.isEmpty == false)
    }

    /// Nobody answers what came to an agent that can start no other turn. The end
    /// of the last one can still be on its way: then it is repeated.
    @Test(arguments: [false, true])
    func aMessageThatNobodyAnswersIsAGapToo(isTurnOver: Bool) {
        var children = Self.announced()
        let message = ACPChildSession.message(id: "p", from: "s", to: Self.second, text: "Go")
        let updates = [Self.state("running"), Self.chunk("A")] + (isTurnOver ? [Self.state("idle"), message] : [])
        for update in updates {
            children.recordTurn(update, of: Self.second)
        }
        children.recordTurn(message, of: Self.first)
        children.beginReplay()
        #expect(Self.kinds(children.replay(unansweredIDs: [Self.second])) == [
            "s announce 1", "1 announce 2", "1 session_message", "1 replay_complete",
        ] + (isTurnOver ? ["2 replay_complete", "2 notice"] : ["2 agent_message", "2 replay_complete"]))
    }

    /// The directory that was reported is history; one that is gone is not.
    @Test
    func aClearedFieldIsNotReplayed() throws {
        var children = Self.announced()
        _ = children.messages(for: ACPChildSession.update(of: Self.first, ["cwd": .null]), of: "s")
        children.beginReplay()
        let fields = try #require(children.replay().first?.update.objectValue)
        #expect(fields["cwd"] == nil)
        #expect(fields["title"] == .string("Title"))
    }

    @Test
    func aChildThatIsForgottenIsNotReplayed() {
        var children = Self.announced()
        children.remove(Self.second)
        children.beginReplay()
        #expect(Self.kinds(children.replay()) == ["s announce 1", "1 replay_complete"])
        // What still names it is written as it is.
        let message = ACPChildSession.message(id: "m", from: Self.second, to: "s", text: "Late")
        #expect(Self.kinds(children.messages(for: message, of: "s")) == ["s session_message"])
    }
}

@Suite(.timeLimit(.minutes(1)))
struct ACPV2ChildReplayTests {
    private typealias Session = ACPV2PromptTestSession

    static let notice = "notice Earlier turns are not shown"

    /// Runs `body` with an open session. The rules of the prompts are those of a
    /// wire without a replay, which repeats what they count.
    static func run(isAssistant: Bool = false, _ body: (ACPV2PromptTestSession) async throws -> Void) async throws {
        try await ACPSubAgentTestSession.run(version: .v2, isAssistant: isAssistant) { played in
            let session = Session(played: played)
            try await withTaskCancellationHandler {
                try await body(session)
            } onCancel: {
                Task { await played.abandon() }
            }
            try Task.checkCancellation()
            await session.settle()
            try session.expectChildSessionRules(isWhole: true)
        }
    }

    /// The same, with an agent that works while the session rests.
    static func run(withAgent name: String, _ body: (ACPV2PromptTestSession, PlayedTurn) async throws -> Void) async throws {
        try await run { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let agent = try await session.played.startAgent(name)
            turn.finish("Done")
            await handler.value
            try await body(session, agent)
        }
    }

    static func resume(_ session: ACPV2PromptTestSession, id: Int, replays: Bool = true) async throws {
        try await session.deliver("session/resume", id: .number(Double(id)), params: [
            "cwd": .string(session.played.workspace.path),
            "replayFrom": replays ? .object(["type": .string("start")]) : .null,
        ]).value
        #expect(session.transport.response(id: id)?["result"] != nil)
    }

    /// The turn that runs is repeated as far as it went, and goes on under the
    /// same ids; the ones before it are not, and the child says so.
    @Test
    func theTurnThatRunsIsRepeatedAndGoesOn() async throws {
        try await Self.run(withAgent: "Worker") { session, agent in
            let child = session.childID(of: agent)
            await agent.emit(.content("Old"))
            await session.finish(agent)
            try await session.prompt("@worker Go on", id: 3).value
            let turn = try await session.played.nextAgentTurn()
            await turn.emit(.thought("Hm"))
            await turn.emit(.content(String(repeating: "a", count: 2_000)))
            await turn.emit(.contextCompacted(DirectAgentContextCompaction(
                trigger: .automatic, originalEstimatedTokenCount: 900, estimatedTokenCount: 100,
                contextWindowTokens: 1_000, summarizedMessageCount: 8, keptRecentMessageCount: 2
            )))
            await turn.run(Session.toolCall("done"), result: Session.toolResult)
            await turn.emit(.toolCallStarted(Session.toolCall("open")))
            // Unless the machine is slow, this text is not on the wire yet.
            await turn.emit(.content("bb"))

            let start = session.transport.messageCount
            try await Self.resume(session, id: 4)
            let trace = session.trace(of: child, from: start)
            #expect(trace.first?.hasPrefix("message ") == true && trace.first?.hasSuffix("Go on") == true)
            #expect(trace.dropFirst().filter { $0 != "whole text bb" }.prefix(7) == [
                "whole thought Hm", "whole text \(String(repeating: "a", count: 2_000))", "compaction completed",
                "tool done completed", "tool open pending", "replay_complete", Self.notice,
            ])
            let tree = session.tree(from: start)
            #expect(tree.first == "root: update Worker")
            // The history of the root names the child, and comes after it.
            let marker = try #require(tree.firstIndex(of: "root: replay_complete"))
            #expect(try #require(tree.firstIndex(of: "Worker: replay_complete")) < marker)
            // What it can do, and what it does, is current: after the marker of its
            // parent.
            let updates = session.transport.sessionUpdates(from: start, of: session.sessionID)
            let rootMarker = try #require(updates.firstIndex { $0["sessionUpdate"] as? String == "replay_complete" })
            for (index, update) in updates.enumerated() where update["sessionId"] as? String == child {
                #expect((update["capabilities"] != nil || update["state"] != nil) == (index > rootMarker))
            }
            #expect(tree.last == "root: idle end_turn [\(session.played.rowID(of: turn, execution: 2)), \(child)]")

            await turn.emit(.toolCallCompleted(Session.toolCall("open"), Session.toolResult))
            await turn.emit(.content(String(repeating: "c", count: 2_000)))
            turn.finish("Done")
            await session.waitForChild(child, from: start, line: "idle end_turn")
            // The text after the calls is another message, and one.
            var texts: [String: String] = [:]
            for chunk in session.updates("agent_message_chunk", of: child) {
                texts[chunk["messageId"] as? String ?? "", default: ""]
                    += (chunk["content"] as? [String: Any])?["text"] as? String ?? ""
            }
            #expect(texts.values.contains("bb" + String(repeating: "c", count: 2_000)))
            let whole = try #require(session.updates("agent_message", of: child).first)
            #expect(texts[whole["messageId"] as? String ?? ""] == String(repeating: "a", count: 2_000))
        }
    }

    /// The text goes on in the message the replay repeated.
    @Test
    func aStreamingMessageKeepsItsID() async throws {
        try await Self.run(withAgent: "Worker") { session, agent in
            let child = session.childID(of: agent)
            await agent.emit(.content(String(repeating: "a", count: 2_000)))
            for id in 3...5 {
                try await Self.resume(session, id: id, replays: id != 4)
                await agent.emit(.content(String(repeating: "\(id)", count: 2_000)))
            }
            agent.finish("Done")
            await session.waitForChild(child, line: "idle end_turn")
            let updates = session.transport.sessionUpdates(of: child)
                .filter { ($0["sessionUpdate"] as? String)?.hasPrefix("agent_message") == true }
            #expect(updates.map { $0["sessionUpdate"] as? String } == [
                "agent_message_chunk", "agent_message", "agent_message_chunk", "agent_message_chunk",
                "agent_message", "agent_message_chunk",
            ])
            #expect(Set(updates.map { $0["messageId"] as? String }).count == 1)
            let whole = updates.last { $0["sessionUpdate"] as? String == "agent_message" }?["content"] as? [[String: Any]]
            #expect((whole?.first?["text"] as? String)?.count == 6_000)
        }
    }

    /// An agent that rests has no turn to repeat, and what it is now follows; of
    /// one that is gone only the name is left. Neither gets an end nobody told.
    @Test
    func whatIsOverIsOnlyNamed() async throws {
        try await Self.run { session in
            _ = try await session.bridge.sessionRunner.taskOrchestrator.createTasks(
                sessionID: session.sessionID, tasks: ["a", "b"].map { TaskDefinition(id: $0, title: $0) }
            )
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let resting = try await session.played.startAgent("Resting", taskID: "a")
            let closed = try await session.played.startAgent("Closed", taskID: "b")
            turn.finish("Done")
            await handler.value
            resting.finish("Rested")
            await session.waitForChild(session.childID(of: resting), line: "idle end_turn")
            #expect(try await session.played.runtime.closeAgent(id: closed.agentID ?? ""))
            await session.wait(for: "idle end_turn")
            await session.settle()

            var start = session.transport.messageCount
            try await Self.resume(session, id: 3)
            #expect(session.trace(of: session.childID(of: resting), from: start)
                == ["replay_complete", Self.notice, "idle end_turn"])
            #expect(session.trace(of: session.childID(of: closed), from: start) == ["replay_complete", Self.notice])
            let updates = session.transport.sessionUpdates(from: start, of: session.sessionID)
                .filter { $0["sessionUpdate"] as? String == "subagent_update" }
            let ofClosed = updates.filter { $0["sessionId"] as? String == session.childID(of: closed) }
            #expect(ofClosed.count == 1)
            #expect(Set(ofClosed.first?.keys.map(\.self) ?? []) == ["sessionUpdate", "sessionId", "title", "description"])
            let ofResting = updates.filter { $0["sessionId"] as? String == session.childID(of: resting) }
            #expect(ofResting.map { $0["capabilities"] != nil } == [false, true, false])
            #expect((ofResting.last?["state"] as? [String: Any])?["stopReason"] as? String == "end_turn")

            // Without the history nothing is said of the one that is gone.
            start = session.transport.messageCount
            try await Self.resume(session, id: 4, replays: false)
            #expect(session.trace(of: session.childID(of: closed), from: start).isEmpty)
            #expect(session.tree(from: start) == [
                "root: update Resting", "Resting: idle end_turn", "root: mirror Resting idle end_turn",
                "root: idle end_turn",
            ])
        }
    }

    /// Each under its parent, which comes first; what the child of a child can do
    /// follows the marker of its own parent.
    @Test
    func aTreeIsReplayedFromItsRoot() async throws {
        try await Self.run(isAssistant: true) { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let lead = try await session.played.startCoordinator("Lead")
            let helper = try await session.played.startAgent("Helper", by: lead)
            turn.finish("Done")
            await handler.value
            await session.wait(for: "idle end_turn [\(session.played.rowID(of: lead)), "
                + "\(session.played.rowID(of: helper)), \(session.childID(of: lead))]")
            let start = session.transport.messageCount
            try await Self.resume(session, id: 3)
            let tree = session.tree(from: start)
            #expect(tree.prefix(6) == [
                "root: update Lead", "Lead: update Helper", "Lead: message Coordinate.", "Lead: replay_complete",
                "Helper: message Do the work.", "Helper: replay_complete",
            ])
            #expect(tree.suffix(5) == [
                "Helper: running", "Lead: mirror Helper running", "Lead: running [\(session.childID(of: helper))]",
                "root: mirror Lead running [\(session.childID(of: helper))]", session.tree().last,
            ])
            helper.finish("Helped")
            lead.finish("Led")
        }
    }

    /// An agent whose directory is gone says so, instead of naming a place that
    /// is not there; its history still tells where it was. It is told again as
    /// soon as it is back.
    @Test
    func aDirectoryThatIsGoneIsCleared() async throws {
        try await Self.run(withAgent: "Worker") { session, agent in
            let child = session.childID(of: agent)
            let workspace = session.played.workspace
            func resume(id: Int, replays: Bool) async throws -> [Any?] {
                let start = session.transport.messageCount
                try await session.deliver("session/resume", id: .number(Double(id)), params: [
                    "cwd": .string(workspace.path),
                    "replayFrom": replays ? .object(["type": .string("start")]) : .null,
                ]).value
                #expect(session.transport.response(id: id)?["result"] != nil)
                return session.transport.sessionUpdates(from: start, of: session.sessionID)
                    .filter { $0["sessionId"] as? String == child && $0["title"] != nil }
                    .map { $0["cwd"] }
            }
            try FileManager.default.removeItem(at: workspace)
            let gone = try await resume(id: 3, replays: true)
            #expect(gone.count == 2)
            #expect(gone.first as? String == workspace.path)
            #expect(gone.last is NSNull)
            func corrections() -> [String?] {
                session.updates("subagent_update").filter { $0["cwd"] != nil && $0["title"] == nil }.map { $0["cwd"] as? String }
            }
            await agent.run(Session.toolCall("gone"), result: Session.toolResult)
            await session.waitForChild(child, line: "tool gone completed")
            #expect(corrections().isEmpty)
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            await agent.run(Session.toolCall("back"), result: Session.toolResult)
            await session.transport.wait { !corrections().isEmpty }
            #expect(try await resume(id: 4, replays: false) as? [String] == [workspace.path])
            await agent.run(Session.toolCall("later"), result: Session.toolResult)
            await session.waitForChild(child, line: "tool later completed")
            #expect(corrections() == [workspace.path])
            agent.finish("Done")
            await session.waitForChild(child, line: "idle end_turn")
        }
    }

    /// The replay stops after the children: each had its history and its marker,
    /// the root has none, and what was held back follows the error. The next
    /// resume tells everything.
    @Test
    func aReplayThatFailsHalfwayLeavesNoHole() async throws {
        try await ACPSubAgentTestSession.run(version: .v2) { played in
            let session = Session(played: played)
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await played.nextRootTurn()
            let agent = try await played.startAgent("Worker")
            turn.finish("Done")
            await handler.value
            await agent.emit(.content(String(repeating: "a", count: 2_000)))
            let (writer, sessionID) = (await session.bridge.writer, session.sessionID)

            played.willSend("session/resume", id: 3, replays: true)
            let start = session.transport.messageCount
            #expect(await writer.beginReplay(sessionID: sessionID))
            await writer.replayChildSessions(of: sessionID)
            await agent.emit(.content(String(repeating: "b", count: 2_000)))
            await writer.failReplay(sessionID: sessionID, id: .number(3), error: .internalError("No"))
            await writer.endReplay(sessionID: sessionID)
            #expect(session.tree(from: start) == [
                "root: update Worker", "Worker: message Do the work.", "Worker: whole text \(String(repeating: "a", count: 2_000))",
                "Worker: replay_complete", "Worker: text \(String(repeating: "b", count: 2_000))",
            ])
            let error = try #require(session.transport.decodedMessages.firstIndex { $0["error"] != nil })
            #expect(error == session.transport.messageCount - 2)

            try await Self.resume(session, id: 4)
            let whole = try #require(session.updates("agent_message", of: session.childID(of: agent)).last)
            #expect(((whole["content"] as? [[String: Any]])?.first?["text"] as? String)?.count == 4_000)
            agent.finish("Done")
            await session.waitForChild(session.childID(of: agent), line: "idle end_turn")
        }
    }

    /// The history of a saved session holds no child, and none is made up.
    @Test
    func aSessionThatIsOpenedAgainHasNoChild() async throws {
        try await ACPSubAgentTestSession.run(version: .v2) { played in
            let session = Session(played: played)
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await played.nextRootTurn()
            let agent = try await played.startAgent("Worker")
            agent.finish("Done")
            await session.waitForChild(session.childID(of: agent), line: "idle end_turn")
            turn.finish("Done")
            await handler.value
            let client = try await ACPV2SetupConnection(workspace: played.workspace)
            _ = try client.result(await client.request("session/resume", client.setup(played.sessionID, [
                "replayFrom": ["type": "start"],
            ])))
            #expect(client.updates("user_message").count == 1)
            #expect(client.updates("replay_complete").count == 1)
            #expect(client.updates("subagent_update").isEmpty)
            #expect(client.updates("notice").isEmpty)
            await client.bridge.shutdown()
        }
    }
}
