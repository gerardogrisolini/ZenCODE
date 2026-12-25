//
//  ACPV1ChildSessionTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  The delegated agents of an ACP v1 session as its child sessions, for a client
//  that declared `subagents`: what the client reads, and in which order. What is
//  the same on ACP v2 is in `ACPV2ChildSessionTests`. `runV1` checks the whole wire
//  against `ACPV2WireRules`, in its form for ACP v1.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

private extension ACPWriter {
    /// Cancels `task`, which waits for the answer of the request `id`, and answers
    /// it, in one step: the task reads the answer.
    func cancel(_ task: Task<ChatConsentDecision?, Never>, answering id: Int, _ optionID: String) {
        task.cancel()
        handleResponse(.object([
            "jsonrpc": .string("2.0"), "id": .number(Double(id)),
            "result": .object(["outcome": .object([
                "outcome": .string("selected"), "optionId": .string(optionID),
            ])]),
        ]))
    }
}

@Suite(.timeLimit(.minutes(1)))
struct ACPV1ChildSessionTests {
    private typealias Session = ACPV2PromptTestSession

    private static let edit = presentedToolCall(
        id: "call_0", name: "local.write",
        argumentsObject: ["path": "App.swift", "content": "let a = 2\n"], argumentsJSON: ""
    )

    private static func identity(_ agent: PlayedTurn, in session: Session) throws -> AgentToolAuthorizationRequest.DelegatedIdentity {
        .init(agentID: try #require(agent.agentID), rootSessionID: session.sessionID)
    }

    // MARK: - The capability

    /// A client reads child sessions only when it says so with an object, and a
    /// session that is open keeps the form it has.
    @Test(arguments: [
        ("{}", true), (#"{"x":1}"#, true), ("null", false), ("true", false), ("[]", false), (#""yes""#, false),
    ])
    func onlyAnObjectDeclaresSubAgents(value: String, isDeclared: Bool) async throws {
        try await ACPSubAgentTestSession.run { played in
            func initialize(_ value: String) async {
                await played.bridge.handleLine(
                    #"{"jsonrpc":"2.0","id":7,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{"subagents":\#(value)}}}"#
                )
            }
            await initialize("{}")
            #expect(await played.bridge.exposesChildSessions == false, "a session is open")
            await played.bridge.handleMessage([
                "jsonrpc": "2.0", "id": 8, "method": "session/close", "params": ["sessionId": played.sessionID],
            ])
            await initialize(value)
            #expect(await played.bridge.exposesChildSessions == isDeclared)
            #expect(await played.bridge.writer.writesChildSessions == isDeclared)
            await initialize("null")
            #expect(await played.bridge.exposesChildSessions == false)
            #expect(await played.bridge.writer.writesChildSessions == false)
        }
    }

    // MARK: - A turn

    /// The whole life of an execution: the state is the parent's to tell, the text
    /// is told before the end, and the diff is the one of ACP v1.
    @Test
    func aTurnIsReadInItsOwnSession() async throws {
        try await Session.runV1 { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let agent = try await session.played.startAgent("Worker", prompt: "Fix the lexer.")
            let (row, child) = (session.played.rowID(of: agent), session.childID(of: agent))
            await agent.emit(.thought("Hm"))
            await agent.emit(.content("Loo"))
            await agent.emit(.content("king."))
            await agent.emit(.toolCallStarted(Self.edit))
            await agent.emit(.toolCallCompleted(Self.edit, DirectAgentToolResult(output: "done", summary: "done", fileChanges: [
                OperationFileChange(
                    path: session.played.workspace.appendingPathComponent("App.swift").path,
                    oldText: "let a = 1\n", newText: "let a = 2\n"
                ),
            ])))
            await agent.emit(.content("Done."))
            agent.finish("Looking.Done.")
            await session.wait(for: "tool \(row) completed")
            turn.finish("Done")
            await handler.value

            // Where the row opens depends on who reads the agent first.
            let opening = ["pending", "in_progress"].map { "root: tool \(row) \($0)" }
            #expect(session.tree().filter { !opening.contains($0) } == [
                "root: announce Worker", "Worker: message Fix the lexer.", "root: mirror Worker running",
                "Worker: thought Hm", "Worker: text Looking.",
                "Worker: tool call_0 pending", "Worker: tool call_0 completed", "Worker: text Done.",
                "root: mirror Worker idle end_turn", "root: tool \(row) completed",
            ])
            let announcement = try #require(session.updates("subagent_update").first)
            #expect(announcement["cwd"] as? String == session.played.workspace.path)
            #expect((announcement["additionalDirectories"] as? [Any])?.isEmpty == true)
            #expect((announcement["capabilities"] as? [String: Any])?["cancel"] is [String: Any])
            let configuration = try #require(session.updates("config_option_update", of: child).last)
            #expect((configuration["configOptions"] as? [[String: Any]])?.map { $0["id"] as? String } == ["model"])
            let completion = try #require(session.updates("tool_call_update", of: child).last)
            let diff = (completion["content"] as? [[String: Any]])?.last
            #expect(diff?["oldText"] as? String == "let a = 1\n")
            #expect(diff?["newText"] as? String == "let a = 2\n")
            // The row links to the child, and shows how it ended.
            let content = session.updates("tool_call_update").last { $0["toolCallId"] as? String == row }?["content"]
            #expect((content as? [[String: Any]])?.map { $0["type"] as? String } == ["session", "content"])
            #expect((content as? [[String: Any]])?.first?["sessionId"] as? String == child)
        }
    }

    @Test
    func aFailedTurnSaysWhyAndEndsItsCalls() async throws {
        struct Failure: LocalizedError {
            var errorDescription: String? { "The model is gone." }
        }
        try await Session.runV1(withAgent: "Worker") { session, agent in
            let row = session.played.rowID(of: agent)
            await agent.emit(.toolCallStarted(Self.edit))
            let start = session.transport.messageCount
            await agent.emit(.content("Wai"))
            agent.fail(Failure())
            await session.wait(for: "tool \(row) failed", from: start)
            #expect(session.tree(from: start) == [
                "Worker: text Wai", "Worker: tool call_0 failed", "root: mirror Worker idle error", "root: tool \(row) failed",
            ])
            let state = session.updates("subagent_update").last?["state"] as? [String: Any]
            let error = state?["error"] as? [String: Any]
            #expect(error?["code"] as? Int == -32603)
            #expect(error?["message"] as? String == "The model is gone.")
        }
    }

    /// The parent of an agent's agent is the agent. What waits in the background
    /// is no state of ACP v1: nothing is said of it.
    @Test
    func theAgentsOfADelegatedCoordinatorAreItsChildren() async throws {
        try await Session.runV1(isAssistant: true) { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let lead = try await session.played.startCoordinator("Lead")
            let helper = try await session.played.startAgent("Helper", by: lead)
            let (leadID, helperID) = (session.childID(of: lead), session.childID(of: helper))
            turn.finish("Done")
            await handler.value
            await session.waitForChild(leadID, line: "mirror Helper running")
            #expect(session.updates("session_message", of: helperID).first?["senderSessionId"] as? String == leadID)

            let start = session.transport.messageCount
            let wait = Session.toolCall("wait", "agent.wait")
            await lead.emit(.toolCallStarted(wait))
            helper.finish("Helped")
            await session.waitForChild(leadID, line: "mirror Helper idle end_turn")
            await lead.emit(.toolCallCompleted(wait, Session.toolResult))
            lead.finish("Led")
            await session.wait(for: "tool \(session.played.rowID(of: lead)) completed")
            #expect(session.tree(from: start).filter { !$0.contains("tool acp:") } == [
                "Lead: tool wait pending", "Lead: mirror Helper idle end_turn", "Lead: tool wait completed",
                "root: mirror Lead idle end_turn",
            ])
        }
    }

    // MARK: - Messages

    /// What goes from one session to another is a `session_message`, and nothing
    /// of it is a message of the session's own agent.
    @Test
    func theRoomIsReadWhereItIsAddressed() async throws {
        try await Session.runV1(withAgent: "Worker") { session, agent in
            let (child, agentID) = (session.childID(of: agent), try #require(agent.agentID))
            try await session.played.send("Look at the lexer.", to: .direct([agentID]))
            try await session.played.send("It is broken.", from: agentID, to: .coordinator)
            try await session.played.send("May I?", from: agentID, to: .operator)
            await agent.run(Session.toolCall("a"), result: Session.toolResult)
            await session.transport.wait { session.updates("session_message").count == 2 }
            let received = try #require(session.updates("session_message", of: child).last)
            #expect(session.messages(to: agent).last?.hasSuffix("Look at the lexer.") == true)
            #expect(received["senderSessionId"] as? String == session.sessionID)
            for update in session.updates("session_message") {
                #expect(update["senderSessionId"] as? String == child)
                #expect(update["recipientSessionId"] as? String == session.sessionID)
            }
            #expect(!session.played.messages().contains { $0.contains("💬") })
        }
    }

    // MARK: - Permissions

    /// The agent asks in its own session, about the call that session shows, also
    /// after the prompt that started it was answered.
    @Test
    func anAgentAsksInItsOwnSession() async throws {
        try await Session.runV1(withAgent: "Worker") { session, agent in
            let child = session.childID(of: agent)
            let start = session.transport.messageCount
            for (number, option) in [(1, "allow_once"), (2, "reject_once")] {
                let call = Session.toolCall("call_\(number)")
                if number == 1 { await agent.emit(.toolCallStarted(call)) }
                let decision = await session.askPermission(
                    call.id, in: agent, delegatedIdentity: try Self.identity(agent, in: session)
                )
                await session.waitForChild(child, line: "ask \(number)")
                try await session.answerPermission(number, option)
                let isAllowed = await decision.value == .allowOnce
                #expect(isAllowed == (number == 1))
                await agent.emit(.toolCallCompleted(call, isAllowed
                    ? Session.toolResult : DirectAgentToolResult(output: "Tool error: Denied.", summary: "")))
            }
            #expect(session.tree(from: start) == [
                "Worker: tool call_1 pending", "root: mirror Worker requires_action", "Worker: ask 1",
                "Worker: tool call_1 in_progress", "root: mirror Worker running", "Worker: tool call_1 completed",
                "Worker: tool call_2 pending", "root: mirror Worker requires_action", "Worker: ask 2",
                "root: mirror Worker running", "Worker: tool call_2 failed",
            ])
            let requests = session.transport.decodedMessages.filter { $0["method"] as? String == "session/request_permission" }
            for request in requests {
                let toolCall = (request["params"] as? [String: Any])?["toolCall"] as? [String: Any]
                #expect(toolCall?["title"] == nil, "the client knows the call")
                #expect(!String(describing: toolCall).contains("Requested by"), "the session says who asks")
            }
        }
    }

    /// Nothing is withdrawn: the client answers a request whose work was cancelled,
    /// or whose agent is gone, by itself, and its answer permits nothing.
    @Test(arguments: [false, true])
    func anAnswerThatComesTooLatePermitsNothing(isClosed: Bool) async throws {
        try await Session.runV1(withAgent: "Worker") { session, agent in
            let (child, row) = (session.childID(of: agent), session.played.rowID(of: agent))
            await agent.emit(.toolCallStarted(Session.toolCall("call_1")))
            let decision = await session.askPermission(
                "call_1", in: agent, delegatedIdentity: try Self.identity(agent, in: session)
            )
            await session.waitForChild(child, line: "ask 1")
            let start = session.transport.messageCount
            if isClosed {
                #expect(try await session.played.runtime.closeAgent(id: agent.agentID ?? ""))
            } else {
                try await session.cancel(child).value
            }
            #expect(await decision.value == nil)
            await session.wait(for: "tool \(row) failed", from: start)
            // The turn does not wait for the user while it winds down.
            #expect(session.tree(from: start).filter { $0 != "root: mirror Worker running" } == [
                "Worker: tool call_1 failed", "root: mirror Worker idle cancelled",
            ] + (isClosed ? ["root: close Worker"] : []) + ["root: tool \(row) failed"])

            let count = session.transport.messageCount
            try await session.answerPermission(1, "allow_always")
            await session.settle()
            #expect(session.transport.messageCount == count)
        }
    }

    /// An answer that was on its way when the call was cancelled is no consent
    /// either: nothing remembers it.
    @Test
    func anAnswerThatMeetsTheCancellationPermitsNothing() async throws {
        try await Session.runV1(withAgent: "Worker") { session, agent in
            let child = session.childID(of: agent)
            let decision = await session.askPermission(
                "call_1", in: agent, delegatedIdentity: try Self.identity(agent, in: session)
            )
            await session.waitForChild(child, line: "ask 1")
            await session.bridge.writer.cancel(decision, answering: 1, "allow_always")
            #expect(await decision.value == nil)
            #expect(!session.trace(of: child).contains("tool call_1 in_progress"))
        }
    }

    /// ACP v1 has no cancelled calls: one that was stopped failed. What ended by
    /// itself keeps its end.
    @Test
    func aStoppedCallFailed() async throws {
        try await Session.runV1(withAgent: "Worker") { session, agent in
            let child = session.childID(of: agent)
            agent.windDownByHand()
            for id in ["stopped", "won", "open"] {
                await agent.emit(.toolCallStarted(Session.toolCall(id)))
            }
            let start = session.transport.messageCount
            try await session.cancel(child).value
            await agent.emit(.toolCallCompleted(
                Session.toolCall("stopped"), DirectAgentToolResult(output: "Tool error: No", summary: "")
            ))
            await agent.emit(.toolCallCompleted(Session.toolCall("won"), Session.toolResult))
            agent.fail(CancellationError())
            await session.transport.wait { session.tree(from: start).contains("root: mirror Worker idle cancelled") }
            #expect(session.trace(of: child, from: start) == ["tool stopped failed", "tool won completed", "tool open failed"])
        }
    }

    // MARK: - What the client can send

    /// A `session/cancel` stops the agent, and nothing else. One without a task
    /// is there for the next message.
    @Test
    func aChildCanBeCancelled() async throws {
        try await Session.runV1 { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let agent = try await session.played.startAgent("Worker")
            let child = session.childID(of: agent)
            await agent.emit(.toolCallStarted(Session.toolCall("open")))
            let start = session.transport.messageCount
            await agent.emit(.content("Unfi"))
            // A client can send it as a request, which is answered.
            try await session.deliver("session/cancel", id: .number(5), params: ["sessionId": .string(child)]).value
            #expect(session.transport.response(id: 5)?["result"] != nil)
            await session.wait(for: "tool \(session.played.rowID(of: agent)) failed", from: start)
            #expect(session.tree(from: start) == [
                "Worker: text Unfi", "Worker: tool open failed", "root: mirror Worker idle cancelled",
                "root: tool \(session.played.rowID(of: agent)) failed",
            ])
            try await session.played.runtime.queuePrompt("Again", for: #require(agent.agentID))
            let next = try await session.played.nextAgentTurn()
            next.finish("Yes")
            await session.wait(for: "tool \(session.played.rowID(of: agent, execution: 2)) completed")

            // The turn of the session goes on, and a child that rests, or that never
            // was, has nothing to cancel.
            let count = session.transport.messageCount
            try await session.cancel(child).value
            try await session.cancel("\(session.sessionID)#agent_0c0c0c0c-1111-2222-3333-444444444444").value
            await session.settle()
            #expect(session.transport.messageCount == count)
            turn.finish("Done")
            await handler.value
            #expect((session.transport.response(id: 2)?["result"] as? [String: Any])?["stopReason"] as? String == "end_turn")
        }
    }

    /// Everything else is refused, for a child that works, for one that is gone,
    /// and for one that never was: no session can have an id of that form.
    @Test
    func nothingElseCanBeSentForAChild() async throws {
        try await Session.runV1(withAgent: "Worker") { session, agent in
            let gone = "\(session.sessionID)#agent_0c0c0c0c-1111-2222-3333-444444444444"
            var id = 100
            for childID in [session.childID(of: agent), gone] {
                for method in [
                    "session/prompt", "session/load", "session/resume", "session/close", "session/delete",
                    "session/set_mode", "session/set_config_option", "_zencode/session/set_model", "session/new",
                ] {
                    id += 1
                    try await session.deliver(method, id: .number(Double(id)), params: [
                        "sessionId": .string(childID), "cwd": .string(session.played.workspace.path), "mcpServers": .array([]),
                        "prompt": .array([]), "modeId": .string("default"),
                        "history": .array([.object(["role": .string("user"), "content": .string("Hello")])]),
                    ]).value
                    #expect(session.transport.errorCode(id: id) == -32602, "\(method)")
                }
            }
            agent.finish("Done")
            await session.wait(for: "tool \(session.played.rowID(of: agent)) completed")
        }
    }

    // MARK: - The end of the session

    /// The text an agent wrote comes before the answer of the close, and nothing of
    /// the tree after it. Its requests end without a word.
    @Test(arguments: ["session/close", "session/delete"])
    func theEndOfTheSessionEndsItsChildren(method: String) async throws {
        try await Session.runV1(withAgent: "Worker") { session, agent in
            let child = session.childID(of: agent)
            await agent.emit(.toolCallStarted(Session.toolCall("call_1")))
            let decision = await session.askPermission(
                "call_1", in: agent, delegatedIdentity: try Self.identity(agent, in: session)
            )
            await session.waitForChild(child, line: "ask 1")
            let start = session.transport.messageCount
            await agent.emit(.content("Unsent"))
            try await session.deliver(method, id: .number(9), params: [:]).value
            #expect(await decision.value == nil)
            await agent.emit(.content("Late"))
            agent.finish("Late")
            try await session.answerPermission(1, "allow_once")
            await session.settle()
            #expect(session.tree(from: start) == ["Worker: text Unsent"])
            #expect(session.transport.decodedMessages.last?["id"] as? Int == 9)
            // A request of the agent that was still on its way asks nobody.
            let late = await session.askPermission(
                "call_2", in: agent, delegatedIdentity: try Self.identity(agent, in: session)
            )
            #expect(await late.value == nil)
            await #expect(throws: ACPError.self) {
                try await session.bridge.writer.request(
                    method: "session/request_permission", params: .object(["sessionId": .string(child)])
                )
            }
        }
    }
}
