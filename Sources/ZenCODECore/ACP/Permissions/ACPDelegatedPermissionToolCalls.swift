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
//  An agent with a child session (`ACPChildSessions.swift`) asks there, about the
//  call that session shows, and it is the turn of the agent that waits for the
//  user. What follows is for every other delegated agent.
//
//  A delegated agent's tool call is an entry of the agent's row in the session
//  that owns the agent, and has a row of its own only when it needs one (see
//  `ACPDelegatedToolPresentation.swift`). A call that asks the operator's
//  consent needs one: its permission stays on that root session and refers to
//  the call by its delegated id. The agent's tool event already announced a
//  call that changes files of the project; for any other one the session's
//  consent host writes the `tool_call` right before the
//  `session/request_permission`, and from then on the client knows it; that
//  announcement is `execute` for an execution request and `other` otherwise,
//  and claims no changed file, an irreversible request included, because the
//  request names the workspace and not the file it changes (see
//  `ACPConsentHost.delegatedToolCallAnnouncement`).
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
//  ledger) never receives an update of an older one. The updates go through
//  the one writer of the session's sub-agents, in the order the ledger records
//  them (``ZenCODEACPBridge/writeSubAgentPresentation(sessionID:epoch:)``): the
//  `tool_call` is written before the permission request, after the text the
//  prompt buffered, and a prompt that ended refuses none of them.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// The session a permission is asked in, and the tool call it is about.
struct ACPPermissionTarget: Equatable, Sendable {
    let sessionID: String
    let toolCallID: String
    /// Whether the texts name the delegated agent that asks: its own child
    /// session says it already.
    let namesAgent: Bool
}

extension ACPPermissionTarget {
    /// The session that owns the agent that asks, which is where every agent
    /// without a child session does.
    init(root request: AgentToolAuthorizationRequest) {
        self.init(
            sessionID: request.delegatedIdentity?.rootSessionID ?? request.sessionID ?? "",
            toolCallID: ACPConsentHost.toolCallID(for: request),
            namesAgent: true
        )
    }
}

/// What the consent host of an ACP session does around the permission request
/// of a tool call (see ``ACPConsentHost``).
struct ACPPermissionPresentation: Sendable {
    /// Announces the call with a `tool_call`, before the request is written,
    /// when the client does not know it yet. On an ACP v2 connection it also
    /// reports `requires_action` when the request blocks the foreground work of
    /// the session it is asked in, until ``settle`` runs.
    let announce: @Sendable (AgentToolAuthorizationRequest) async -> Void
    /// Where the request goes, once it is announced; `nil` when the agent that
    /// asks is gone, and the client is not asked.
    var route: @Sendable (AgentToolAuthorizationRequest) async -> ACPPermissionTarget? = {
        ACPPermissionTarget(root: $0)
    }
    /// `true` when the client already shows the call of the request: the
    /// permission then carries the consent alone and changes nothing of the
    /// row.
    let knowsToolCall: @Sendable (AgentToolAuthorizationRequest) async -> Bool
    /// Gives the announced call the state the operator's answer implies. On an
    /// ACP v2 connection the call of the session's own agent gets it too when it
    /// was allowed; one that was not is finished by its own completion.
    let settle: @Sendable (AgentToolAuthorizationRequest, ChatConsentDecision?) async -> Void
}

extension ZenCODEACPBridge {
    /// The presentation the consent host of an ACP session runs around a
    /// permission request.
    func permissionPresentation() -> ACPPermissionPresentation {
        ACPPermissionPresentation(
            announce: { [weak self] request in
                await self?.announceDelegatedPermissionToolCall(request)
                await self?.foregroundWillAskPermission(request)
            },
            route: { [weak self] request in
                await self?.permissionTarget(of: request)
            },
            knowsToolCall: { [weak self] request in
                await self?.clientKnowsPermissionToolCall(request) ?? false
            },
            settle: { [weak self] request, decision in
                await self?.settleDelegatedPermissionToolCall(request, decision: decision)
                await self?.foregroundDidAskPermission(request, decision: decision)
            }
        )
    }

    /// Whether the client already shows the tool call `request` asks a
    /// permission for, and so must not be described again by the permission.
    ///
    /// A call of an agent with a child session is known while that session shows
    /// it.
    ///
    /// Any other delegated call is known when the ledger of the live root session has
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
        if let children = childSessions(showing: identity) {
            return children.openToolCallID(of: request.toolCallID, agentID: identity.agentID) != nil
        }
        let id = Self.delegatedToolCallID(agentID: identity.agentID, toolCallID: request.toolCallID)
        return sessions[identity.rootSessionID]?.delegatedToolCalls.isOpen(id) == true
    }

    /// Where `request` is asked: in the child session of the agent, if it has
    /// one, and in the root session otherwise. `nil` when nobody waits for an
    /// answer any more: the agent of a client that reads child sessions is over,
    /// or its root session is.
    private func permissionTarget(of request: AgentToolAuthorizationRequest) -> ACPPermissionTarget? {
        guard exposesChildSessions, let identity = request.delegatedIdentity else {
            return ACPPermissionTarget(root: request)
        }
        guard let children = sessions[identity.rootSessionID]?.childSessions,
              !children.isClosed(agentID: identity.agentID) else { return nil }
        guard let childID = children.sessionID(ofAgent: identity.agentID) else {
            return ACPPermissionTarget(root: request)
        }
        return ACPPermissionTarget(
            sessionID: childID,
            toolCallID: children.openToolCallID(of: request.toolCallID, agentID: identity.agentID)
                ?? request.toolCallID,
            namesAgent: false
        )
    }

    /// The child sessions of the root of `identity`, when its agent has one.
    private func childSessions(
        showing identity: AgentToolAuthorizationRequest.DelegatedIdentity
    ) -> ACPChildSessions? {
        guard let children = sessions[identity.rootSessionID]?.childSessions,
              children.sessionID(ofAgent: identity.agentID) != nil else { return nil }
        return children
    }

    /// Prepares the child session of the agent that asks `request`, when it has
    /// one: the call is there, and the state says that the turn waits when
    /// nothing else can go on. `false` when the root session announces the call.
    private func announceChildPermission(
        _ request: AgentToolAuthorizationRequest,
        by identity: AgentToolAuthorizationRequest.DelegatedIdentity,
        epoch: UInt64
    ) async -> Bool {
        let sessionID = identity.rootSessionID
        guard let childID = await childSessionID(
            ofAgent: identity.agentID, sessionID: sessionID, epoch: epoch
        ) else {
            // One that is over is not asked for: see `permissionTarget(of:)`.
            return sessions[sessionID]?.childSessions.isClosed(agentID: identity.agentID) ?? true
        }
        updateChildSessions(sessionID: sessionID, epoch: epoch) { children in
            children.willAskPermission(for: request.toolCallID, agentID: identity.agentID) { id in
                JSONValue.acpValue(from: ACPConsentHost.delegatedToolCallAnnouncement(
                    for: request,
                    target: ACPPermissionTarget(sessionID: childID, toolCallID: id, namesAgent: false)
                ))
            }
        }
        await writeSubAgentPresentation(sessionID: sessionID, epoch: epoch)
        return true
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
              await !announceChildPermission(request, by: identity, epoch: epoch),
              liveSession(id: sessionID, epoch: epoch) != nil,
              sessions[sessionID]?.delegatedToolCalls.open(id) == true else { return }
        sessions[sessionID]?.subAgentRows.enqueue(
            JSONValue.acpValue(from: ACPConsentHost.delegatedToolCallAnnouncement(for: request)),
            agentID: identity.agentID
        )
        await writeSubAgentPresentation(sessionID: sessionID, epoch: epoch)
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
        if childSessions(showing: identity) != nil, let epoch = sessions[sessionID]?.epoch {
            updateChildSessions(sessionID: sessionID, epoch: epoch) { children in
                children.didAskPermission(
                    for: request.toolCallID, agentID: identity.agentID,
                    isAllowed: decision == .allowOnce || decision == .allowAlways
                )
            }
            await writeSubAgentPresentation(sessionID: sessionID, epoch: epoch)
            return
        }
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
        sessions[sessionID]?.subAgentRows.enqueue(.object([
            "sessionUpdate": .string("tool_call_update"),
            "toolCallId": .string(id),
            "status": .string(isAllowed ? "in_progress" : "failed"),
        ]), agentID: identity.agentID)
        await writeSubAgentPresentation(sessionID: sessionID, epoch: epoch)
    }
}
