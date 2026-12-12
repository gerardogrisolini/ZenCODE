//
//  ACPDelegatedPermissionToolCalls.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  What a permission request refers to, and what the client knows of it.
//
//  A permission never changes the description of a call the client already
//  shows: its `toolCall` then carries the id and the consent text only, and
//  the row keeps the title, the locations, and the `rawInput` it was presented
//  with (the completion of the call does not repeat them, so a value written
//  here would stay for good). Only a call the client does not know is
//  described by the permission itself (see `ACPConsentHost`).
//
//  A delegated agent's tool calls are presented in the session that owns the
//  agent (see `ACPDelegatedToolPresentation.swift`), and a call that asks the
//  operator's consent keeps its permission on that root session: the request
//  refers to the call by its delegated id. The `tool_call` the agent's tool
//  event wrote already announced it; when no event did (the session's slot was
//  driven by another channel when the call started), the session's consent
//  host announces it with a `tool_call` right before the
//  `session/request_permission`, and from then on the client knows it; that
//  announcement is the open `other` kind and claims no file of the project, an
//  irreversible request included, because the request names the workspace and
//  not the file it changes (see `ACPConsentHost.delegatedToolCallAnnouncement`).
//  The root session then reports the transitions the answer implies:
//
//  - refused, dismissed, or not answered: a `tool_call_update` with
//    `status: failed`, final (the completion of the refused tool writes
//    nothing more);
//  - allowed: a `tool_call_update` with `status: in_progress` (the tool is
//    about to run), then the completion of the delegated tool, the ordinary
//    completing `tool_call_update` (status and content), closes it.
//
//  Every transition is written only for a call of the incarnation's ledger
//  (`SessionState.delegatedToolCalls`) that still owes its final state, so no
//  `tool_call_update` is ever written for a call the client was not announced,
//  and a new incarnation of the same session id (which starts with an empty
//  ledger) never receives an update of an older one. The writes go to the
//  writer directly, as the permission request does, not through the prompt's
//  pipeline, whose admission ends with the prompt; while a prompt presents,
//  its pipeline is flushed first, so the text it buffered keeps its place
//  before the call.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// What the consent host of an ACP session does around the permission request
/// of a tool call (see ``ACPConsentHost``).
struct ACPPermissionPresentation: Sendable {
    /// Announces the call with a `tool_call`, before the request is written,
    /// when the client does not know it yet.
    let announce: @Sendable (AgentToolAuthorizationRequest) async -> Void
    /// `true` when the client already shows the call of the request: the
    /// permission then carries the consent alone and changes nothing of the
    /// row.
    let knowsToolCall: @Sendable (AgentToolAuthorizationRequest) async -> Bool
    /// Gives the announced call the state the operator's answer implies.
    let settle: @Sendable (AgentToolAuthorizationRequest, ChatConsentDecision?) async -> Void
}

extension ZenCODEACPBridge {
    /// The presentation the consent host of an ACP session runs around a
    /// permission request.
    func permissionPresentation() -> ACPPermissionPresentation {
        ACPPermissionPresentation(
            announce: { [weak self] request in
                await self?.announceDelegatedPermissionToolCall(request)
            },
            knowsToolCall: { [weak self] request in
                await self?.clientKnowsPermissionToolCall(request) ?? false
            },
            settle: { [weak self] request, decision in
                await self?.settleDelegatedPermissionToolCall(request, decision: decision)
            }
        )
    }

    /// Whether the client already shows the tool call `request` asks a
    /// permission for, and so must not be described again by the permission.
    ///
    /// A delegated call is known when the ledger of the live root session has
    /// it open (`acp:tool:<agent>:<call>`): the announcement of the agent's
    /// tool event, or the one the consent host wrote before an earlier
    /// request, put it there. A session that is not live announced nothing, so
    /// the client does not know the call.
    ///
    /// The root session's own call is known when the registry of the prompt
    /// presenting the session has it (`promptPresentedToolCalls`): the prompt
    /// writes the `tool_call` and waits for it before the tool runs, so a
    /// request of a tool that asks consent finds it there. A request that
    /// reaches the host while no prompt presents the session (the slot was
    /// driven by Telegram when the call started, and the request came back to
    /// ACP after the switch) is not known.
    func clientKnowsPermissionToolCall(_ request: AgentToolAuthorizationRequest) async -> Bool {
        guard let identity = request.delegatedIdentity else {
            let registry = sessions[request.sessionID ?? ""]?.promptPresentedToolCalls
            return registry?.contains(request.toolCallID) == true
        }
        let id = Self.delegatedToolCallID(agentID: identity.agentID, toolCallID: request.toolCallID)
        return sessions[identity.rootSessionID]?.delegatedToolCalls.isOpen(id) == true
    }

    /// Writes the `tool_call` of the delegated call `request` is about to the
    /// live session of its root, unless the client already has it (the
    /// agent's tool event, or an earlier request, announced it) or the call
    /// is already final. A session that is not live is announced nothing, and
    /// its permission request is asked as it always was.
    func announceDelegatedPermissionToolCall(_ request: AgentToolAuthorizationRequest) async {
        guard let identity = request.delegatedIdentity, !isShutDown else { return }
        let sessionID = identity.rootSessionID
        let id = Self.delegatedToolCallID(agentID: identity.agentID, toolCallID: request.toolCallID)
        guard let epoch = sessions[sessionID]?.epoch,
              sessions[sessionID]?.delegatedToolCalls.open(id) == true else { return }
        await writeDelegatedPermissionToolCallUpdate(
            JSONValue.acpValue(from: ACPConsentHost.delegatedToolCallAnnouncement(
                for: request
            )),
            sessionID: sessionID,
            epoch: epoch,
            owedCallID: id
        )
    }

    /// Gives the announced call of `request` the state `decision` implies:
    /// `in_progress` when the operator allowed it (its completion closes it,
    /// ``presentDelegatedToolEvent(_:sessionID:)``), `failed` and final
    /// otherwise (refused, dismissed, or not answered). Nothing for a call the
    /// client was not announced, or that is already final.
    func settleDelegatedPermissionToolCall(
        _ request: AgentToolAuthorizationRequest,
        decision: ChatConsentDecision?
    ) async {
        guard let identity = request.delegatedIdentity else { return }
        let sessionID = identity.rootSessionID
        let id = Self.delegatedToolCallID(agentID: identity.agentID, toolCallID: request.toolCallID)
        guard let epoch = sessions[sessionID]?.epoch,
              sessions[sessionID]?.delegatedToolCalls.isOpen(id) == true else { return }
        let isAllowed: Bool
        switch decision {
        case .allowOnce, .allowAlways:
            isAllowed = true
        case .denyOnce, .denyAlways, nil:
            // Final: the completion that follows the refusal writes nothing.
            _ = sessions[sessionID]?.delegatedToolCalls.finish(id)
            isAllowed = false
        }
        await writeDelegatedPermissionToolCallUpdate(
            .object([
                "sessionUpdate": .string("tool_call_update"),
                "toolCallId": .string(id),
                "status": .string(isAllowed ? "in_progress" : "failed"),
            ]),
            sessionID: sessionID,
            epoch: epoch,
            owedCallID: isAllowed ? id : nil
        )
    }

    /// Writes `update`, of a delegated call of the incarnation `epoch` of
    /// `sessionID`, after the text the prompt presenting the session now has
    /// buffered. The flush may suspend, so the update is written only while
    /// the transport is open, that incarnation is still the live one, and,
    /// with an `owedCallID`, it still owes that call a final state (a final
    /// update, which already took the id, passes `nil`).
    private func writeDelegatedPermissionToolCallUpdate(
        _ update: JSONValue,
        sessionID: String,
        epoch: UInt64,
        owedCallID: String?
    ) async {
        if let pipeline = sessions[sessionID]?.promptUpdatePipeline {
            await pipeline.enqueue(.init(kind: .flush)).value
        }
        guard !isShutDown,
              let session = sessions[sessionID],
              session.epoch == epoch else { return }
        if let owedCallID {
            guard session.delegatedToolCalls.isOpen(owedCallID) else { return }
        }
        await writer.sendSessionUpdate(sessionID: sessionID, update: update)
    }
}
