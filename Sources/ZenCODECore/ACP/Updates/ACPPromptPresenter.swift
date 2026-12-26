//
//  ACPPromptPresenter.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import Synchronization
import ToolCore
import ZenCODERuntime

/// The tool calls a presenter already wrote to the client, by id.
///
/// ACP relates a `tool_call_update` to the `tool_call` of the same id, so a
/// completion for a call whose creation never reached the client (a call
/// cancelled before it was shown) writes the creation first. The presenter of
/// a prompt shares it with the session while the turn runs
/// (`SessionState.promptPresentedToolCalls`), so a permission request of a call
/// the client already shows carries the consent alone. It also knows which
/// calls reached the client and are not finished, for ACP v2, which reports
/// when the turn waits for the user and gives every call a final status before
/// the turn ends. Only presentation state: nothing of it is persisted.
struct ACPPresentedToolCalls: Sendable {
    private final class Storage: Sendable {
        let ids = Mutex<Set<String>>(Set())
        let unfinished = Mutex<[String]>([])
    }

    private let storage = Storage()

    /// An empty registry: no call reached the client yet.
    init() {}

    /// Registers `id` and tells whether the client had not received its
    /// `tool_call` yet.
    func markPresented(_ id: String) -> Bool {
        storage.ids.withLock { $0.insert(id).inserted }
    }

    /// `true` while the client received the `tool_call` of `id`.
    func contains(_ id: String) -> Bool {
        storage.ids.withLock { $0.contains(id) }
    }

    /// Records that the client received the `tool_call` of `id`, or its
    /// completion.
    func didWrite(_ id: String, isFinished: Bool) {
        storage.unfinished.withLock { unfinished in
            unfinished.removeAll { $0 == id }
            if !isFinished {
                unfinished.append(id)
            }
        }
    }

    /// The calls the client received without their completion, in order.
    var unfinished: [String] {
        storage.unfinished.withLock { $0 }
    }

    /// ``unfinished``, which the caller finishes.
    func takeUnfinished() -> [String] {
        storage.unfinished.withLock { unfinished in
            defer { unfinished.removeAll() }
            return unfinished
        }
    }
}

/// Presents one ACP prompt turn as `session/update` notifications.
///
/// Bound to the prompt's update pipeline: every unit is fenced by that
/// prompt's presentation validity, so a cancelled turn that keeps unwinding
/// can never write into a newer prompt. Awaiting each unit preserves the
/// producer's backpressure while the pipeline fixes the wire order.
struct ACPPromptPresenter: ChatSessionPresenter {
    let sessionID: String
    /// ACP locations must be absolute: relative tool arguments are resolved
    /// against the session workspace, not the agent process directory.
    let workspaceURL: URL
    let writer: ACPWriter
    let updatePipeline: ACPPromptUpdatePipeline?
    /// Makes sure the session follows its sub-agents before a tool call is
    /// shown (``ZenCODEACPBridge/ensureSubAgentObserver(sessionID:epoch:)``).
    let ensureSubAgentObserver: @Sendable () async -> Void
    /// Presents a delegated agent's tool event in the session
    /// (``ZenCODEACPBridge/presentDelegatedToolEvent(_:sessionID:)``).
    let presentDelegatedToolEvent: @Sendable (DirectSubAgentToolEvent) async -> Void
    /// Presents the live shared-chat messages of the session's room not
    /// presented yet (``ZenCODEACPBridge/presentSharedChatMessages(sessionID:epoch:)``).
    let presentSharedChatMessages: @Sendable () async -> Void
    /// The tool calls this turn already showed, by id: the registry the
    /// session keeps while the turn presents
    /// (`SessionState.promptPresentedToolCalls`), so a permission request of
    /// the root session knows whether the client already shows the call
    /// (`ZenCODEACPBridge.clientKnowsPermissionToolCall(_:)`).
    let presentedToolCalls: ACPPresentedToolCalls
    /// Told that a tool call of the session's own agent reached the client
    /// (`true`), or its completion did
    /// (``ZenCODEACPBridge/foregroundToolCallDidChange(_:isRunning:sessionID:epoch:)``).
    let toolCallDidChange: @Sendable (DirectAgentToolCall, Bool) async -> Void
    /// The ACP version of the connection: a completion carries its diffs in
    /// that version's shape.
    let protocolVersion: ACPProtocolVersion
    /// Whether the client is told of a compaction
    /// (``ZenCODEACPBridge/clientReadsCompactions``).
    let presentsCompactions: Bool

    init(
        sessionID: String,
        workspaceURL: URL,
        writer: ACPWriter,
        updatePipeline: ACPPromptUpdatePipeline?,
        ensureSubAgentObserver: @escaping @Sendable () async -> Void,
        presentDelegatedToolEvent: @escaping @Sendable (DirectSubAgentToolEvent) async -> Void,
        presentSharedChatMessages: @escaping @Sendable () async -> Void,
        presentedToolCalls: ACPPresentedToolCalls = ACPPresentedToolCalls(),
        toolCallDidChange: @escaping @Sendable (DirectAgentToolCall, Bool) async -> Void = { _, _ in },
        protocolVersion: ACPProtocolVersion = .v1,
        presentsCompactions: Bool = false
    ) {
        self.sessionID = sessionID
        self.workspaceURL = workspaceURL
        self.writer = writer
        self.updatePipeline = updatePipeline
        self.ensureSubAgentObserver = ensureSubAgentObserver
        self.presentDelegatedToolEvent = presentDelegatedToolEvent
        self.presentSharedChatMessages = presentSharedChatMessages
        self.presentedToolCalls = presentedToolCalls
        self.toolCallDidChange = toolCallDidChange
        self.protocolVersion = protocolVersion
        self.presentsCompactions = presentsCompactions
    }

    /// Writes `update`, and calls `onWritten` once it is written: never when
    /// the turn lost the session and the update was dropped.
    private func send(_ update: JSONValue, onWritten: (@Sendable () async -> Void)? = nil) async {
        if let updatePipeline {
            await updatePipeline.enqueue(.init(kind: .consume(update)), onAccepted: onWritten).value
        } else {
            await writer.sendSessionUpdate(sessionID: sessionID, update: update)
            await onWritten?()
        }
    }

    /// Writes an update of `toolCall`, which starts it or finishes it.
    private func send(_ update: JSONValue, of toolCall: DirectAgentToolCall, isFinished: Bool) async {
        await send(update, onWritten: { [presentedToolCalls] in
            presentedToolCalls.didWrite(toolCall.id, isFinished: isFinished)
        })
        await toolCallDidChange(toolCall, !isFinished)
    }

    private func finishThought() async {
        if let updatePipeline {
            await updatePipeline.enqueue(.init(kind: .finishThought)).value
        }
    }

    /// The chunks of thought and of the model's text are written without a
    /// `messageId`: the turn's update pipeline, which sees every update of the
    /// turn in order, gives each the id of the message it belongs to (see
    /// ``ACPPromptUpdatePipeline``).
    func presentThought(_ thought: String) async {
        await send(ZenCODEACPBridge.textChunkJSONUpdate(kind: "agent_thought_chunk", text: thought))
    }

    func presentAssistantContent(_ content: String) async {
        await send(ZenCODEACPBridge.textChunkJSONUpdate(kind: "agent_message_chunk", text: content))
    }

    func presentContextWindow(_ status: DirectAgentContextWindowStatus) async {
        if let update = ZenCODEACPBridge.usageJSONUpdate(for: status) {
            await send(update)
        }
    }

    func presentSubscriptionUsage(_ status: DirectAgentSubscriptionUsageStatus) async {
        guard let subscriptionData = ZenCODEACPBridge.subscriptionUsageJSONData(for: status) else {
            return
        }
        // The custom notification bypasses the buffer. In app mode it must
        // share the serialized exit point with updates, as a flush-then-notify
        // unit; outside app mode there is no buffer and it goes straight out.
        let params = JSONValue.object([
            "sessionId": .string(sessionID),
            "subscription": subscriptionData,
        ])
        if let updatePipeline {
            await updatePipeline.enqueue(
                .init(kind: .flushThenNotify(method: "_zencode/usage/subscription", params: params))
            ).value
        } else {
            await writer.sendCustomNotification(method: "_zencode/usage/subscription", params: params)
        }
    }

    /// The call's `tool_call`. An `agent.message` the operator receives writes
    /// none: the client shows the message itself (see
    /// `ACPSharedChatPresentation.swift`), and the call's title would repeat its
    /// text.
    func presentToolCallStarted(_ toolCall: DirectAgentToolCall) async {
        await ensureSubAgentObserver()
        guard !DirectSubAgentRuntime.isMessageToOperator(toolCall) else { return }
        _ = presentedToolCalls.markPresented(toolCall.id)
        await send(ZenCODEACPBridge.toolCallCreateJSONUpdate(
            for: toolCall,
            workingDirectory: workspaceURL
        ), of: toolCall, isFinished: false)
    }

    /// The call's completion `tool_call_update`: its final status, and as
    /// `content` the tool with its arguments and the result, with no `title`
    /// (the one of the `tool_call` stays). A completion of a call the client
    /// never saw — the turn was cancelled before its creation was written — is
    /// preceded by the `tool_call` it refers to. A completed call may have
    /// sent a live shared-chat message (`agent.message`), or waited for one
    /// (`agent.wait`): the messages of the room follow it. An `agent.message`
    /// the operator received is that message alone; one that failed sent
    /// nothing, so it is written as any other call.
    func presentToolCallCompleted(
        _ toolCall: DirectAgentToolCall,
        result: DirectAgentToolResult
    ) async {
        if !result.isFailure, DirectSubAgentRuntime.isMessageToOperator(toolCall) {
            await presentSharedChatMessages()
            return
        }
        if presentedToolCalls.markPresented(toolCall.id) {
            await send(
                ZenCODEACPBridge.toolCallCreateJSONUpdate(
                    for: toolCall,
                    workingDirectory: workspaceURL
                ),
                onWritten: { [presentedToolCalls] in
                    presentedToolCalls.didWrite(toolCall.id, isFinished: false)
                }
            )
        }
        await send(
            ZenCODEACPBridge.toolCallCompletionJSONUpdate(
                for: toolCall,
                result: result,
                workingDirectory: workspaceURL,
                protocolVersion: protocolVersion
            ),
            of: toolCall,
            isFinished: true
        )
        await presentSharedChatMessages()
    }

    /// The runtime compacted the conversation: the client marks the point.
    func presentContextCompaction(_ compaction: DirectAgentContextCompaction) async {
        guard presentsCompactions else { return }
        await send(ZenCODEACPBridge.compactionUpdate())
    }

    func presentTurnEnded(_ outcome: DirectAgentTurnOutcome) async {
        await finishThought()
    }

    /// A delegated agent's tool call is presented in the agent's row
    /// (``ZenCODEACPBridge/presentDelegatedToolEvent(_:sessionID:)``): the
    /// client sees every call the session's agents make, as the terminal and
    /// the macOS app show them.
    func presentSubAgentToolEvent(_ event: DirectSubAgentToolEvent) async {
        await presentDelegatedToolEvent(event)
    }

    /// A `/goal` workflow changed state at the end of the turn: the notice the
    /// terminal writes, as a message of its own.
    func presentWorkflowNotice(_ notice: ChatWorkflowNotice) async {
        await send(ZenCODEACPBridge.workflowNoticeUpdate(notice))
    }

    /// Also covers backends that return without a turnEnded event, before an
    /// automatic workflow continuation starts a new model request.
    func modelTurnDidReturn() async {
        await finishThought()
    }

    /// Writes nothing: the controller reports the Summary while the turn is
    /// still running, before the turn's final plan, and the Summary must be
    /// the last text section of the turn. The bridge presents it once the turn
    /// has ended, from ``ChatTurnResult/fileChangeSummary`` or
    /// ``ChatTurnFailure/fileChangeSummary``, after the final plan and before
    /// the reply of the prompt
    /// (``ZenCODEACPBridge/publishFileChangeSummary(_:for:pipeline:)``).
    func presentFileChangeSummary(_ summary: TurnFileChangeSummary) async {}
}

/// Default presenter of an ACP session controller. ACP turns always supply
/// their prompt-bound ``ACPPromptPresenter``; this one presents what happens
/// while no prompt presents the session (the prompt ended or was cancelled
/// while the delegated agents kept working): the delegated agents' tool
/// calls (``ZenCODEACPBridge/presentDelegatedToolEvent(_:sessionID:)``) and
/// the workflow notices, written to the session directly.
struct ACPSilentPresenter: ChatSessionPresenter {
    var presentDelegatedToolEvent: (@Sendable (DirectSubAgentToolEvent) async -> Void)?
    /// Writes one update to the session
    /// (``ZenCODEACPBridge/writeSessionPresentation(_:sessionID:)``).
    var presentSessionUpdate: (@Sendable (JSONValue) async -> Void)?

    func presentSubAgentToolEvent(_ event: DirectSubAgentToolEvent) async {
        await presentDelegatedToolEvent?(event)
    }

    func presentWorkflowNotice(_ notice: ChatWorkflowNotice) async {
        await presentSessionUpdate?(ZenCODEACPBridge.workflowNoticeUpdate(notice))
    }
}

extension ZenCODEACPBridge {
    /// The `compaction_update` of a compaction that is over: the runtime tells of
    /// it then, and it cannot fail. Without the summary, which is what the model
    /// reads and no text for the user.
    static func compactionUpdate() -> JSONValue {
        .object([
            "sessionUpdate": .string("compaction_update"),
            "compactionId": .string(newMessageID()),
            "status": .string("completed")
        ])
    }

    /// The `agent_message_chunk` of a `/goal` workflow notice: the text the
    /// terminal writes (``ChatSessionNoticeText/text(for:)``), as a message
    /// of its own. Clients may append it to the text before it, so it opens
    /// with two line feeds.
    static func workflowNoticeUpdate(_ notice: ChatWorkflowNotice) -> JSONValue {
        textChunkJSONUpdate(
            kind: "agent_message_chunk",
            text: "\n\n" + ChatSessionNoticeText.text(for: notice),
            messageID: newMessageID()
        )
    }
}
