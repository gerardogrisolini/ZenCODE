//
//  ACPDelegatedToolPresentation.swift
//  ZenCODE
//
//  The delegated agents' tool calls on the ACP wire, and the writer of every
//  update of a session that no prompt produced.
//
//  ACP has no sub-agent contract, so a delegated agent's work is presented in
//  the session that owns the agent: every tool call it starts is a `tool_call`
//  of that session, with its own id (`acp:tool:<agent>:<call>`), a title that
//  names the agent and the tool (`[agent Worker] local.edit Sources/App.swift`),
//  and the tool and its arguments as content; its completion is the ordinary
//  completing `tool_call_update` (status, arguments, result, the tool that
//  changed each file, diffs). The commentary the agent wrote right before a
//  call is a message of its own, after the agent's name. The rows of the
//  agents themselves (`ACPTaskPresentation`, `ACPTasklessPresentation`) stay.
//
//  The ids of the calls the client knows belong to the session's incarnation
//  (`SessionState.delegatedToolCalls`), not to a prompt: a delegated agent
//  keeps working after the prompt that started it ended or was cancelled, and
//  its calls are presented then too. A permission request of a delegated call
//  refers to the call the tool event announced; when the event did not
//  (another channel drove the slot), the request announces it itself (see
//  `ACPDelegatedPermissionToolCalls.swift`). A completion for a call the
//  client never received writes its `tool_call` first, and a call that
//  already reached its final state writes nothing more.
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
    /// both route the events here):
    ///
    /// - `started`: the commentary the agent wrote before the call, as a
    ///   message of its own, then the call's `tool_call`, once;
    /// - `completed`: the call's completing `tool_call_update`, preceded by its
    ///   `tool_call` when the client never received it, and nothing for a call
    ///   already final; then the live shared-chat messages the call may have
    ///   sent.
    ///
    /// The ledger is updated in the same synchronous step that reads it, so
    /// two events of one call never both write its `tool_call`.
    func presentDelegatedToolEvent(_ event: DirectSubAgentToolEvent, sessionID: String) async {
        guard !isShutDown, let session = sessions[sessionID] else { return }
        let id = Self.delegatedToolCallID(agentID: event.agentID, toolCallID: event.toolCall.id)
        let workspace = URL(fileURLWithPath: session.cwd)
        let agentName = Self.delegatedAgentLabel(event)
        var updates: [JSONValue] = []
        switch event.lifecycle {
        case .started:
            if let commentary = event.commentary?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank {
                updates.append(Self.delegatedCommentaryUpdate(agentName: agentName, commentary: commentary))
            }
            if sessions[sessionID]?.delegatedToolCalls.open(id) == true {
                updates.append(Self.delegatedToolCallCreateUpdate(
                    event.toolCall,
                    id: id,
                    agentName: agentName,
                    workingDirectory: workspace,
                    chrome: toolCallChrome
                ))
            }
        case let .completed(result):
            let completion = sessions[sessionID]?.delegatedToolCalls.finish(id) ?? .finished
            if completion == .unknown {
                updates.append(Self.delegatedToolCallCreateUpdate(
                    event.toolCall,
                    id: id,
                    agentName: agentName,
                    workingDirectory: workspace,
                    chrome: toolCallChrome
                ))
            }
            if completion != .finished {
                var update = Self.toolCallCompletionUpdate(
                    for: event.toolCall,
                    result: result,
                    workingDirectory: workspace,
                    delegatedAgentName: agentName,
                    chrome: toolCallChrome
                )
                update["toolCallId"] = id
                updates.append(JSONValue.acpValue(from: update))
            }
        }
        await writeSessionPresentation(updates, sessionID: sessionID, epoch: session.epoch)
        if case .completed = event.lifecycle {
            await presentSharedChatMessages(sessionID: sessionID, epoch: session.epoch)
        }
    }

    /// The `tool_call` of a delegated agent's call: the ordinary one
    /// (``toolCallCreateUpdate(for:workingDirectory:delegatedAgentName:chrome:)``)
    /// with the delegated id.
    static func delegatedToolCallCreateUpdate(
        _ toolCall: DirectAgentToolCall,
        id: String,
        agentName: String,
        workingDirectory: URL,
        chrome: ACPToolCallChrome = .standard
    ) -> JSONValue {
        var update = toolCallCreateUpdate(
            for: toolCall,
            workingDirectory: workingDirectory,
            delegatedAgentName: agentName,
            chrome: chrome
        )
        update["toolCallId"] = id
        return JSONValue.acpValue(from: update)
    }

    /// The commentary a delegated agent wrote right before a tool call, as a
    /// message of its own after the agent's name. Clients may append it to the
    /// text before it, so it opens with two line feeds.
    static func delegatedCommentaryUpdate(agentName: String, commentary: String) -> JSONValue {
        textChunkJSONUpdate(
            kind: "agent_message_chunk",
            text: "\n\n**[agent \(agentName)]** \(commentary)\n",
            messageID: newMessageID()
        )
    }

    /// ``writeSessionPresentation(_:sessionID:epoch:)`` for the incarnation of
    /// `sessionID` that is live now.
    func writeSessionPresentation(_ updates: [JSONValue], sessionID: String) async {
        guard !isShutDown, let epoch = sessions[sessionID]?.epoch else { return }
        await writeSessionPresentation(updates, sessionID: sessionID, epoch: epoch)
    }

    /// Writes `updates`, which no prompt produced (a delegated agent's work,
    /// the shared chat, a notice of the session), in order, to the live
    /// incarnation `epoch` of `sessionID`.
    ///
    /// While a prompt presents the session, they go through its pipeline,
    /// enqueued in one synchronous step: they keep their place among the
    /// prompt's own updates and end its open streamed messages, and the text
    /// the prompt buffered goes first. The units the pipeline refuses (the
    /// prompt lost its presentation while they waited) are written directly
    /// after a flush of the pipeline, as they are without a prompt: the
    /// incarnation, not the prompt, owns them. Nothing is written once the
    /// incarnation is no longer the live one or the transport closed.
    func writeSessionPresentation(_ updates: [JSONValue], sessionID: String, epoch: UInt64) async {
        guard !updates.isEmpty, let session = liveSession(id: sessionID, epoch: epoch) else { return }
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
            guard !pending.isEmpty else { return }
            await pipeline.enqueue(.init(kind: .flush)).value
        }
        for update in pending {
            guard liveSession(id: sessionID, epoch: epoch) != nil else { return }
            await writer.sendSessionUpdate(sessionID: sessionID, update: update)
        }
    }
}
