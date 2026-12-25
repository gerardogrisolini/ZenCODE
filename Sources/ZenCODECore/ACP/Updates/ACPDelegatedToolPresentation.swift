//
//  ACPDelegatedToolPresentation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The delegated agents' tool calls on the ACP wire, and the writer of every
//  update of a session that no prompt produced.
//
//  An agent with a child session (`ACPChildSessions.swift`) shows every call
//  there, as the session's own agent shows its calls in the root.
//
//  The call of any other delegated agent, with the comment written before it, is
//  an entry of the agent's row (`ACPSubAgentRowPresentation.swift`). It also has
//  a row of its own only when the client has something to do with it:
//
//  - it changes files of the project and names one (`ACPToolKind.changesFiles`),
//    so the row opens when the call starts and its completion brings the diffs;
//  - it changed files without saying so (a shell command), so its `tool_call`
//    and its completion are written together;
//  - on ACP v2, it started a background process, whose terminal it shows (see
//    `ACPSessionTerminals.swift`): written together too;
//  - it asks a permission, which refers to it (see
//    `ACPDelegatedPermissionToolCalls.swift`).
//
//  Such a call has its own id (`acp:tool:<agent>:<call>`), a title that names
//  the agent and the tool (`[agent Worker] local.edit Sources/App.swift`), the
//  tool and its arguments as content, and the ordinary completing
//  `tool_call_update` (status, arguments, result, the tool that changed each
//  file, diffs).
//
//  The ids of the calls the client knows belong to the session's incarnation
//  (`SessionState.delegatedToolCalls`), not to a prompt: a delegated agent
//  keeps working after the prompt that started it ended or was cancelled, and
//  its calls are presented then too. A call that already reached its final
//  state writes nothing more.
//

import Foundation
import Synchronization
import ToolCore
import ZenCODERuntime

/// The delegated tool calls of one session incarnation the client received,
/// by ACP id: the calls still open (their final state is owed) and the
/// calls already final. Only presentation state: nothing of it is persisted.
struct ACPDelegatedToolCallLedger: Sendable {
    /// What the client knew of a call when it reached its final state.
    enum Completion: Equatable, Sendable {
        /// The client received its `tool_call` and waits for its final state.
        case open
        /// The client never received its `tool_call`.
        case unknown
        /// The call was already final: nothing more is written for it.
        case finished
    }

    /// How many final calls the ledger remembers, so a long incarnation does
    /// not keep the id of every call it ever presented. The oldest go first:
    /// a repeated completion arrives right after the first one.
    static let maximumFinishedCalls = 4_096

    private(set) var openCalls = Set<String>()
    private var finishedCalls = Set<String>()
    private var finishedOrder: [String] = []

    /// Records that the client receives the `tool_call` of `id`, and tells
    /// whether it must be written: `false` when the client already has it or
    /// the call is already final.
    mutating func open(_ id: String) -> Bool {
        guard !finishedCalls.contains(id) else { return false }
        return openCalls.insert(id).inserted
    }

    /// Whether the client received the `tool_call` of `id` and still waits for
    /// its final state.
    func isOpen(_ id: String) -> Bool {
        openCalls.contains(id)
    }

    /// Records that `id` reached its final state, and tells what the client
    /// knew of it.
    mutating func finish(_ id: String) -> Completion {
        guard !finishedCalls.contains(id) else { return .finished }
        let wasOpen = openCalls.remove(id) != nil
        finishedCalls.insert(id)
        finishedOrder.append(id)
        if finishedOrder.count > Self.maximumFinishedCalls {
            finishedCalls.remove(finishedOrder.removeFirst())
        }
        return wasOpen ? .open : .unknown
    }

    /// Records that the open calls of `agentID` reached their final state
    /// because the agent ended, and returns their ids.
    mutating func finishOpenCalls(of agentID: String) -> [String] {
        let prefix = ZenCODEACPBridge.delegatedToolCallID(agentID: agentID, toolCallID: "")
        let ids = openCalls.filter { $0.hasPrefix(prefix) }.sorted()
        for id in ids {
            _ = finish(id)
        }
        return ids
    }
}

/// Whether a prompt's pipeline accepted one unit (see
/// ``ZenCODEACPBridge/writeSessionPresentation(_:sessionID:epoch:)``).
private final class ACPUnitAcceptance: Sendable {
    private let accepted = Mutex(false)

    func accept() {
        accepted.withLock { $0 = true }
    }

    var isAccepted: Bool {
        accepted.withLock { $0 }
    }
}

extension ZenCODEACPBridge {
    /// The ACP id of the tool call `toolCallID` of the delegated agent
    /// `agentID`: runtime agent ids are unique per creation, and the tool
    /// events, the permission request, and the tool's completion all know them.
    static func delegatedToolCallID(agentID: String, toolCallID: String) -> String {
        "acp:tool:\(agentID):\(toolCallID)"
    }

    /// The name a delegated agent's updates show: its name, or its id when it
    /// has none.
    static func delegatedAgentLabel(_ event: DirectSubAgentToolEvent) -> String {
        event.agentName.nilIfBlank ?? event.agentID
    }

    /// Presents the tool event of a delegated agent of `sessionID`, inside a
    /// prompt or outside one (the prompt's presenter and the session's own
    /// both route the events here): in the agent's child session, or in its row,
    /// and in a row of its own when the call has one. After a completed call the
    /// shared chat is read, for the message the call may have sent.
    ///
    /// The row and the ledger are updated in one synchronous step, and one
    /// writer writes what they owe, so two events of one call never both write
    /// its `tool_call`, and nothing overtakes it.
    func presentDelegatedToolEvent(_ event: DirectSubAgentToolEvent, sessionID: String) async {
        guard !isShutDown, let epoch = sessions[sessionID]?.epoch else { return }
        await ensureSubAgentObserver(sessionID: sessionID, epoch: epoch)
        if await childSessionID(ofAgent: event.agentID, sessionID: sessionID, epoch: epoch) != nil {
            await presentChildToolEvent(event, sessionID: sessionID, epoch: epoch)
            return
        }
        // The agent waits for this event, so the execution it belongs to is the
        // one a read finds now. A completion finds the entry of its call.
        let needsRow = switch event.lifecycle {
        case .started: true
        case .completed: sessions[sessionID]?.subAgentRows.hasTool(
            callID: event.toolCall.id,
            agentID: event.agentID
        ) == false
        }
        if needsRow {
            await refreshSubAgentRows(sessionID: sessionID, epoch: epoch)
        }
        guard let session = liveSession(id: sessionID, epoch: epoch) else { return }
        recordDelegatedToolEvent(event, sessionID: sessionID, workspace: URL(fileURLWithPath: session.cwd))
        await writeSubAgentPresentation(sessionID: sessionID, epoch: epoch)
        if case .completed = event.lifecycle {
            await presentSharedChatMessages(sessionID: sessionID, epoch: epoch)
        }
    }

    /// Presents `event` in the child session of its agent. The runtime tells of
    /// the call while the agent's turn waits for it, so the turn is the one that
    /// runs.
    private func presentChildToolEvent(
        _ event: DirectSubAgentToolEvent,
        sessionID: String,
        epoch: UInt64
    ) async {
        let toolCall = event.toolCall
        let workspace = liveSession(id: sessionID, epoch: epoch)?.childSessions.workingDirectory(ofAgent: event.agentID)
        func creation(id: String) -> JSONValue {
            Self.toolCallUpdate(Self.toolCallCreateUpdate(for: toolCall, workingDirectory: workspace), id: id)
        }
        var awaitedAgentIDs: Set<String>?
        if DirectSubAgentRuntime.canonicalSubAgentToolName(for: toolCall.name) == "agent.wait" {
            // Read also when the wait ends, as for the session's own agent
            // (`foregroundToolCallDidChange`). A delegated coordinator waits
            // only for the agents it created.
            let agents = await refreshSubAgentRows(sessionID: sessionID, epoch: epoch)
            awaitedAgentIDs = Self.agentIDs(
                awaitedBy: toolCall,
                among: agents.filter { $0.parentAgentID == event.agentID }
            )
        }
        switch event.lifecycle {
        case .started:
            updateChildSessions(sessionID: sessionID, epoch: epoch) { children in
                children.startToolCall(
                    toolCall.id, agentID: event.agentID, awaiting: awaitedAgentIDs, creation: creation
                )
            }
            await writeSubAgentPresentation(sessionID: sessionID, epoch: epoch)
        case let .completed(result):
            var completion = Self.toolCallCompletionUpdate(
                for: toolCall,
                result: result,
                workingDirectory: workspace,
                protocolVersion: protocolVersion
            )
            if event.isCancelled, protocolVersion == .v2 {
                // The client stopped it: that is no failure of the tool. ACP v1
                // has no other word for it.
                completion["status"] = "cancelled"
            }
            updateChildSessions(sessionID: sessionID, epoch: epoch) { children in
                children.completeToolCall(
                    toolCall.id, agentID: event.agentID, creation: creation,
                    completion: { Self.toolCallUpdate(completion, id: $0) }
                )
            }
            await writeSubAgentPresentation(sessionID: sessionID, epoch: epoch)
            // A process the call started is in the background list from its end.
            await writeTerminals(sessionID: sessionID, epoch: epoch)
            await presentSharedChatMessages(sessionID: sessionID, epoch: epoch)
        }
    }

    /// `update`, a `tool_call` or its completion, under the id `id`.
    private static func toolCallUpdate(_ update: [String: Any], id: String) -> JSONValue {
        var update = update
        update["toolCallId"] = id
        return JSONValue.acpValue(from: update)
    }

    /// Adds `event` to the row of its agent and, when the call has a row of its
    /// own, records the updates of that row, in one synchronous step.
    private func recordDelegatedToolEvent(
        _ event: DirectSubAgentToolEvent,
        sessionID: String,
        workspace: URL
    ) {
        let toolCall = event.toolCall
        let id = Self.delegatedToolCallID(agentID: event.agentID, toolCallID: toolCall.id)
        let agentName = Self.delegatedAgentLabel(event)
        let changesFiles = ACPToolKind.of(
            toolCall,
            hasFileLocations: !Self.toolLocations(for: toolCall, workingDirectory: workspace).isEmpty
        ).changesFiles
        func announce() {
            sessions[sessionID]?.subAgentRows.enqueue(Self.delegatedToolCallCreateUpdate(
                toolCall,
                id: id,
                agentName: agentName,
                workingDirectory: workspace
            ), agentID: event.agentID)
        }
        switch event.lifecycle {
        case .started:
            sessions[sessionID]?.subAgentRows.startTool(
                callID: toolCall.id,
                title: Self.toolTitle(for: toolCall),
                commentary: event.commentary,
                agentID: event.agentID
            )
            if changesFiles, sessions[sessionID]?.delegatedToolCalls.open(id) == true {
                announce()
            }
        case let .completed(result):
            sessions[sessionID]?.subAgentRows.completeTool(
                callID: toolCall.id,
                title: Self.toolTitle(for: toolCall),
                failure: Self.failureReason(of: result, for: toolCall),
                agentID: event.agentID
            )
            let isOpen = sessions[sessionID]?.delegatedToolCalls.isOpen(id) == true
            let showsTerminal = protocolVersion == .v2 && result.execJobRecordID != nil
            guard isOpen || changesFiles || !result.fileChanges.isEmpty || showsTerminal else { return }
            let completion = sessions[sessionID]?.delegatedToolCalls.finish(id) ?? .finished
            guard completion != .finished else { return }
            if completion == .unknown {
                announce()
            }
            var update = Self.toolCallCompletionUpdate(
                for: toolCall,
                result: result,
                workingDirectory: workspace,
                delegatedAgentName: agentName,
                protocolVersion: protocolVersion
            )
            update["toolCallId"] = id
            sessions[sessionID]?.subAgentRows.enqueue(JSONValue.acpValue(from: update), agentID: event.agentID)
        }
    }

    /// Why a completed call failed, without the `Tool error:` prefix, or `nil`
    /// for one that succeeded. A shell command with a non-zero exit code
    /// failed, as the other channels mark it.
    private static func failureReason(of result: DirectAgentToolResult, for toolCall: DirectAgentToolCall) -> String? {
        guard ToolRenderingPolicy.toolResultIsFailure(for: toolCall, result: result) else { return nil }
        let reason = result.output.nilIfBlank ?? result.summary.nilIfBlank ?? ""
        let prefix = "Tool error:"
        return reason.hasPrefix(prefix) ? String(reason.dropFirst(prefix.count)) : reason
    }

    /// The `tool_call` of a delegated agent's call: the ordinary one
    /// (``toolCallCreateUpdate(for:workingDirectory:delegatedAgentName:)``)
    /// with the delegated id.
    static func delegatedToolCallCreateUpdate(
        _ toolCall: DirectAgentToolCall,
        id: String,
        agentName: String,
        workingDirectory: URL
    ) -> JSONValue {
        var update = toolCallCreateUpdate(
            for: toolCall,
            workingDirectory: workingDirectory,
            delegatedAgentName: agentName
        )
        update["toolCallId"] = id
        return JSONValue.acpValue(from: update)
    }

    /// ``writeSessionPresentation(_:sessionID:epoch:)`` for the incarnation of
    /// `sessionID` that is live now.
    func writeSessionPresentation(_ updates: [JSONValue], sessionID: String) async {
        guard !isShutDown, let epoch = sessions[sessionID]?.epoch else { return }
        await writeSessionPresentation(updates, sessionID: sessionID, epoch: epoch)
    }

    /// Writes `updates`, which no prompt produced (a delegated agent's work,
    /// the shared chat, a notice of the session), in order, to the live
    /// incarnation `epoch` of `sessionID`. `false` when not all of them were
    /// written, because the incarnation is no longer the live one.
    ///
    /// While a prompt presents the session, they go through its pipeline,
    /// enqueued in one synchronous step: they keep their place among the
    /// prompt's own updates (see ``ACPPromptUpdatePipeline``), and the text the
    /// prompt buffered goes first. The units the pipeline refuses (the
    /// prompt lost its presentation while they waited) are written directly
    /// after a flush of the pipeline, as they are without a prompt: the
    /// incarnation, not the prompt, owns them. Nothing is written once the
    /// incarnation is no longer the live one or the transport closed.
    @discardableResult
    func writeSessionPresentation(_ updates: [JSONValue], sessionID: String, epoch: UInt64) async -> Bool {
        guard let session = liveSession(id: sessionID, epoch: epoch) else { return false }
        var pending = updates
        if let pipeline = session.promptUpdatePipeline {
            let acceptances = updates.map { _ in ACPUnitAcceptance() }
            let units = zip(updates, acceptances).map { update, acceptance in
                pipeline.enqueue(.init(kind: .consume(update)), onAccepted: { acceptance.accept() })
            }
            for unit in units {
                await unit.value
            }
            pending = zip(updates, acceptances).filter { !$0.1.isAccepted }.map(\.0)
            guard !pending.isEmpty else { return true }
            await pipeline.enqueue(.init(kind: .flush)).value
        }
        for update in pending {
            guard liveSession(id: sessionID, epoch: epoch) != nil else { return false }
            await writer.sendSessionUpdate(sessionID: sessionID, update: update)
        }
        return true
    }
}
