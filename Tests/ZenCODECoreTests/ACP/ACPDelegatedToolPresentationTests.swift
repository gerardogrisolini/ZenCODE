//
//  ACPDelegatedToolPresentationTests.swift
//  ZenCODE
//
//  The delegated agents' tool calls on the ACP wire. ACP has no sub-agent
//  contract, so the session that owns an agent presents the agent's work as
//  tool calls of its own, inside a prompt and outside one: the commentary the
//  agent wrote before a call as a message after the agent's name, the call's
//  `tool_call` (`acp:tool:<agent>:<call>`, titled `[agent <name>] <tool>
//  <target>`, the tool and its arguments as content), and its completing
//  `tool_call_update` (arguments, result, the tool that changed each file,
//  diffs). A completion for a call the client never received writes its
//  `tool_call` first, and a repeated completion writes nothing.
//
//  A call that asks the operator's consent keeps its permission on the root
//  session and refers to the call the agent's `started` event announced: the
//  request does not announce it again. Without that event (another channel
//  drove the slot) the request announces the call itself. Either way the call
//  always reaches a final state: `failed` when the operator refuses or
//  dismisses the request, `in_progress` and then the ordinary completion when
//  the operator allows it, inside a prompt, outside one, and after its
//  cancellation.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct ACPDelegatedToolPresentationTests {
    private typealias Harness = ACPPresentationHarness

    private static func withHarness(
        _ body: (Harness) async throws -> Void
    ) async throws {
        try await ACPPresentationFixture.withHarness(body)
    }

    // MARK: - Calls and events

    private static let execCall = presentedToolCall(
        id: "call-1", name: "local.exec",
        argumentsObject: ["command": "swift build"],
        argumentsJSON: #"{"command":"swift build"}"#
    )

    private static let writeCall = presentedToolCall(
        id: "call-1", name: "local.write",
        argumentsObject: ["path": "Delegated.swift", "content": "let value = 2\n"],
        argumentsJSON: #"{"path":"Delegated.swift","content":"let value = 2\n"}"#
    )

    private static func started(
        _ sessionID: String,
        call: DirectAgentToolCall = execCall,
        agentID: String = "worker-1",
        agentName: String = "Worker",
        commentary: String? = nil
    ) -> DirectSubAgentToolEvent {
        DirectSubAgentToolEvent(
            agentID: agentID, agentName: agentName, toolCall: call,
            lifecycle: .started, rootSessionID: sessionID, commentary: commentary
        )
    }

    private static func completed(
        _ sessionID: String,
        call: DirectAgentToolCall = execCall,
        agentID: String = "worker-1",
        agentName: String = "Worker",
        status: DirectAgentToolResult.Status = .completed,
        output: String = "Build complete!",
        fileChanges: [OperationFileChange] = []
    ) -> DirectSubAgentToolEvent {
        DirectSubAgentToolEvent(
            agentID: agentID, agentName: agentName, toolCall: call,
            lifecycle: .completed(DirectAgentToolResult(
                output: output, summary: output, status: status,
                fileChanges: fileChanges, elapsed: .milliseconds(1_250)
            )),
            rootSessionID: sessionID
        )
    }

    private static func textBlock(_ text: String) -> JSONValue {
        .object(["type": .string("content"), "content": .object([
            "type": .string("text"), "text": .string(text),
        ])])
    }

    /// A delegated agent's events, in the prompt (a script of the turn
    /// delivers them) or outside it (a first prompt installed the routing of
    /// the events, and the agent keeps working after it).
    private static func deliver(
        _ events: [DirectSubAgentToolEvent],
        insidePrompt: Bool,
        in harness: Harness
    ) async throws {
        if insidePrompt {
            await harness.backend.setScript { turn in
                for event in events {
                    await turn.handler?(event)
                }
            }
            try await harness.prompt()
        } else {
            try await harness.prompt("start")
            await harness.backend.setScript(nil)
            for event in events {
                await harness.backend.emit(event)
            }
        }
    }

    // MARK: - Presentation

    /// Inside a prompt and outside one: the commentary as a message of its
    /// own, the `tool_call` the client renders, and the completion with the
    /// arguments, the result, the tool that changed the file, and its diff.
    @Test(arguments: [true, false])
    func delegatedToolCallsArePresentedWithTheirCommentaryAndFileChanges(insidePrompt: Bool) async throws {
        try await Self.withHarness { harness in
            let write = Self.writeCall
            let change = OperationFileChange(path: "Delegated.swift", oldText: nil, newText: "let value = 2\n")
            try await Self.deliver([
                Self.started(harness.sessionID, call: write, commentary: "I add the file."),
                Self.completed(harness.sessionID, call: write, output: "Updated", fileChanges: [change]),
            ], insidePrompt: insidePrompt, in: harness)

            // The commentary, the call, and its completion, in this order.
            let presented = harness.output.updates().filter {
                $0.objectValue?["toolCallId"]?.acpStringValue?.hasPrefix("acp:tool:") == true
                    || $0.objectValue?["content"]?.objectValue?["text"]?.acpStringValue?.contains("**[agent") == true
            }
            #expect(presented.compactMap { $0.objectValue?["sessionUpdate"]?.acpStringValue }
                == ["agent_message_chunk", "tool_call", "tool_call_update"])
            let commentary = try #require(presented[0].objectValue)
            let announcement = try #require(presented[1].objectValue)
            let completion = try #require(presented[2].objectValue)

            #expect(commentary["content"]?.objectValue?["text"] == .string("\n\n**[agent Worker]** I add the file.\n"))
            let commentaryID = try #require(commentary["messageId"]?.acpStringValue)
            #expect(!commentaryID.isEmpty)

            let arguments = Self.textBlock("""
            Tool: local.write
            Agent: Worker
            Arguments:
              content: let value = 2… (2 lines, 14 characters)
              path: Delegated.swift
            """)
            #expect(announcement["toolCallId"] == .string("acp:tool:worker-1:call-1"))
            #expect(announcement["title"] == .string("[agent Worker] local.write Delegated.swift"))
            #expect(announcement["name"] == .string("local.write"))
            #expect(announcement["kind"] == .string("edit"))
            #expect(announcement["status"] == .string("pending"))
            #expect(announcement["rawInput"] == .object([
                "path": .string("Delegated.swift"),
                "content": .string("let value = 2\n"),
            ]))
            #expect(announcement["content"] == .array([arguments]))
            #expect(announcement["_meta"] == nil)
            let location = try #require(announcement["locations"]?.arrayValue?.first?.objectValue?["path"]?.acpStringValue)
            #expect(location.hasSuffix("/Delegated.swift"))

            #expect(completion["toolCallId"] == announcement["toolCallId"])
            #expect(completion["status"] == .string("completed"))
            #expect(completion["title"] == nil)
            #expect(completion["rawInput"] == nil)
            #expect(completion["rawOutput"] == nil)
            #expect(completion["_meta"] == nil)
            let content = try #require(completion["content"]?.arrayValue)
            #expect(content.count == 4)
            #expect(content[0] == arguments)
            #expect(content[1] == Self.textBlock("Updated"))
            #expect(content[2] == Self.textBlock("""
            Files changed by local.write (agent Worker):
            - added Delegated.swift (+1 -0)
            """))
            let diff = try #require(content[3].objectValue)
            #expect(diff["type"] == .string("diff"))
            #expect(diff["path"]?.acpStringValue?.hasSuffix("/Delegated.swift") == true)
            #expect(diff["oldText"] == .null)
            #expect(diff["newText"] == .string("let value = 2\n"))

            // The agent's commentary is a message of its own: the model's text
            // of the prompt has another id.
            let rootText = try #require(harness.output.messageChunks().first {
                $0.objectValue?["content"]?.objectValue?["text"] == .string("root text")
            })
            #expect(rootText.objectValue?["messageId"]?.acpStringValue != commentaryID)
        }
    }

    /// A call without commentary (or with a blank one) writes no message.
    @Test
    func aDelegatedCallWithoutCommentaryWritesNoMessage() async throws {
        try await Self.withHarness { harness in
            let second = presentedToolCall(
                id: "call-2", name: "local.pwd", argumentsObject: [:], argumentsJSON: "{}"
            )
            try await Self.deliver([
                Self.started(harness.sessionID),
                Self.started(harness.sessionID, call: second, commentary: " \n\t "),
            ], insidePrompt: false, in: harness)

            #expect(harness.output.delegatedWire() == ["tool_call", "tool_call"])
            #expect(harness.output.messageTexts() == ["root text"])
        }
    }

    /// The commentary is trimmed, and it comes before the call it precedes.
    @Test
    func theCommentaryComesBeforeTheCallItPrecedes() async throws {
        try await Self.withHarness { harness in
            try await Self.deliver([
                Self.started(harness.sessionID, commentary: "\n  Build first.  \n"),
            ], insidePrompt: false, in: harness)

            let timeline = harness.output.timeline()
            let message = try #require(timeline.firstIndex(of: "message:\n\n**[agent Worker]** Build first.\n"))
            let call = try #require(timeline.firstIndex(of: "tool_call:acp:tool:worker-1:call-1"))
            #expect(message + 1 == call)
        }
    }

    /// An agent without a name is named by its id, in the title, in the
    /// content, and in its commentary.
    @Test(arguments: ["", "  "])
    func anAgentWithoutANameIsNamedByItsID(name: String) async throws {
        try await Self.withHarness { harness in
            try await Self.deliver([
                Self.started(harness.sessionID, agentName: name, commentary: "Go."),
                Self.completed(harness.sessionID, agentName: name),
            ], insidePrompt: false, in: harness)

            let delegated = harness.output.delegatedUpdates()
            let announcement = try #require(delegated.first?.objectValue)
            #expect(announcement["title"] == .string("[agent worker-1] local.exec swift build"))
            let arguments = Self.textBlock("Tool: local.exec\nAgent: worker-1\nArguments:\n  command: swift build")
            #expect(announcement["content"] == .array([arguments]))
            #expect(delegated.last?.objectValue?["content"]?.arrayValue?.first == arguments)
            #expect(harness.output.messageTexts().contains("\n\n**[agent worker-1]** Go.\n"))
        }
    }

    /// The id of a call belongs to its agent: two agents may use the same
    /// call id, and each call is presented.
    @Test
    func theSameCallIDOfTwoAgentsIsTwoCalls() async throws {
        try await Self.withHarness { harness in
            try await Self.deliver([
                Self.started(harness.sessionID, agentID: "worker-1", agentName: "Worker"),
                Self.started(harness.sessionID, agentID: "worker-2", agentName: "Reviewer"),
                Self.completed(harness.sessionID, agentID: "worker-2", agentName: "Reviewer"),
                Self.completed(harness.sessionID, agentID: "worker-1", agentName: "Worker"),
            ], insidePrompt: true, in: harness)

            #expect(harness.output.timeline().filter { $0.contains("acp:tool:") } == [
                "tool_call:acp:tool:worker-1:call-1",
                "tool_call:acp:tool:worker-2:call-1",
                "tool_call_update:acp:tool:worker-2:call-1:completed",
                "tool_call_update:acp:tool:worker-1:call-1:completed",
            ])
            let titles = harness.output.delegatedUpdates().compactMap { $0.objectValue?["title"]?.acpStringValue }
            #expect(titles == [
                "[agent Worker] local.exec swift build",
                "[agent Reviewer] local.exec swift build",
            ])
        }
    }

    /// A failed tool completes its call as `failed`.
    @Test
    func aFailedDelegatedToolCompletesItsCallAsFailed() async throws {
        try await Self.withHarness { harness in
            try await Self.deliver([
                Self.started(harness.sessionID),
                Self.completed(harness.sessionID, status: .failed, output: "error: build failed"),
            ], insidePrompt: true, in: harness)

            #expect(harness.output.delegatedWire() == ["tool_call", "tool_call_update:failed"])
            let completion = try #require(harness.output.delegatedUpdates().last?.objectValue)
            let content = try #require(completion["content"]?.arrayValue)
            #expect(content.last == Self.textBlock("error: build failed"))
        }
    }

    // MARK: - Completion without `started`, and repeated events

    /// A completion for a call the client never received writes the call's
    /// `tool_call` first: an update the client cannot relate to a call is one
    /// it cannot render.
    @Test(arguments: [true, false])
    func aCompletionWithoutStartedWritesItsToolCallFirst(insidePrompt: Bool) async throws {
        try await Self.withHarness { harness in
            try await Self.deliver([Self.completed(harness.sessionID)], insidePrompt: insidePrompt, in: harness)

            #expect(harness.output.delegatedWire() == ["tool_call", "tool_call_update:completed"])
            let delegated = harness.output.delegatedUpdates()
            let announcement = try #require(delegated.first?.objectValue)
            let completion = try #require(delegated.last?.objectValue)
            let arguments = Self.textBlock("Tool: local.exec\nAgent: Worker\nArguments:\n  command: swift build")
            #expect(announcement["toolCallId"] == .string("acp:tool:worker-1:call-1"))
            #expect(announcement["title"] == .string("[agent Worker] local.exec swift build"))
            #expect(announcement["status"] == .string("pending"))
            #expect(announcement["content"] == .array([arguments]))
            #expect(completion["toolCallId"] == announcement["toolCallId"])
            #expect(completion["content"] == .array([arguments, Self.textBlock("Build complete!")]))
        }
    }

    /// The call reaches its final state once: a repeated completion, and a
    /// `started` that arrives after it, write nothing; a repeated `started`
    /// does not announce the call again.
    @Test(arguments: [true, false])
    func repeatedEventsOfADelegatedCallWriteNothingMore(insidePrompt: Bool) async throws {
        try await Self.withHarness { harness in
            try await Self.deliver([
                Self.started(harness.sessionID),
                Self.started(harness.sessionID),
                Self.completed(harness.sessionID),
                Self.completed(harness.sessionID),
                Self.completed(harness.sessionID, status: .failed),
                Self.started(harness.sessionID),
            ], insidePrompt: insidePrompt, in: harness)

            #expect(harness.output.delegatedWire() == ["tool_call", "tool_call_update:completed"])
        }
    }

    // MARK: - Place in the prompt

    /// The delegated call keeps its place among the prompt's own updates: the
    /// text the model wrote before it comes first, as a message that ends
    /// there, and what the model writes afterwards is another message.
    @Test
    func aDelegatedCallKeepsItsPlaceAmongThePromptsOwnUpdates() async throws {
        try await Self.withHarness { harness in
            await harness.backend.setScript { turn in
                await turn.onEvent(.content("before"))
                await turn.handler?(Self.started(turn.sessionID))
                await turn.handler?(Self.completed(turn.sessionID))
            }
            try await harness.prompt()

            let timeline = harness.output.timeline()
            let before = try #require(timeline.firstIndex(of: "message:before"))
            let call = try #require(timeline.firstIndex(of: "tool_call:acp:tool:worker-1:call-1"))
            let completion = try #require(
                timeline.firstIndex(of: "tool_call_update:acp:tool:worker-1:call-1:completed")
            )
            let after = try #require(timeline.firstIndex(of: "message:root text"))
            #expect(before < call)
            #expect(call < completion)
            #expect(completion < after)
            let ids = harness.output.messageChunks().compactMap { $0.objectValue?["messageId"]?.acpStringValue }
            #expect(ids.count == 2)
            #expect(Set(ids).count == 2)
        }
    }

    /// A session that is closed, or that never existed, presents nothing.
    @Test
    func aClosedOrUnknownSessionPresentsNoDelegatedToolEvent() async throws {
        try await Self.withHarness { harness in
            await harness.bridge.presentDelegatedToolEvent(
                Self.started("never-opened", commentary: "Hello."), sessionID: "never-opened"
            )
            try await harness.bridge.close(id: .number(3), params: ["sessionId": harness.sessionID])
            await harness.bridge.presentDelegatedToolEvent(
                Self.started(harness.sessionID, commentary: "Hello."), sessionID: harness.sessionID
            )
            await harness.bridge.presentDelegatedToolEvent(
                Self.completed(harness.sessionID), sessionID: harness.sessionID
            )

            #expect(harness.output.delegatedUpdates().isEmpty)
            #expect(harness.output.messageTexts().isEmpty)
        }
    }

    /// What no prompt produced (the notice of a `/goal` workflow, a delegated
    /// agent's work) is written, in order, to the live session while no prompt
    /// presents it, and to no other session.
    @Test
    func theUpdatesOfASessionOutsideAPromptAreWrittenInOrderToTheLiveSession() async throws {
        try await Self.withHarness { harness in
            let first = ChatWorkflowNotice.openWithoutQuestion(graphID: "g-open", pendingTaskCount: 1)
            let second = ChatWorkflowNotice.recoverableFailure(graphID: "g-failed", pendingTaskCount: 2)

            await harness.bridge.writeSessionPresentation(
                [ZenCODEACPBridge.workflowNoticeUpdate(first), ZenCODEACPBridge.workflowNoticeUpdate(second)],
                sessionID: harness.sessionID
            )

            #expect(harness.output.messageTexts() == [
                "\n\n" + ChatSessionNoticeText.text(for: first),
                "\n\n" + ChatSessionNoticeText.text(for: second),
            ])
            let sessionIDs = harness.output.messages.compactMap {
                $0.objectValue?["params"]?.objectValue?["sessionId"]?.acpStringValue
            }
            #expect(sessionIDs.suffix(2) == [harness.sessionID, harness.sessionID])

            let written = harness.output.messages.count
            await harness.bridge.writeSessionPresentation(
                [ZenCODEACPBridge.workflowNoticeUpdate(first)], sessionID: "never-opened"
            )
            await harness.bridge.writeSessionPresentation([], sessionID: harness.sessionID)
            #expect(harness.output.messages.count == written)
        }
    }

    // MARK: - With consent

    /// A delegated shell request of the agent `worker-1`, named `Worker` by
    /// the runner, for the call `call-1` of the session `sessionID`.
    private static func shellRequest(sessionID: String, cwd: String) -> AgentToolAuthorizationRequest {
        AgentToolAuthorizationRequest(
            sessionID: "worker-private-session",
            toolCallID: "call-1",
            toolName: "local.exec",
            title: "Run swift",
            kind: "execute",
            command: "swift build --product delegated-\(UUID().uuidString)",
            workingDirectory: cwd,
            delegatedIdentity: .init(agentID: "worker-1", rootSessionID: sessionID)
        ).namingDelegatedAgent("Worker")
    }

    /// Inside a prompt, with the `tool_call` the agent's `started` event wrote:
    /// the permission does not announce the call again, the allowed call goes
    /// `in_progress`, and its completion closes it with the ordinary
    /// completing update. A repeated completion writes nothing.
    @Test func anAllowedPermissionOfAnAnnouncedCallDoesNotAnnounceItAgain() async throws {
        try await Self.withHarness { harness in
            let request = Self.shellRequest(sessionID: harness.sessionID, cwd: harness.cwd)
            let approved = ACPPresentationBox<Bool?>(nil)
            let bridge = harness.bridge
            let output = harness.output
            await harness.backend.setScript { turn in
                await turn.handler?(Self.started(turn.sessionID))
                let authorization = Task { await bridge.permissionBroker.authorize(request) }
                guard let permission = await output.permissionRequest(),
                      let answer = try? ACPPresentationWire.answer(permission, optionID: "allow_once") else {
                    Issue.record("No permission request was written.")
                    authorization.cancel()
                    return
                }
                await bridge.permissionBroker.handleResponse(answer)
                approved.set(await authorization.value)
                await turn.handler?(Self.completed(turn.sessionID))
                await turn.handler?(Self.completed(turn.sessionID))
            }
            try await harness.prompt("build")

            #expect(approved.get() == true)
            #expect(output.delegatedWire() == [
                "tool_call", "session/request_permission",
                "tool_call_update:in_progress", "tool_call_update:completed",
            ])

            // The call is the one the event announced: titled after the agent
            // and the call's own arguments, with the arguments as content.
            let delegated = output.delegatedUpdates()
            let announcement = try #require(delegated.first?.objectValue)
            #expect(announcement["toolCallId"] == .string("acp:tool:worker-1:call-1"))
            #expect(announcement["title"] == .string("[agent Worker] local.exec swift build"))
            #expect(announcement["kind"] == .string("execute"))
            #expect(announcement["status"] == .string("pending"))
            #expect(announcement["rawInput"] == .object(["command": .string("swift build")]))
            #expect(announcement["content"] == .array([
                Self.textBlock("Tool: local.exec\nAgent: Worker\nArguments:\n  command: swift build"),
            ]))

            // The permission refers to that call, on the root session, and
            // names the agent in its title and in its content.
            let permission = try #require(await output.permissionRequest()?.objectValue?["params"]?.objectValue)
            #expect(permission["sessionId"] == .string(harness.sessionID))
            let toolCall = try #require(permission["toolCall"]?.objectValue)
            #expect(toolCall["toolCallId"] == announcement["toolCallId"])
            #expect(toolCall["title"] == .string("[agent Worker] local.exec \(request.command)"))
            let text = toolCall["content"]?.arrayValue?.first?.objectValue?["content"]?.objectValue?["text"]?.acpStringValue
            #expect(text?.hasPrefix("Requested by Worker\n\n") == true)

            let completion = try #require(delegated.last?.objectValue)
            #expect(completion["toolCallId"] == .string("acp:tool:worker-1:call-1"))
            #expect(completion["title"] == nil)
            #expect(completion["content"]?.arrayValue?.count == 2)

            // The prompt's own content follows the delegated call.
            let timeline = output.timeline()
            let closed = try #require(timeline.firstIndex(of: "tool_call_update:acp:tool:worker-1:call-1:completed"))
            let rootText = try #require(timeline.firstIndex(of: "message:root text"))
            #expect(closed < rootText)
        }
    }

    /// Outside a prompt (the agent keeps working after the prompt ended), and
    /// without a `started` event before the request, the permission announces
    /// the call itself, and the session's own presenter closes it; a failed
    /// tool closes it as `failed`. The `started` event that arrives
    /// afterwards does not announce the call again.
    @Test func aPermissionWithoutAStartedEventAnnouncesItsCallAndTheCompletionClosesIt() async throws {
        try await Self.withHarness { harness in
            // A first prompt installs the routing of the delegated events.
            try await harness.prompt("start")
            let request = Self.shellRequest(sessionID: harness.sessionID, cwd: harness.cwd)
            let broker = await harness.bridge.permissionBroker
            let authorization = Task { await broker.authorize(request) }
            let permission = try #require(await harness.output.permissionRequest())
            #expect(harness.output.delegatedWire() == ["tool_call", "session/request_permission"])

            // The announcement carries the permission's id, title, kind, and
            // `rawInput`, and no content yet, as a call starts.
            let announcement = try #require(harness.output.delegatedUpdates().first?.objectValue)
            #expect(announcement["toolCallId"] == .string("acp:tool:worker-1:call-1"))
            #expect(announcement["title"] == .string("[agent Worker] local.exec \(request.command)"))
            #expect(announcement["name"] == .string("local.exec"))
            #expect(announcement["kind"] == .string("execute"))
            #expect(announcement["status"] == .string("pending"))
            #expect(announcement["content"] == .array([]))
            #expect(announcement["rawInput"] == .object([
                "command": .string(request.command),
                "workingDirectory": .string(harness.cwd),
                "description": .string("Run shell command in \(harness.cwd)"),
            ]))
            #expect(announcement["_meta"] == nil)
            let toolCall = try #require(permission.objectValue?["params"]?.objectValue?["toolCall"]?.objectValue)
            #expect(toolCall["toolCallId"] == announcement["toolCallId"])
            #expect(toolCall["title"] == announcement["title"])

            await broker.handleResponse(try ACPPresentationWire.answer(permission, optionID: "allow_once"))
            #expect(await authorization.value == true)
            #expect(harness.output.delegatedWire().last == "tool_call_update:in_progress")

            await harness.backend.emit(Self.started(harness.sessionID))
            await harness.backend.emit(Self.completed(harness.sessionID, status: .failed))
            await harness.backend.emit(Self.completed(harness.sessionID))
            #expect(harness.output.delegatedWire() == [
                "tool_call", "session/request_permission",
                "tool_call_update:in_progress", "tool_call_update:failed",
            ])
        }
    }

    /// A refusal, and a dismissal, end the announced call as `failed` right
    /// away, whether the agent's `started` event or the request announced it;
    /// the completion of the refused tool writes nothing more.
    @Test(arguments: ["reject_once", nil] as [String?], [true, false])
    func aRefusedOrDismissedDelegatedPermissionFailsItsCall(optionID: String?, startedFirst: Bool) async throws {
        try await Self.withHarness { harness in
            try await harness.prompt("start")
            if startedFirst {
                await harness.backend.emit(Self.started(harness.sessionID))
            }
            let request = Self.shellRequest(sessionID: harness.sessionID, cwd: harness.cwd)
            let broker = await harness.bridge.permissionBroker
            let authorization = Task { await broker.authorize(request) }
            let permission = try #require(await harness.output.permissionRequest())
            await broker.handleResponse(try ACPPresentationWire.answer(permission, optionID: optionID))
            #expect(await authorization.value == false)

            await harness.backend.emit(Self.completed(harness.sessionID, status: .failed))
            await harness.backend.emit(Self.completed(harness.sessionID, status: .failed))
            #expect(harness.output.delegatedWire() == [
                "tool_call", "session/request_permission", "tool_call_update:failed",
            ])
            let announcement = try #require(harness.output.delegatedUpdates().first?.objectValue)
            #expect(announcement["title"] == .string(startedFirst
                ? "[agent Worker] local.exec swift build"
                : "[agent Worker] local.exec \(request.command)"))
        }
    }

    /// A prompt cancelled while the agent's permission waits does not take the
    /// call's final state with it: the call allowed after the cancel is still
    /// closed by its completion, although the cancelled prompt presents
    /// nothing any more.
    @Test(arguments: [true, false])
    func aDelegatedCallAllowedAfterThePromptWasCancelledIsStillClosed(startedFirst: Bool) async throws {
        try await Self.withHarness { harness in
            let request = Self.shellRequest(sessionID: harness.sessionID, cwd: harness.cwd)
            let approved = ACPPresentationBox<Bool?>(nil)
            let cancelled = ACPPresentationBox(false)
            let bridge = harness.bridge
            let output = harness.output
            await harness.backend.setScript { turn in
                if startedFirst {
                    await turn.handler?(Self.started(turn.sessionID))
                }
                let authorization = Task { await bridge.permissionBroker.authorize(request) }
                guard let permission = await output.permissionRequest(),
                      let answer = try? ACPPresentationWire.answer(permission, optionID: "allow_once") else {
                    Issue.record("No permission request was written.")
                    authorization.cancel()
                    return
                }
                do {
                    try await bridge.cancel(id: nil, params: ["sessionId": turn.sessionID])
                    cancelled.set(true)
                } catch {
                    Issue.record("session/cancel failed: \(error)")
                }
                await bridge.permissionBroker.handleResponse(answer)
                approved.set(await authorization.value)
                await turn.handler?(Self.completed(turn.sessionID))
            }
            try await harness.prompt("cancel me")

            #expect(cancelled.get())
            #expect(approved.get() == true)
            #expect(output.delegatedWire() == [
                "tool_call", "session/request_permission",
                "tool_call_update:in_progress", "tool_call_update:completed",
            ])
        }
    }

    /// The call belongs to the incarnation that announced it: once the session
    /// is closed, the answer to its permission writes nothing for it.
    @Test func aClosedSessionReceivesNoUpdateOfItsDelegatedCall() async throws {
        try await Self.withHarness { harness in
            let request = Self.shellRequest(sessionID: harness.sessionID, cwd: harness.cwd)
            let broker = await harness.bridge.permissionBroker
            let authorization = Task { await broker.authorize(request) }
            let permission = try #require(await harness.output.permissionRequest())
            try await harness.bridge.close(id: .number(3), params: ["sessionId": harness.sessionID])
            await broker.handleResponse(try ACPPresentationWire.answer(permission, optionID: "reject_once"))
            #expect(await authorization.value == false)
            #expect(harness.output.delegatedWire() == ["tool_call", "session/request_permission"])
        }
    }
}
