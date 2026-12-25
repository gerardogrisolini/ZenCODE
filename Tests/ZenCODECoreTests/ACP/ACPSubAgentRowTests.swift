//
//  ACPSubAgentRowTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 13/12/26.
//
//  The work of a sub-agent on the ACP wire, over a real sub-agent runtime: one
//  row per execution with its activity, its messages, and its result, inside a
//  prompt and outside one, and a row of its own only for a call that changes
//  files or asks a permission. `ACPSubAgentTestSession.rows()` also checks, at
//  every read, that a row is created once and first, and never written again
//  after its final state.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct ACPSubAgentRowTests {
    private static let read = presentedToolCall(
        id: "call_read", name: "local.read", argumentsObject: ["path": "Sources/App.swift"], argumentsJSON: ""
    )
    private static let edit = presentedToolCall(
        id: "call_edit", name: "local.write",
        argumentsObject: ["path": "App.swift", "content": "let a = 2\n"], argumentsJSON: ""
    )
    private static let build = presentedToolCall(
        id: "call_build", name: "local.exec", argumentsObject: ["command": "swift build"], argumentsJSON: ""
    )
    private static let ok = DirectAgentToolResult(output: "done", summary: "done")

    private static func change(_ session: ACPSubAgentTestSession, output: String = "done") -> DirectAgentToolResult {
        DirectAgentToolResult(output: output, summary: output, fileChanges: [
            OperationFileChange(
                path: session.workspace.appendingPathComponent("App.swift").path,
                oldText: "let a = 1\n",
                newText: "let a = 2\n"
            ),
        ])
    }

    // MARK: - The row

    @Test
    func aRowShowsToolsCommentsAndTheAnswerAndNoMessage() async throws {
        try await ACPSubAgentTestSession.run { session in
            let (root, request) = try await session.startPrompt()
            let worker = try await session.startAgent("Worker")
            await worker.emit(.content("I read the source first."))
            await worker.emit(.toolCallStarted(Self.read))

            var row = try session.row(of: worker)
            #expect(row.title == "Worker")
            #expect(row.kind == "other")
            #expect(row.status == "in_progress")
            #expect(row.texts == ["I read the source first.\n\n- … local.read Sources/App.swift"])

            await worker.emit(.toolCallCompleted(Self.read, Self.ok))
            await worker.run(Self.build, result: DirectAgentToolResult(
                output: "exit_code: 1\nstderr:\nboom", summary: "exit_code: 1"
            ))
            row = try session.row(of: worker)
            #expect(row.texts == ["""
            I read the source first.

            - ✓ local.read Sources/App.swift
            - ✗ local.exec swift build — exit_code: 1
            """])

            await worker.emit(.content("All done."))
            // A provider's response repeats the comments of every round.
            worker.finish("I read the source first.\n\nAll done.")
            row = try await session.finalRow(of: worker)
            #expect(row.status == "completed")
            #expect(row.texts.last == "All done.")
            #expect(row.texts.count == 2)

            root.finish("")
            await request.value
            #expect(session.rows().count == 1)
            #expect(session.messages().isEmpty)
        }
    }

    @Test
    func theTitleNamesTheTaskAndThePlanListsIt() async throws {
        try await ACPSubAgentTestSession.run { session in
            try await session.warmUp()
            _ = try await session.bridge.sessionRunner.taskOrchestrator.createTasks(
                sessionID: session.sessionID,
                tasks: [TaskDefinition(id: "a", title: "Fix the parser")]
            )
            let worker = try await session.startAgent("Worker", taskID: "a")
            await worker.run(Self.read, result: Self.ok)
            #expect(try session.row(of: worker).title == "Worker — Fix the parser")
            worker.finish("Fixed.")
            #expect(try await session.finalRow(of: worker).texts.last == "Fixed.")
            // The attempt has no row of its own.
            #expect(session.rows().count == 1)
        }
    }

    @Test
    func aFailedAndAClosedExecutionEndAsFailed() async throws {
        try await ACPSubAgentTestSession.run { session in
            try await session.warmUp()
            let failing = try await session.startAgent("Failing")
            failing.fail(BatchBackendUnavailable(request: 1))
            let failed = try await session.finalRow(of: failing)
            #expect(failed.status == "failed")
            #expect(failed.texts == ["backend 1 unavailable"])

            // The runtime sends no completion for a call of a closed agent: the
            // call's own row ends with the agent, once.
            let closing = try await session.startAgent("Closing")
            await closing.emit(.toolCallStarted(Self.edit))
            #expect(await session.bridge.sessionRunner.closeSubAgent(id: try #require(closing.agentID)))
            #expect(try await session.finalRow(of: closing).status == "failed")
            let editID = "acp:tool:\(closing.agentID ?? ""):call_edit"
            await session.transport.wait { session.rows()[editID]?.status == "failed" }
            await closing.emit(.toolCallCompleted(Self.edit, Self.change(session)))
            #expect(session.rows()[editID]?.diffPaths == [])
        }
    }

    // MARK: - Rows of their own

    @Test
    func onlyACallThatChangesFilesHasARowOfItsOwn() async throws {
        try await ACPSubAgentTestSession.run { session in
            try await session.warmUp()
            let worker = try await session.startAgent("Worker")
            await worker.run(Self.read, result: Self.ok)
            await worker.emit(.toolCallStarted(Self.edit))

            let editID = "acp:tool:\(worker.agentID ?? ""):call_edit"
            #expect(session.rows()[editID]?.title == "[agent Worker] local.write App.swift")
            #expect(session.rows()[editID]?.kind == "edit")
            #expect(session.rows()[editID]?.status == "pending")
            await worker.emit(.toolCallCompleted(Self.edit, Self.change(session)))
            #expect(session.rows()[editID]?.status == "completed")
            #expect(session.rows()[editID]?.diffPaths.count == 1)

            // A command says nothing before it runs: its row comes with its diffs.
            await worker.emit(.toolCallStarted(Self.build))
            let buildID = "acp:tool:\(worker.agentID ?? ""):call_build"
            #expect(session.rows()[buildID] == nil)
            await worker.emit(.toolCallCompleted(Self.build, Self.change(session)))
            #expect(session.rows()[buildID]?.kind == "execute")
            #expect(session.rows()[buildID]?.diffPaths.count == 1)

            #expect(Set(session.rows().keys) == [session.rowID(of: worker), editID, buildID])
            #expect(try session.row(of: worker).texts == ["""
            - ✓ local.read Sources/App.swift
            - ✓ local.write App.swift
            - ✓ local.exec swift build
            """])
        }
    }

    @Test(arguments: [true, false])
    func aCallThatAsksAPermissionIsAnnouncedAndClosed(isAllowed: Bool) async throws {
        try await ACPSubAgentTestSession.run { session in
            try await session.warmUp()
            let worker = try await session.startAgent("Worker")
            await worker.emit(.toolCallStarted(Self.build))
            let agentID = try #require(worker.agentID)
            let id = "acp:tool:\(agentID):call_build"
            #expect(session.rows()[id] == nil)

            let host = ACPConsentHost(
                writer: await session.bridge.writer,
                presentation: await session.bridge.permissionPresentation()
            )
            let decision = Task { [sessionID = session.sessionID, workspace = session.workspace.path] in
                await host.requestToolConsent(AgentToolAuthorizationRequest(
                    sessionID: "child", toolCallID: "call_build", toolName: "local.exec",
                    title: "Run swift", kind: "execute", command: "swift build", workingDirectory: workspace,
                    delegatedIdentity: .init(agentID: agentID, rootSessionID: sessionID)
                ).namingDelegatedAgent("Worker"))
            }
            func permission() -> [String: Any]? {
                session.transport.decodedMessages.first { $0["method"] as? String == "session/request_permission" }
            }
            await session.transport.wait { permission() != nil }
            // The request finds the call announced.
            #expect(session.rows()[id]?.status == "pending")
            let requestID = try #require(permission()?["id"] as? NSNumber).intValue
            await session.bridge.handleMessage([
                "jsonrpc": "2.0", "id": requestID,
                "result": ["outcome": ["outcome": "selected", "optionId": isAllowed ? "allow_once" : "reject_once"]],
            ])
            #expect(await decision.value == (isAllowed ? .allowOnce : .denyOnce))
            #expect(session.rows()[id]?.status == (isAllowed ? "in_progress" : "failed"))

            await worker.emit(.toolCallCompleted(Self.build, isAllowed ? Self.ok : DirectAgentToolResult(
                output: "Refused by the operator.", summary: "Refused", status: .permissionDenied
            )))
            #expect(session.rows()[id]?.status == (isAllowed ? "completed" : "failed"))
            #expect(try session.row(of: worker).texts == [
                isAllowed ? "- ✓ local.exec swift build" : "- ✗ local.exec swift build — Refused by the operator.",
            ])
        }
    }

    // MARK: - The shared chat

    @Test
    func aSubAgentsMessagesAreMessagesAndTheCoordinatorsGoIntoTheRows() async throws {
        try await ACPSubAgentTestSession.run { session in
            let (root, request) = try await session.startPrompt()
            // Two agents at once need a task graph.
            _ = try await session.bridge.sessionRunner.taskOrchestrator.createTasks(
                sessionID: session.sessionID,
                tasks: [TaskDefinition(id: "a", title: "Parse"), TaskDefinition(id: "b", title: "Review")]
            )
            let worker = try await session.startAgent("Worker", taskID: "a")
            let reviewer = try await session.startAgent("Reviewer", taskID: "b")
            let agentID = try #require(worker.agentID)
            let reviewerID = try #require(reviewer.agentID)
            await worker.run(Self.read, result: Self.ok)

            try await session.send("Look at the lexer.", to: .direct([agentID]))
            await root.run(Self.build, result: Self.ok)
            await session.transport.wait {
                session.rows()[session.rowID(of: worker)]?.texts.first?.contains("Look at the lexer.") == true
            }
            #expect(try session.row(of: worker).texts.first?.contains("→ Worker**\n\nLook at the lexer.") == true)
            #expect(session.messages().isEmpty)

            try await session.send("The parser is broken.", from: agentID, to: .coordinator)
            try await session.send("Please check it.", from: agentID, to: .direct([reviewerID]))
            try await session.send("May I delete it?", from: agentID, to: .operator)
            await root.run(Self.read, result: Self.ok)
            await session.transport.wait { session.messages().count == 3 }
            let messages = session.messages()
            for text in [
                "→ Coordinator**\n\nThe parser is broken.",
                "→ Reviewer**\n\nPlease check it.",
                "→ Operator**\n\nMay I delete it?",
            ] {
                #expect(messages.filter { $0.contains(text) }.count == 1)
                #expect(!session.rows().values.contains { $0.texts.contains { $0.contains(text) } })
            }

            root.finish("")
            await request.value
            #expect(session.messages().count == 3)
        }
    }

    /// The client reads what the coordinator writes to the operator once: as
    /// the message, without the call that sends it. A call that failed sent
    /// nothing, and one for a sub-agent is the ordinary row.
    @Test(arguments: ["operator", "all"])
    func theCallThatWritesToTheOperatorIsOnlyItsMessage(destination: String) async throws {
        func message(_ id: String, _ arguments: [String: Any]) -> DirectAgentToolCall {
            presentedToolCall(id: id, name: "agent.message", argumentsObject: arguments, argumentsJSON: "")
        }
        try await ACPSubAgentTestSession.run { session in
            let (root, request) = try await session.startPrompt()
            func calls(_ id: String) -> [String] {
                session.transport.sessionUpdates()
                    .filter { $0["toolCallId"] as? String == id }
                    .compactMap { $0["sessionUpdate"] as? String }
            }

            let sent = message("sent", ["to": destination, "message": "Do not commit yet."])
            await root.emit(.toolCallStarted(sent))
            try await session.send("Do not commit yet.", to: destination == "all" ? .all : .operator)
            await root.emit(.toolCallCompleted(sent, Self.ok))
            await session.transport.wait { !session.messages().isEmpty }
            #expect(session.messages().count == 1)
            #expect(session.messages().first?.contains("→ Operator**\n\nDo not commit yet.") == true)
            #expect(calls("sent") == [])

            await root.run(
                message("failed", ["to": destination, "message": "Lost."]),
                result: DirectAgentToolResult(output: "Tool error: x", summary: "x", status: .failed)
            )
            #expect(calls("failed") == ["tool_call", "tool_call_update"])
            await root.run(message("direct", ["name": "Worker", "message": "Go on."]), result: Self.ok)
            #expect(calls("direct") == ["tool_call", "tool_call_update"])

            root.finish("")
            await request.value
            #expect(session.messages().count == 1)
        }
    }

    @Test
    func aMessageThatWakesAnAgentOpensTheNextRow() async throws {
        try await ACPSubAgentTestSession.run { session in
            let (root, request) = try await session.startPrompt()
            let worker = try await session.startAgent("Worker")
            let agentID = try #require(worker.agentID)
            worker.finish("First answer.")
            _ = try await session.finalRow(of: worker)

            try await session.send("One more thing.", to: .direct([agentID]))
            let woken = try await session.nextAgentTurn()
            #expect(woken.prompt.contains("One more thing."))
            await root.run(Self.read, result: Self.ok)
            await session.transport.wait {
                session.rows()[session.rowID(of: worker, execution: 2)]?.texts.first?.contains("One more thing.") == true
            }
            #expect(try session.row(of: worker, execution: 2).texts.first?.contains("One more thing.") == true)
            woken.finish("Second answer.")
            #expect(try await session.finalRow(of: worker, execution: 2).texts.last == "Second answer.")
            #expect(try session.row(of: worker).texts == ["First answer."])
            #expect(session.messages().isEmpty)

            // The execution of the sender is over: its message shows all the same.
            try await session.send("I forgot this.", from: agentID, to: .coordinator)
            await root.run(Self.build, result: Self.ok)
            await session.transport.wait { !session.messages().isEmpty }
            #expect(session.messages().count == 1)
            #expect(session.messages().first?.contains("I forgot this.") == true)
            root.finish("")
            await request.value
            #expect(session.messages().count == 1)
        }
    }

    // MARK: - Beyond the prompt

    @Test
    func aRowGoesOnAfterThePromptEndsOrIsCancelled() async throws {
        try await ACPSubAgentTestSession.run { session in
            let (root, request) = try await session.startPrompt()
            let worker = try await session.startAgent("Worker")
            await worker.run(Self.read, result: Self.ok)
            root.finish("Working in the background.")
            await request.value

            await worker.run(Self.build, result: Self.ok)
            #expect(try session.row(of: worker).texts == [
                "- ✓ local.read Sources/App.swift\n- ✓ local.exec swift build",
            ])

            let (_, cancelled) = try await session.startPrompt("Again", id: 101)
            await session.bridge.handleMessage([
                "jsonrpc": "2.0", "method": "session/cancel", "params": ["sessionId": session.sessionID],
            ])
            await worker.emit(.toolCallStarted(Self.edit))
            await cancelled.value
            await worker.emit(.toolCallCompleted(Self.edit, Self.ok))
            worker.finish("Done.")
            let row = try await session.finalRow(of: worker)
            #expect(row.status == "completed")
            #expect(row.texts.first?.hasSuffix("- ✓ local.write App.swift") == true)
            #expect(row.texts.last == "Done.")
        }
    }

    /// Another session of the client with another folder replaces the one
    /// backend, and its sub-agents with it.
    @Test
    func aReplacedBackendInterruptsItsRowsAndTheNextOneIsFollowed() async throws {
        try await ACPSubAgentTestSession.run { session in
            try await session.warmUp()
            let first = try await session.startAgent("First")
            await first.emit(.toolCallStarted(Self.read))

            try await session.replaceBackend()
            let row = try await session.finalRow(of: first)
            #expect(row.status == "failed")
            #expect(row.texts == ["- … local.read Sources/App.swift", "Interrupted."])

            let (root, request) = try await session.startPrompt()
            let second = try await session.startAgent("Second")
            second.finish("Followed.")
            #expect(try await session.finalRow(of: second).texts == ["Followed."])
            root.finish("")
            await request.value
        }
    }

    @Test
    func aRowUpdateDoesNotSplitTheTextOfTheMainAgent() async throws {
        try await ACPSubAgentTestSession.run { session in
            let (root, request) = try await session.startPrompt()
            let worker = try await session.startAgent("Worker")
            await worker.emit(.toolCallStarted(Self.read))
            await root.emit(.content("While it reads, "))
            await worker.emit(.toolCallCompleted(Self.read, Self.ok))
            await root.emit(.content("I go on."))
            root.finish("While it reads, I go on.")
            await request.value

            let updates = session.transport.sessionUpdates()
            let chunks = updates.indices.filter { updates[$0]["sessionUpdate"] as? String == "agent_message_chunk" }
            #expect(session.messages() == ["While it reads, ", "I go on."])
            #expect(Set(chunks.compactMap { updates[$0]["messageId"] as? String }).count == 1)
            let rowUpdates = updates.indices.filter { updates[$0]["sessionUpdate"] as? String == "tool_call_update" }
            #expect(rowUpdates.contains { chunks[0] < $0 && $0 < chunks[1] })
        }
    }

    /// With a buffer the text before a row's update still goes out before it.
    @Test
    func onlyANewRowSplitsTheBufferedText() async {
        let transport = ACPWireRecordingTransport()
        let pipeline = ACPPromptUpdatePipeline(
            sessionID: "s", writer: ACPWriter(sink: transport.sink), buffer: ACPPromptUpdateBuffer()
        )
        for part in ["a", "tool_call_update", "b", "tool_call", "c"] {
            let update: JSONValue = part.count == 1
                ? ZenCODEACPBridge.textChunkJSONUpdate(kind: "agent_message_chunk", text: part)
                : .object(["sessionUpdate": .string(part), "toolCallId": .string("acp:work:w:1")])
            await pipeline.enqueue(.init(kind: .consume(update))).value
        }
        await pipeline.enqueue(.init(kind: .flush)).value

        let updates = transport.sessionUpdates()
        #expect(updates.map { ($0["content"] as? [String: Any])?["text"] as? String ?? $0["sessionUpdate"] as? String }
            == ["a", "tool_call_update", "b", "tool_call", "c"])
        let ids = updates.compactMap { $0["messageId"] as? String }
        #expect(ids.count == 3 && ids[0] == ids[1] && ids[1] != ids[2])
    }

    @Test
    func nothingIsWrittenAfterTheSessionCloses() async throws {
        try await ACPSubAgentTestSession.run { session in
            try await session.warmUp()
            let worker = try await session.startAgent("Worker")
            await worker.emit(.toolCallStarted(Self.edit))
            await session.bridge.handleMessage([
                "jsonrpc": "2.0", "id": 2, "method": "session/close", "params": ["sessionId": session.sessionID],
            ])
            let written = session.transport.messageCount
            await worker.emit(.toolCallCompleted(Self.edit, Self.change(session)))
            await session.bridge.presentDelegatedToolEvent(
                DirectSubAgentToolEvent(
                    agentID: worker.agentID ?? "", agentName: "Worker", toolCall: Self.build, lifecycle: .started
                ),
                sessionID: session.sessionID
            )
            #expect(session.transport.messageCount == written)
        }
    }
}
