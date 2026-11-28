//
//  ACPPromptPresenterTests.swift
//  ZenCODE
//
//  The presenters of an ACP session: the prompt's own (``ACPPromptPresenter``),
//  which writes the model's tool calls, hands the delegated agents' events and
//  the shared-chat reads to the bridge, and writes the `/goal` workflow
//  notices; and the silent one of the session (``ACPSilentPresenter``), which
//  presents the same delegated events and notices while no prompt does.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
import ZenCODERuntime

@Suite
struct ACPPromptPresenterTests {
    private static let workspace = URL(fileURLWithPath: "/tmp/workspace", isDirectory: true)

    private static func presenter(
        sessionID: String = "presenter-session",
        wire: ACPPresentationWire,
        presentDelegatedToolEvent: @escaping @Sendable (DirectSubAgentToolEvent) async -> Void = { _ in },
        presentSharedChatMessages: @escaping @Sendable () async -> Void = {}
    ) -> ACPPromptPresenter {
        ACPPromptPresenter(
            sessionID: sessionID,
            workspaceURL: workspace,
            writer: ACPWriter(sink: wire.sink),
            updatePipeline: nil,
            ensureTasklessObserver: {},
            presentDelegatedToolEvent: presentDelegatedToolEvent,
            presentSharedChatMessages: presentSharedChatMessages
        )
    }

    private static func delegatedEvent(_ lifecycle: DirectSubAgentToolEvent.Lifecycle) -> DirectSubAgentToolEvent {
        DirectSubAgentToolEvent(
            agentID: "worker-1", agentName: "Worker",
            toolCall: DirectAgentToolCall(
                id: "call-1", name: "local.exec",
                argumentsObject: ["command": "swift build"],
                argumentsJSON: #"{"command":"swift build"}"#
            ),
            lifecycle: lifecycle, rootSessionID: "presenter-session"
        )
    }

    private static let writeCall = DirectAgentToolCall(
        id: "call-late",
        name: "local.write",
        argumentsObject: ["path": "Late.swift", "content": "let late = true\n"],
        argumentsJSON: #"{"path":"Late.swift","content":"let late = true\n"}"#
    )

    private static let writeResult = DirectAgentToolResult(
        output: "Updated", summary: "Updated", fileChanges: [], elapsed: nil
    )

    private static func lifecycleName(_ lifecycle: DirectSubAgentToolEvent.Lifecycle) -> String {
        switch lifecycle {
        case .started: "started"
        case .completed: "completed"
        }
    }

    // MARK: - Delegated agents

    /// The prompt's presenter hands the delegated events to the bridge, which
    /// writes them (``ZenCODEACPBridge/presentDelegatedToolEvent(_:sessionID:)``):
    /// it writes nothing itself, a start included.
    @Test
    func thePromptPresenterHandsDelegatedEventsToTheBridgeAndWritesNothingItself() async {
        let wire = ACPPresentationWire()
        let handed = ACPPresentationBox<[String]>([])
        let presenter = Self.presenter(wire: wire, presentDelegatedToolEvent: { event in
            let name = Self.lifecycleName(event.lifecycle)
            handed.set(handed.get() + ["\(event.agentID):\(event.toolCall.id):\(name)"])
        })

        await presenter.presentSubAgentToolEvent(Self.delegatedEvent(.started))
        await presenter.presentSubAgentToolEvent(Self.delegatedEvent(.completed(
            DirectAgentToolResult(output: "ok", summary: "ok")
        )))

        #expect(wire.updates().isEmpty)
        #expect(handed.get() == ["worker-1:call-1:started", "worker-1:call-1:completed"])
    }

    /// The silent presenter of the session hands the same events to the
    /// bridge, and does nothing when it was given no bridge.
    @Test
    func theSilentPresenterHandsDelegatedEventsToTheBridge() async {
        let handed = ACPPresentationBox<[String]>([])
        let presenter = ACPSilentPresenter(
            presentDelegatedToolEvent: { event in
                handed.set(handed.get() + [Self.lifecycleName(event.lifecycle)])
            },
            presentSessionUpdate: nil
        )

        await presenter.presentSubAgentToolEvent(Self.delegatedEvent(.started))
        await presenter.presentSubAgentToolEvent(Self.delegatedEvent(.completed(
            DirectAgentToolResult(output: "ok", summary: "ok")
        )))
        #expect(handed.get() == ["started", "completed"])

        let detached = ACPSilentPresenter(presentDelegatedToolEvent: nil, presentSessionUpdate: nil)
        await detached.presentSubAgentToolEvent(Self.delegatedEvent(.started))
        await detached.presentWorkflowNotice(.openWithoutQuestion(graphID: "g", pendingTaskCount: 1))
    }

    // MARK: - The model's tool calls

    /// A completion of a call the client never saw — the turn was cancelled
    /// before it was shown — writes the creation first: an update the client
    /// cannot relate to a call is one it cannot render.
    @Test
    func aCompletionOfAToolCallTheClientNeverSawWritesItsCreationFirst() async throws {
        let wire = ACPPresentationWire()
        let presenter = Self.presenter(sessionID: "late-tool-session", wire: wire)

        await presenter.presentToolCallCompleted(Self.writeCall, result: Self.writeResult)

        let updates = wire.updates()
        #expect(updates.compactMap { $0.objectValue?["sessionUpdate"]?.acpStringValue }
            == ["tool_call", "tool_call_update"])
        #expect(updates.allSatisfy { $0.objectValue?["toolCallId"]?.acpStringValue == "call-late" })

        // The creation names the tool and lists its arguments, and the
        // completion lists them again before the result.
        let creation = try #require(updates.first?.objectValue)
        #expect(creation["title"] == .string("local.write Late.swift"))
        let arguments = JSONValue.object(["type": .string("content"), "content": .object([
            "type": .string("text"),
            "text": .string("Tool: local.write\nArguments:\n  content: let late = true… (2 lines, 16 characters)\n  path: Late.swift"),
        ])])
        #expect(creation["content"] == .array([arguments]))
        let completion = try #require(updates.last?.objectValue)
        #expect(completion["title"] == nil)
        #expect(completion["content"]?.arrayValue?.first == arguments)

        // A completion of a call the client already saw adds only the update
        // after its creation.
        let shown = ACPPresentationWire()
        let shownPresenter = Self.presenter(sessionID: "shown-tool-session", wire: shown)
        await shownPresenter.presentToolCallStarted(Self.writeCall)
        await shownPresenter.presentToolCallCompleted(Self.writeCall, result: Self.writeResult)
        #expect(shown.updates().compactMap { $0.objectValue?["sessionUpdate"]?.acpStringValue }
            == ["tool_call", "tool_call_update"])
    }

    /// A completed tool of the session's agent may have sent a live
    /// shared-chat message, or waited for one: the room is read after it, not
    /// after a start.
    @Test
    func aToolCallCompletionReadsTheSharedChatAndAStartDoesNot() async {
        let wire = ACPPresentationWire()
        let reads = ACPPresentationBox(0)
        let presenter = Self.presenter(wire: wire, presentSharedChatMessages: {
            reads.set(reads.get() + 1)
        })

        await presenter.presentToolCallStarted(Self.writeCall)
        #expect(reads.get() == 0)
        await presenter.presentToolCallCompleted(Self.writeCall, result: Self.writeResult)
        #expect(reads.get() == 1)
        await presenter.presentToolCallCompleted(Self.writeCall, result: Self.writeResult)
        #expect(reads.get() == 2)
    }

    // MARK: - Workflow notices

    private static let notices: [ChatWorkflowNotice] = [
        .awaitingReply(graphID: "g-awaiting", pendingTaskCount: 2),
        .blocked(graphID: "g-blocked", message: "Waiting for the key."),
        .openWithoutQuestion(graphID: "g-open", pendingTaskCount: 1),
        .recoverableFailure(graphID: "g-failed", pendingTaskCount: 3),
    ]

    /// The `/goal` workflow notice, as a message of its own: the text the
    /// terminal writes after two line feeds, so a client that appends it to the
    /// text before it still starts a paragraph.
    @Test(arguments: Self.notices)
    func thePromptPresenterWritesAWorkflowNoticeAsAMessageOfItsOwn(notice: ChatWorkflowNotice) async throws {
        let wire = ACPPresentationWire()
        let presenter = Self.presenter(sessionID: "notice-session", wire: wire)

        await presenter.presentWorkflowNotice(notice)

        let sent = wire.messages.compactMap { $0.objectValue?["params"]?.objectValue }
        #expect(sent.count == 1)
        #expect(sent.first?["sessionId"] == .string("notice-session"))
        let update = try #require(sent.first?["update"]?.objectValue)
        #expect(update["sessionUpdate"] == .string("agent_message_chunk"))
        let messageID = try #require(update["messageId"]?.acpStringValue)
        #expect(!messageID.isEmpty)
        let text = try #require(update["content"]?.objectValue?["text"]?.acpStringValue)
        #expect(text == "\n\n" + ChatSessionNoticeText.text(for: notice))
        #expect(text.hasPrefix("\n\nWorkflow \""))
    }

    @Test
    func aBlockedWorkflowNoticeNamesTheGraphAndTheBlocker() async throws {
        let wire = ACPPresentationWire()
        let presenter = Self.presenter(wire: wire)

        await presenter.presentWorkflowNotice(.blocked(graphID: "g-blocked", message: "Waiting for the key."))

        #expect(wire.messageTexts() == [
            "\n\nWorkflow \"g-blocked\" is blocked: Waiting for the key.\n"
                + "Your next message resumes this same workflow; use /tasks clear to stop it.\n",
        ])
    }

    /// Every notice is a message of its own: two notices never share an id.
    @Test
    func eachWorkflowNoticeHasItsOwnMessageID() async {
        let wire = ACPPresentationWire()
        let presenter = Self.presenter(wire: wire)

        for notice in Self.notices {
            await presenter.presentWorkflowNotice(notice)
        }

        let ids = wire.messageChunks().compactMap { $0.objectValue?["messageId"]?.acpStringValue }
        #expect(ids.count == Self.notices.count)
        #expect(Set(ids).count == Self.notices.count)
    }

    /// While no prompt presents the session, the silent presenter hands the
    /// same update to the bridge, which writes it to the session.
    @Test(arguments: Self.notices)
    func theSilentPresenterPresentsAWorkflowNoticeAsTheSameUpdate(notice: ChatWorkflowNotice) async throws {
        let updates = ACPPresentationBox<[JSONValue]>([])
        let presenter = ACPSilentPresenter(
            presentDelegatedToolEvent: nil,
            presentSessionUpdate: { update in updates.set(updates.get() + [update]) }
        )

        await presenter.presentWorkflowNotice(notice)

        let update = try #require(updates.get().first?.objectValue)
        #expect(updates.get().count == 1)
        #expect(update["sessionUpdate"] == .string("agent_message_chunk"))
        #expect(update["messageId"]?.acpStringValue?.isEmpty == false)
        #expect(update["content"]?.objectValue?["text"]?.acpStringValue == "\n\n" + ChatSessionNoticeText.text(for: notice))
    }

    @Test
    func theWorkflowNoticeUpdateIsAMessageOfItsOwn() throws {
        let notice = ChatWorkflowNotice.openWithoutQuestion(graphID: "g-open", pendingTaskCount: 1)

        let first = try #require(ZenCODEACPBridge.workflowNoticeUpdate(notice).objectValue)
        let second = try #require(ZenCODEACPBridge.workflowNoticeUpdate(notice).objectValue)

        #expect(first["content"] == second["content"])
        #expect(first["messageId"] != second["messageId"])
    }
}
