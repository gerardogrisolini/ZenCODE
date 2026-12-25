//
//  ACPV2ChildSessionTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  The delegated agents of an ACP v2 session as its child sessions, from the
//  runtime to the wire: what the client reads, and in which order. The agents run
//  in a real runtime, and `run` checks the whole wire against `ACPV2WireRules`.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct ACPV2ChildSessionTests {
    private typealias Session = ACPV2PromptTestSession

    private static let edit = DirectAgentToolCall(
        id: "call_0", name: "local.edit", argumentsObject: ["path": "App.swift"],
        argumentsJSON: #"{"path":"App.swift"}"#
    )

    // MARK: - A turn

    /// The whole life of an execution, on the child, on its parent, and in the
    /// row that links to it.
    @Test
    func aTurnIsReadInItsOwnSession() async throws {
        try await Session.run { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let agent = try await session.played.startAgent("Worker", prompt: "Fix the lexer.")
            let (row, child) = (session.played.rowID(of: agent), session.childID(of: agent))
            await agent.emit(.thought("Hm"))
            await agent.emit(.content("Loo"))
            await agent.emit(.content("king."))
            await agent.emit(.toolCallStarted(Self.edit))
            await agent.emit(.toolCallCompleted(Self.edit, Session.toolResult))
            await agent.emit(.content("Done."))
            agent.finish("Looking.Done.")
            await session.wait(for: "tool \(row) completed")
            await session.wait(for: "running")
            turn.finish("Done")
            await handler.value

            #expect(session.trace(of: child) == [
                "message Fix the lexer.", "running", "thought Hm", "text Looking.",
                "tool call_0 pending", "tool call_0 completed", "text Done.", "idle end_turn",
            ])
            let configuration = try #require(session.updates("config_option_update", of: child).last)
            let options = configuration["configOptions"] as? [[String: Any]]
            #expect(options?.map { $0["configId"] as? String } == ["model"])
            #expect(options?.first?["currentValue"] as? String == "test-model")
            // The end of the turn is one step: the child, its mirror, the row, and
            // only then the state of the root, without either.
            let tree = session.tree()
            let end = try #require(tree.firstIndex(of: "Worker: idle end_turn"))
            #expect(tree[end...].prefix(4) == [
                "Worker: idle end_turn", "root: mirror Worker idle end_turn", "root: tool \(row) completed",
                "root: running",
            ])
            // The announcement comes before the row that links to the child.
            let announcement = try #require(session.updates("subagent_update").first)
            #expect(announcement["title"] as? String == "Worker")
            #expect(announcement["description"] as? String == "Developer")
            #expect(announcement["cwd"] as? String == session.played.workspace.path)
            let rows = session.updates("tool_call_update").filter { $0["toolCallId"] as? String == row }
            for update in rows {
                #expect((update["content"] as? [[String: Any]])?.first?["sessionId"] as? String == child)
            }
            #expect((rows.last?["content"] as? [[String: Any]])?.count == 2, "the link and the answer")
            #expect(session.chunksOfTheRoot.isEmpty)
            // The message that started it says who sent it.
            let message = try #require(session.updates("session_message", of: child).first)
            #expect(message["senderSessionId"] as? String == session.sessionID)
            #expect(message["recipientSessionId"] as? String == child)
            // The text of a message has one id, the thought and the next text
            // another.
            let ids = ["agent_thought_chunk", "agent_message_chunk"].flatMap { kind in
                session.updates(kind, of: child).map { $0["messageId"] as? String }
            }
            #expect(Set(ids).count == 3)
        }
    }

    @Test
    func aFailedTurnSaysWhyAndEndsItsCalls() async throws {
        struct Failure: LocalizedError {
            var errorDescription: String? { "The model is gone." }
        }
        try await Session.run(withAgent: "Worker") { session, agent in
            let (row, child) = (session.played.rowID(of: agent), session.childID(of: agent))
            await agent.emit(.toolCallStarted(Self.edit))
            let start = session.transport.messageCount
            await agent.emit(.content("Wai"))
            agent.fail(Failure())
            await session.wait(for: "tool \(row) failed", from: start)
            await session.wait(for: "idle end_turn", from: start)
            #expect(session.tree(from: start) == [
                "Worker: text Wai", "Worker: tool call_0 failed", "Worker: idle error",
                "root: mirror Worker idle error", "root: tool \(row) failed", "root: idle end_turn",
            ])
            let error = session.updates("state_update", of: child).last?["error"] as? [String: Any]
            #expect(error?["code"] as? Int == -32603)
            #expect(error?["message"] as? String == "The model is gone.")

            // The agent is still there: a message gives it another turn, in the
            // same session.
            try await session.prompt("@worker Again", id: 3).value
            let again = try await session.played.nextAgentTurn()
            again.finish("Yes")
            await session.wait(for: "tool \(session.played.rowID(of: agent, execution: 2)) completed")
            #expect(session.trace(of: child).suffix(2) == ["running", "idle end_turn"])
        }
    }

    /// Two executions in a row are two turns, however close they are.
    @Test
    func workThatWaitsIsAnotherTurn() async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            let child = session.childID(of: agent)
            let start = session.transport.messageCount
            try await session.played.runtime.queuePrompt("Then this.", for: #require(agent.agentID))
            agent.finish("One")
            let second = try await session.played.nextAgentTurn()
            await second.emit(.content("Two"))
            second.finish("Two")
            await session.wait(for: "tool \(session.played.rowID(of: agent, execution: 2)) completed")
            #expect(session.trace(of: child, from: start) == [
                "idle end_turn", "message Then this.", "running", "text Two", "idle end_turn",
            ])
            // Nobody said who queued it.
            let message = try #require(session.updates("session_message", of: child).last)
            #expect(message["senderSessionId"] == nil)
        }
    }

    @Test
    func theUsageOfAnAgentIsItsOwn() async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            let child = session.childID(of: agent)
            await agent.emit(.contextWindow(DirectAgentContextWindowStatus(
                usedTokens: 120, maxTokens: 1_000, modelID: "test-model", isApproximate: false
            )))
            agent.finish("Done")
            await session.waitForChild(child, line: "idle end_turn")
            #expect(session.trace(of: child).suffix(2) == ["usage 120", "idle end_turn"])
            #expect(session.updates("usage_update").isEmpty)
        }
    }

    // MARK: - Tool calls

    /// The same id names two calls of the provider, the paths are the agent's,
    /// and a call that never started is described before it ends.
    @Test
    func theCallsOfAnAgentKeepTheirIDsApart() async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            let child = session.childID(of: agent)
            let start = session.transport.messageCount
            await agent.run(Self.edit, result: Session.toolResult)
            await agent.run(Self.edit, result: DirectAgentToolResult(output: "Tool error: No", summary: ""))
            await agent.emit(.toolCallCompleted(Session.toolCall("late"), Session.toolResult))
            #expect(session.trace(of: child, from: start) == [
                "tool call_0 pending", "tool call_0 completed", "tool call_0#2 pending", "tool call_0#2 failed",
                "tool late pending", "tool late completed",
            ])
            let creation = try #require(session.updates("tool_call_update", of: child).first)
            #expect(creation["title"] as? String == "local.edit App.swift", "the session says whose it is")
            let locations = creation["locations"] as? [[String: Any]]
            #expect(locations?.first?["path"] as? String
                == session.played.workspace.appendingPathComponent("App.swift").path)
            #expect(session.trace(from: start).isEmpty, "nothing of it is in the root")
        }
    }

    // MARK: - Permissions

    /// The agent's turn waits, in its own session; the turn of the root does
    /// not. An allowed call runs, a refused one ends as its completion says.
    @Test
    func anAgentAsksInItsOwnSession() async throws {
        try await Session.run { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let agent = try await session.played.startAgent("Worker")
            let child = session.childID(of: agent)
            let identity = AgentToolAuthorizationRequest.DelegatedIdentity(
                agentID: try #require(agent.agentID), rootSessionID: session.sessionID
            )
            let start = session.transport.messageCount
            for (number, option) in [(1, "allow_once"), (2, "reject_once")] {
                let call = Session.toolCall("call_\(number)")
                await agent.emit(.toolCallStarted(call))
                let decision = await session.askPermission(call.id, in: agent, delegatedIdentity: identity)
                await session.waitForChild(child, line: "ask \(number)")
                try await session.answerPermission(number, option)
                let isAllowed = await decision.value == .allowOnce
                #expect(isAllowed == (number == 1))
                await agent.emit(.toolCallCompleted(call, isAllowed
                    ? Session.toolResult : DirectAgentToolResult(output: "Tool error: Denied.", summary: "")))
            }
            #expect(session.trace(of: child, from: start) == [
                "tool call_1 pending", "requires_action", "ask 1", "tool call_1 in_progress", "running",
                "tool call_1 completed",
                "tool call_2 pending", "requires_action", "ask 2", "running", "tool call_2 failed",
            ])
            #expect(!session.trace().contains { $0.hasPrefix("ask") || $0.hasPrefix("requires_action") })
            turn.finish("Done")
            await handler.value
        }
    }

    /// The client is told of a call that asks before anything else is.
    @Test
    func aCallTheClientDoesNotKnowIsDescribedBeforeItAsks() async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            let child = session.childID(of: agent)
            let start = session.transport.messageCount
            let decision = await session.askPermission("call_1", in: agent, delegatedIdentity: .init(
                agentID: try #require(agent.agentID), rootSessionID: session.sessionID
            ))
            await session.waitForChild(child, line: "ask 1")
            #expect(session.trace(of: child, from: start) == ["tool call_1 pending", "requires_action", "ask 1"])
            let call = try #require(session.updates("tool_call_update", of: child).last)
            #expect(call["title"] as? String == "local.exec git push")
            #expect(call["kind"] as? String == "execute")
            try await session.answerPermission(1, "allow_once")
            #expect(await decision.value == .allowOnce)
        }
    }

    // MARK: - Two levels

    @Test
    func theAgentsOfADelegatedCoordinatorAreItsChildren() async throws {
        try await Session.run(isAssistant: true) { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let lead = try await session.played.startCoordinator("Lead")
            let helper = try await session.played.startAgent("Helper", by: lead)
            let (leadID, helperID) = (session.childID(of: lead), session.childID(of: helper))
            turn.finish("Done")
            await handler.value

            var updates = session.updates("subagent_update")
            #expect(Set(updates.compactMap { $0["sessionId"] as? String }) == [leadID])
            #expect((updates.first?["description"] as? String)?.contains("delegated coordinator") == true)
            updates = session.updates("subagent_update", of: leadID)
            #expect(Set(updates.compactMap { $0["sessionId"] as? String }) == [helperID])
            #expect(session.updates("session_message", of: helperID).first?["senderSessionId"] as? String == leadID)
            #expect(session.trace(of: leadID).last == "mirror Helper running"
                || session.trace(of: leadID).last == "running [\(helperID)]")
            // The rows of both are in the root, the sessions of its own agents
            // alone.
            #expect(session.lifecycle().last == "idle end_turn ["
                + "\(session.played.rowID(of: lead)), \(session.played.rowID(of: helper)), \(leadID)]")

            // While it waits for its agent, that is not behind it.
            var start = session.transport.messageCount
            let wait = Session.toolCall("wait", "agent.wait")
            await lead.emit(.toolCallStarted(wait))
            #expect(session.trace(of: leadID, from: start) == ["tool wait pending", "running"])
            helper.finish("Helped")
            await session.waitForChild(helperID, line: "idle end_turn")
            await lead.emit(.toolCallCompleted(wait, Session.toolResult))
            #expect(!session.trace(of: leadID, from: start).contains { $0.contains(helperID) })

            // The coordinator ends last, and its agent with it when it closes.
            start = session.transport.messageCount
            lead.finish("Led")
            await session.wait(for: "idle end_turn", from: start)
            #expect(session.trace(of: leadID, from: start) == ["idle end_turn"])
        }
    }

    // MARK: - The end of an agent

    /// The runtime tells nothing more of an agent that is closed: the snapshot
    /// does. A tool that ends after that changes nothing.
    @Test
    func aCloseCancelsTheTurnAndItsCalls() async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            let row = session.played.rowID(of: agent)
            await agent.emit(.toolCallStarted(Self.edit))
            let start = session.transport.messageCount
            await agent.emit(.content("Edi"))
            let agentID = try #require(agent.agentID)
            #expect(try await session.played.runtime.closeAgent(id: agentID))
            await session.wait(for: "idle end_turn", from: start)
            await agent.emit(.toolCallCompleted(Self.edit, Session.toolResult))
            await agent.emit(.content("Late"))
            await session.settle()
            #expect(session.tree(from: start) == [
                "Worker: text Edi", "Worker: tool call_0 cancelled", "Worker: idle cancelled",
                "root: mirror Worker idle cancelled", "root: close Worker", "root: tool \(row) failed",
                "root: idle end_turn",
            ])
        }
    }

    @Test
    func aCloseOfAnAgentWithdrawsWhatItAsked() async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            let child = session.childID(of: agent)
            let agentID = try #require(agent.agentID)
            await agent.emit(.toolCallStarted(Session.toolCall("call_1")))
            let decision = await session.askPermission(
                "call_1", in: agent, delegatedIdentity: .init(agentID: agentID, rootSessionID: session.sessionID)
            )
            await session.waitForChild(child, line: "ask 1")
            let start = session.transport.messageCount
            #expect(try await session.played.runtime.closeAgent(id: agentID))
            #expect(await decision.value == nil)
            await session.wait(for: "idle end_turn", from: start)
            #expect(session.trace(of: child, from: start) == ["withdraw 1", "tool call_1 cancelled", "idle cancelled"])

            // Its answer is too late, and it asks nothing more.
            try await session.answerPermission(1, "allow_always")
            let late = await session.askPermission(
                "call_2", in: PlayedTurn(agentID: agentID, prompt: "") { _ in },
                delegatedIdentity: .init(agentID: agentID, rootSessionID: session.sessionID)
            )
            #expect(await late.value == nil)
            #expect(session.trace(of: child, from: start).count == 3)
        }
    }

    /// Its work is over already: only that it cannot be cancelled any more.
    @Test
    func anAgentThatIsClosedWhileItRestsHasNothingToCancel() async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            await session.finish(agent)
            let start = session.transport.messageCount
            let agentID = try #require(agent.agentID)
            #expect(try await session.played.runtime.closeAgent(id: agentID))
            await session.settle()
            #expect(session.tree(from: start) == ["root: close Worker"])
        }
    }

    /// Another session of the client takes the backend, whose runtime shuts down
    /// with its agents. The observer of that backend tells it, and nobody
    /// cancelled what they did.
    @Test
    func theAgentsOfAReplacedBackendWereInterrupted() async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            let child = session.childID(of: agent)
            let start = session.transport.messageCount
            try await session.replaceBackend()
            await session.wait(for: "idle end_turn", from: start)
            // Without what the other session does.
            func tree() -> [String] { session.tree(from: start).filter { !$0.hasPrefix("?: ") } }
            let end = [
                "Worker: idle error", "root: mirror Worker idle error", "root: close Worker",
                "root: tool \(session.played.rowID(of: agent)) failed", "root: idle end_turn",
            ]
            #expect(tree() == end)
            let state = try #require(session.updates("state_update", of: child).last)
            #expect((state["error"] as? [String: Any])?["message"] as? String == "Interrupted.")
            #expect(session.rowEnd(of: agent) == "failed: Interrupted.")

            // The next one has nothing to add.
            await session.bridge.ensureSubAgentObserver(
                sessionID: session.sessionID,
                epoch: await session.bridge.sessionEpochForTesting(sessionID: session.sessionID)
            )
            await session.settle()
            #expect(tree() == end)
        }
    }

    // MARK: - Messages

    /// What an agent writes to the coordinator or to the operator is a message
    /// of the root session, from its own; what the agents write to each other
    /// shows where it is read.
    @Test
    func aMessageIsReadInTheSessionThatReceivesIt() async throws {
        try await Session.run { session in
            _ = try await session.bridge.sessionRunner.taskOrchestrator.createTasks(
                sessionID: session.sessionID, tasks: ["a", "b"].map { TaskDefinition(id: $0, title: $0) }
            )
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let first = try await session.played.startAgent("First", taskID: "a")
            let second = try await session.played.startAgent("Second", taskID: "b")
            turn.finish("Done")
            await handler.value
            let (firstID, secondID) = (session.childID(of: first), session.childID(of: second))
            let start = session.transport.messageCount
            let message = Session.toolCall("message", "agent.message")
            for destination in [AgentSharedChat.Destination.coordinator, .operator, .peers, .direct([second.agentID ?? ""])] {
                try await session.played.send("To \(destination)", from: first.agentID, to: destination)
                await first.run(message, result: Session.toolResult)
            }
            let received = session.updates("session_message")
            #expect(received.count == 2)
            for update in received {
                #expect(update["senderSessionId"] as? String == firstID)
                #expect(update["recipientSessionId"] as? String == session.sessionID)
            }
            #expect(session.messages(to: second).count == 3, "its assignment and two messages")
            let toSecond = session.updates("session_message", of: secondID).dropFirst()
            #expect(toSecond.allSatisfy { $0["senderSessionId"] as? String == firstID })
            #expect(session.messages(to: first).count == 1)
            #expect(session.chunksOfTheRoot.isEmpty)
            let announcement = try #require(session.updates("subagent_update").first)
            #expect(announcement["description"] as? String == "Developer — a", "and what it works on")

            // The coordinator writes to everybody.
            try await session.played.send("To all", to: .all)
            await first.run(message, result: Session.toolResult)
            for agent in [first, second] {
                let update = session.updates("session_message", of: session.childID(of: agent)).last
                #expect(update?["senderSessionId"] as? String == session.sessionID)
                #expect(session.messages(to: agent).last?.hasSuffix("To all") == true)
            }
            // The operator reads it as a message of the session's agent, as ever.
            #expect(session.chunksOfTheRoot.count == 1)
            #expect(!session.trace(from: start).contains { $0.hasPrefix("idle error") })
        }
    }

    /// A message wakes the agent while no prompt runs: it is read before the
    /// turn it starts, and the answer reaches the root without a prompt too.
    @Test
    func aMessageThatWakesAnAgentComesBeforeItsTurn() async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            await session.finish(agent)
            let child = session.childID(of: agent)
            let start = session.transport.messageCount
            try await session.prompt("@worker How many?", id: 3).value
            let woken = try await session.played.nextAgentTurn()
            woken.finish("Three.")
            await session.waitForChild(child, from: start, line: "idle end_turn")
            let trace = session.trace(of: child, from: start)
            #expect(trace.count == 3)
            #expect(trace[0].hasSuffix("How many?"))
            #expect(trace.suffix(2) == ["running", "idle end_turn"])
            await session.transport.wait { !session.updates("session_message").isEmpty }
            let answer = try #require(session.updates("session_message").last)
            #expect(answer["senderSessionId"] as? String == child)
            #expect(((answer["content"] as? [[String: Any]])?.first?["text"] as? String)?.hasSuffix("Three.") == true)
        }
    }

    // MARK: - Telegram

    /// While the linked chat drives the session it gets the tool calls of the
    /// agents, as it does those of the main agent. The child goes on without
    /// them, and its turns stay whole.
    @Test
    func anAgentIsFollowedWhileTelegramDrivesTheSession() async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            let child = session.childID(of: agent)
            await agent.emit(.toolCallStarted(Session.toolCall("before")))
            let telegram = try await ACPV2SessionActivityTests.TelegramTurns(session)
            let task = telegram.start("From the chat")
            let turn = try await session.played.nextRootTurn()
            let start = session.transport.messageCount
            await agent.emit(.toolCallCompleted(Session.toolCall("before"), Session.toolResult))
            await agent.run(Self.edit, result: Session.toolResult)
            await agent.emit(.content("Built"))
            agent.finish("Built")
            await session.waitForChild(child, from: start, line: "idle end_turn")
            #expect(session.trace(of: child, from: start) == ["text Built", "tool before cancelled", "idle end_turn"])
            turn.finish("Done")
            await task.value
        }
    }

    // MARK: - Version 1

    /// A connection that goes back to v1 follows no agent.
    @Test
    func onlyAV2ConnectionFollowsTheAgents() async throws {
        let bridge = ZenCODEACPBridge(
            configuration: try AgentConfiguration(
                hostedModelID: "test-model",
                availableModels: [
                    AgentSettingsModelManifest(id: "test-model", kind: .remoteAPI, modelID: "local/test-model"),
                ],
                runMode: .acp,
                workingDirectory: FileManager.default.temporaryDirectory
            ),
            writer: ACPWriter(sink: ACPWireRecordingTransport().sink)
        )
        for version in [2, 1, 2] {
            await bridge.handleLine("""
            {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":\(version),\
            "capabilities":{},"info":{"name":"client","version":"1"}}}
            """)
            #expect(await bridge.exposesChildSessions == (version == 2))
            #expect(await (bridge.sessionRunner.subAgentStreamEventHandler != nil) == (version == 2))
        }
        await bridge.shutdown()
    }

    /// A v1 client hears of no child session, and the runtime streams nothing.
    @Test
    func aV1ConnectionHasNoChildSession() async throws {
        try await ACPSubAgentTestSession.run { played in
            let (turn, request) = try await played.startPrompt()
            let agent = try await played.startAgent("Worker")
            await agent.emit(.content("Text"))
            await agent.run(Self.edit, result: Session.toolResult)
            turn.finish("Done")
            await request.value
            agent.finish("Built")
            _ = try await played.finalRow(of: agent)

            #expect(await played.bridge.exposesChildSessions == false)
            #expect(await played.bridge.sessionRunner.subAgentStreamEventHandler == nil)
            let sessionIDs = Set(played.transport.decodedMessages.compactMap { message in
                (message["params"] as? [String: Any])?["sessionId"] as? String
            })
            #expect(sessionIDs == [played.sessionID])
            let kinds = Set(played.transport.sessionUpdates().compactMap { $0["sessionUpdate"] as? String })
            #expect(kinds.isDisjoint(with: ["subagent_update", "session_message", "state_update"]))
            #expect(!played.transport.sessionUpdates().contains { update in
                (update["content"] as? [[String: Any]] ?? []).contains { $0["type"] as? String == "session" }
            })
        }
    }
}

private extension ACPV2PromptTestSession {
    /// The texts the session's own agent wrote.
    var chunksOfTheRoot: [String] { played.messages() }

    func replaceBackend() async throws { try await played.replaceBackend() }
}
