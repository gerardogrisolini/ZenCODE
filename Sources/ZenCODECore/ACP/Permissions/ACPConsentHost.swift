//
//  ACPConsentHost.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// ACP implementation of the consent host: asks the client with a
/// `session/request_permission` request and maps the selected option.
///
/// The client renders its own UI, so dialogs are not serialized here. The client
/// also decides the approvals (``ChatChannelCapabilities/clientOwnedApprovals``):
/// it is asked every gated call and answers from its own list, when it keeps one
/// as Xcode does, or by asking the operator. `permissions.json` has no part in
/// it.
///
/// A permission never changes the description of a tool call the client
/// already shows: its `toolCall` is a `ToolCallUpdate` the client merges into
/// the row of the same `toolCallId`, and the completion of the call does not
/// repeat the title, the locations, or the `rawInput` the row was presented
/// with, so a value written here would stay for good. The request then carries
/// the `status` the client shows while it waits and the text of the consent
/// (``permissionText(for:)``) alone. Only a call the client does not know is
/// described by the request itself: the id, the readable title, the workspace,
/// the operation the runtime described for consent, and the consent text.
///
/// Neither form carries a `kind`: the call keeps the kind of the `tool_call`
/// that announced it (``ACPToolKind``).
///
/// The host of an ACP session knows the client through ``presentation``: it
/// announces a delegated agent's call the client does not have yet with a
/// `tool_call` before asking (``delegatedToolCallAnnouncement(for:)``, which
/// claims no file of the project), so the request that follows finds it known
/// and asks the consent alone, and it gives the announced call the state the
/// answer implies afterwards (see `ACPDelegatedPermissionToolCalls.swift`).
/// The root session's own calls are known through the registry of the prompt
/// that shows them (``ZenCODEACPBridge/clientKnowsPermissionToolCall(_:)``).
/// The broker's own host, which asks only for a session no slot runs, has no
/// presentation and always describes the call on its own.
///
/// The above is the request of an ACP v1 connection. A v2 request has a shape
/// of its own (see `ACPConsentHost+V2.swift`); what it asks, what it remembers,
/// and what surrounds it are the same.
struct ACPConsentHost: ChatInteractionHost {
    let writer: ACPWriter
    private let presentation: ACPPermissionPresentation?

    init(writer: ACPWriter, presentation: ACPPermissionPresentation? = nil) {
        self.writer = writer
        self.presentation = presentation
    }

    var capabilities: ChatChannelCapabilities {
        [.toolConsent, .clientOwnedApprovals]
    }

    func requestToolConsent(
        _ request: AgentToolAuthorizationRequest
    ) async -> ChatConsentDecision? {
        // A cancelled request is never written (see `ACPWriter.request`), so
        // there is no call to announce either.
        guard !Task.isCancelled else { return nil }
        await presentation?.announce(request)
        var target = ACPPermissionTarget(root: request)
        if let presentation {
            // An agent that is gone asks nothing.
            guard let route = await presentation.route(request) else { return nil }
            target = route
        }
        let clientKnowsCall = await presentation?.knowsToolCall(request) ?? false
        let decision = await askClient(request, clientKnowsCall: clientKnowsCall, target: target)
        await presentation?.settle(request, decision)
        return decision
    }

    private func askClient(
        _ request: AgentToolAuthorizationRequest,
        clientKnowsCall: Bool,
        target: ACPPermissionTarget
    ) async -> ChatConsentDecision? {
        // The version is read now: the host can be older than `initialize`.
        guard await writer.protocolVersion == .v1 else {
            return await askClientV2(request, clientKnowsCall: clientKnowsCall, target: target)
        }
        let result: JSONValue?
        do {
            result = try await writer.request(
                method: "session/request_permission",
                params: JSONValue.acpValue(from: Self.permissionParams(
                    for: request,
                    clientKnowsCall: clientKnowsCall,
                    target: target
                ))
            )
        } catch {
            return nil
        }
        // The client answers what a child session asked also after its work was
        // cancelled, and that answer permits nothing any more.
        guard target.namesAgent || !Task.isCancelled else { return nil }

        switch Self.permissionOutcome(from: result) {
        case let .option(optionID):
            switch optionID {
            case "allow_once":
                return .allowOnce
            case "allow_always":
                return .allowAlways
            case "reject_always":
                return .denyAlways
            default:
                return .denyOnce
            }
        case .cancelled:
            // The operator dismissed the request: no decision, never a refusal
            // the model would read as the operator saying no.
            return nil
        case .unknown:
            // A reply the agent cannot read is not evidence of consent.
            return .denyOnce
        }
    }

    /// The `session/request_permission` params. The `toolCall` carries
    /// standard ACP v1 fields only (no `_meta` and no `kind`), with
    /// `status: pending` and the text of the consent
    /// (``permissionText(for:)``) as its content.
    ///
    /// When the client already shows the call (`clientKnowsCall`) the
    /// `toolCall` is its id alone: the row keeps the title, the locations, and
    /// the `rawInput` it was presented with. When it does not, the request
    /// describes the call on its own
    /// (``selfDescribingToolCallFields(for:)``), the way the `tool_call` that
    /// announces a delegated call does.
    ///
    /// The session and the call are the ones of `target`: the root session's,
    /// unless the agent that asks has a child session of its own.
    static func permissionParams(
        for request: AgentToolAuthorizationRequest,
        clientKnowsCall: Bool,
        target: ACPPermissionTarget? = nil
    ) -> [String: Any] {
        let target = target ?? ACPPermissionTarget(root: request)
        var toolCall = clientKnowsCall
            ? consentOnlyToolCallFields(for: request, target: target)
            : selfDescribingToolCallFields(for: request, target: target)
        toolCall["status"] = "pending"
        toolCall["content"] = [
            [
                "type": "content",
                "content": [
                    "type": "text",
                    "text": permissionText(for: request, namesAgent: target.namesAgent)
                ]
            ]
        ]
        return [
            "sessionId": target.sessionID,
            "options": [
                [
                    "optionId": "allow_once",
                    "name": "Allow Once",
                    "kind": "allow_once"
                ],
                [
                    "optionId": "allow_always",
                    "name": "Allow Always",
                    "kind": "allow_always"
                ],
                [
                    "optionId": "reject_once",
                    "name": "Reject",
                    "kind": "reject_once"
                ],
                [
                    "optionId": "reject_always",
                    "name": "Reject Always",
                    "kind": "reject_always"
                ]
            ],
            "toolCall": toolCall
        ]
    }

    /// The `tool_call` that announces the call of a delegated `request` right
    /// before its permission request: the fields that describe the call on its
    /// own (id, title, locations, `rawInput`), the programmatic tool `name`,
    /// `status: pending`, no content yet, as a call starts, and the kind the
    /// request implies: `execute` for an execution request, `other` for any
    /// other one. From then on the client knows the call, so the permission
    /// that follows carries the consent alone.
    ///
    /// The announcement claims no changed file, because the consent host knows
    /// the operation but not the files it will touch: an `edit` without those
    /// locations would leave the client with an artifact it cannot complete.
    /// For a destructive request, the consent host knows the working directory
    /// but not a target file either, so it announces `other` without locations
    /// rather than presenting (for example) a push as deleting the workspace.
    ///
    /// `target` is where the request goes: the root session, unless the agent
    /// has a child session of its own.
    static func delegatedToolCallAnnouncement(
        for request: AgentToolAuthorizationRequest,
        target: ACPPermissionTarget? = nil
    ) -> [String: Any] {
        var update = selfDescribingToolCallFields(for: request, target: target)
        update["sessionUpdate"] = "tool_call"
        update["name"] = request.toolName
        let kind: ACPToolKind = request.kind == "execute" ? .execute : .other
        update["kind"] = kind.rawValue
        update["status"] = "pending"
        update["content"] = [Any]()
        if request.kind == "destructive" {
            update["locations"] = [Any]()
        }
        return update
    }

    /// The ACP id of the tool call `request` is about: the agent and the call
    /// for a delegated agent (``ZenCODEACPBridge/delegatedToolCallID(agentID:toolCallID:)``),
    /// the call's own id otherwise.
    static func toolCallID(for request: AgentToolAuthorizationRequest) -> String {
        guard let identity = request.delegatedIdentity else { return request.toolCallID }
        return ZenCODEACPBridge.delegatedToolCallID(
            agentID: identity.agentID,
            toolCallID: request.toolCallID
        )
    }

    /// The `toolCall` of a permission for a call the client already shows: the
    /// id alone, so the request reaches the row without changing any of its
    /// fields.
    static func consentOnlyToolCallFields(
        for request: AgentToolAuthorizationRequest,
        target: ACPPermissionTarget? = nil
    ) -> [String: Any] {
        [
            "toolCallId": target?.toolCallID ?? toolCallID(for: request)
        ]
    }

    /// The fields that describe the call of `request` on its own: the id, the
    /// readable title, the workspace as its location, and the operation the
    /// runtime described for consent. The permission of a call the client does
    /// not know and the `tool_call` that announces it share them. No `kind`:
    /// the call keeps the one it was announced with.
    static func selfDescribingToolCallFields(
        for request: AgentToolAuthorizationRequest,
        target: ACPPermissionTarget? = nil
    ) -> [String: Any] {
        [
            "toolCallId": target?.toolCallID ?? toolCallID(for: request),
            "title": permissionTitle(for: request, namesAgent: target?.namesAgent ?? true),
            "locations": [
                [
                    "path": request.workingDirectory
                ]
            ],
            "rawInput": rawInput(for: request)
        ]
    }

    /// `rawInput` is `command`, `workingDirectory`, and a `description` of the
    /// operation. The request does not carry the arguments of the original
    /// tool call, so for a tool other than the shell `command` is the operation
    /// the runtime described for consent (for instance `delete -r /tmp/x`),
    /// and `description` names that operation instead of a shell command.
    private static func rawInput(for request: AgentToolAuthorizationRequest) -> [String: Any] {
        [
            "command": request.command,
            "description": rawInputDescription(for: request),
            "workingDirectory": request.workingDirectory
        ]
    }

    /// What `rawInput.description` says the call does, the way the other
    /// channels describe it: a shell command (`Run shell command in <dir>`), or
    /// the request's own readable title for every other request
    /// (`Delete /tmp/x in <dir>`).
    private static func rawInputDescription(
        for request: AgentToolAuthorizationRequest
    ) -> String {
        let operation = isShellCommand(request) ? "Run shell command" : request.titleWithoutDelegatedAgent
        return "\(operation) in \(request.workingDirectory)"
    }

    /// The requests whose operation is the shell command they carry, which
    /// the title and the `description` of the `rawInput` show as such.
    static func isShellCommand(_ request: AgentToolAuthorizationRequest) -> Bool {
        request.kind == "execute" && request.command.nilIfBlank != nil
    }

    /// The readable title of the self-describing form, which names the tool as
    /// the title of every tool call does: the tool and the bare command for a
    /// shell command (`local.exec git diff --check HEAD`), the tool and the
    /// request's own readable title otherwise (`local.delete: Delete /x`), the
    /// title alone when it already starts with the tool's name, and, for a
    /// delegated agent's request, the agent first, as its tool calls are
    /// titled (`[agent Worker] local.exec swift build`), unless its own session
    /// asks (`namesAgent`).
    private static func permissionTitle(for request: AgentToolAuthorizationRequest, namesAgent: Bool) -> String {
        let isShellCommand = isShellCommand(request)
        let operation = isShellCommand ? request.command : request.titleWithoutDelegatedAgent
        let title: String
        if let toolName = request.toolName.nilIfBlank, !operation.hasPrefix(toolName) {
            title = isShellCommand ? "\(toolName) \(operation)" : "\(toolName): \(operation)"
        } else {
            title = operation
        }
        guard namesAgent, let identity = request.delegatedIdentity else { return title }
        return ACPToolCallPresentation.delegatedTitle(
            agentName: request.delegatedAgentName?.nilIfBlank ?? identity.agentID,
            title: title
        )
    }

    /// The text of the request: the delegated agent that asks, when one does and
    /// the session does not say it (`namesAgent`), then the directory and the
    /// command.
    static func permissionText(for request: AgentToolAuthorizationRequest, namesAgent: Bool = true) -> String {
        let operation = """
        Directory:
        \(request.workingDirectory)

        Command:
        \(request.command)
        """
        guard namesAgent, let identity = request.delegatedIdentity else { return operation }
        let agent = request.delegatedAgentName?.nilIfBlank ?? identity.agentID
        return "Requested by \(agent)\n\n" + operation
    }

    /// The selected option ID of a permission reply, or `nil` when the reply
    /// names none (a cancellation among them).
    static func permissionOptionID(from result: JSONValue?) -> String? {
        if case let .option(optionID) = permissionOutcome(from: result) {
            return optionID
        }
        return nil
    }

    /// What a permission reply says: the option the operator chose, an explicit
    /// cancellation, or a reply the agent cannot read.
    enum PermissionOutcome: Equatable {
        case option(String)
        /// The client answered the request with a cancellation outcome.
        case cancelled
        /// No option and no cancellation: malformed or empty.
        case unknown
    }

    /// Reads a permission reply, keeping the cancellation ACP defines apart
    /// from a reply that names no option: the first is the operator dismissing
    /// the request, the second is a reply the agent cannot trust.
    static func permissionOutcome(from result: JSONValue?) -> PermissionOutcome {
        guard let object = result?.objectValue else {
            return result?.acpStringValue.map { .option($0) } ?? .unknown
        }
        // Cancellation wins over contradictory legacy selection fields.
        let outcomes = [
            object["outcome"],
            object["outcome"]?.objectValue?["outcome"],
            object["selected"]?.objectValue?["outcome"],
        ]
        if outcomes.contains(where: { $0?.acpStringValue == "cancelled" }) {
            return .cancelled
        }
        if let optionID = selectedOptionID(in: object)
            ?? object["outcome"]?.objectValue.flatMap({ selectedOptionID(in: $0) })
            ?? object["selected"]?.objectValue.flatMap({ selectedOptionID(in: $0) }) {
            return .option(optionID)
        }
        return .unknown
    }

    private static func selectedOptionID(in object: [String: JSONValue]) -> String? {
        object["optionId"]?.acpStringValue
            ?? object["optionID"]?.acpStringValue
            ?? object["option_id"]?.acpStringValue
            ?? object["confirmKey"]?.acpStringValue
            ?? object["confirm_key"]?.acpStringValue
    }
}
