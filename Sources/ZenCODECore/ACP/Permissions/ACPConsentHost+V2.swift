//
//  ACPConsentHost+V2.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  The permission request of an ACP v2 connection. The text of the consent is
//  the request's own `title` and `description`: the client applies the
//  `toolCall` of a subject as an update of the call, so a text written there
//  would replace what the call shows.
//
//  A shell command is the `subject` of type `command`: the client is given the
//  command the shell runs and the directory it runs in as fields of their own,
//  whatever the row of the call shows (the tool of a feature that runs a
//  command shows its arguments), and the row is not updated at all: it was
//  announced `pending`, which is what it is while the operator decides. Every
//  other operation is the `tool_call` it belongs to.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension ACPConsentHost {
    /// One option of a v2 request. Its id is also its `kind`.
    struct PermissionOptionV2: Equatable {
        let id: String
        let name: String
        let decision: ChatConsentDecision
    }

    /// Asks a v2 client. `nil`, which is no decision, when the request is
    /// cancelled, by the client or by the agent, or gets no answer.
    func askClientV2(
        _ request: AgentToolAuthorizationRequest,
        clientKnowsCall: Bool,
        target: ACPPermissionTarget
    ) async -> ChatConsentDecision? {
        let result: JSONValue?
        do {
            result = try await writer.request(
                method: "session/request_permission",
                params: JSONValue.acpValue(from: Self.permissionParamsV2(
                    for: request,
                    clientKnowsCall: clientKnowsCall,
                    target: target
                ))
            )
        } catch {
            return nil
        }
        // An answer the agent reads after it gave the request up decides
        // nothing, even when it was on its way before the cancellation.
        guard !Task.isCancelled else { return nil }
        return Self.permissionDecisionV2(from: result, offered: Self.permissionOptionsV2(for: request))
    }

    /// The `session/request_permission` params of a v2 connection, for the
    /// session and the call of `target`: the root session's, unless the agent
    /// that asks has a child session of its own.
    static func permissionParamsV2(
        for request: AgentToolAuthorizationRequest,
        clientKnowsCall: Bool,
        target: ACPPermissionTarget? = nil
    ) -> [String: Any] {
        let target = target ?? ACPPermissionTarget(root: request)
        return [
            "sessionId": target.sessionID,
            "title": permissionPromptTitle(for: request, namesAgent: target.namesAgent),
            "description": permissionDescription(for: request, namesAgent: target.namesAgent),
            "subject": permissionSubject(for: request, clientKnowsCall: clientKnowsCall, target: target),
            "options": permissionOptionsV2(for: request).map { option in
                ["optionId": option.id, "name": option.name, "kind": option.id]
            }
        ]
    }

    /// The options of a v2 request, in display order. The name of an "always"
    /// says what the choice will cover, which is not the same for the two
    /// (``LocalExecPermissionPolicy/alwaysGrant(for:)`` and the rejection key
    /// of `ChatToolConsentAuthorizer`). Both last as long as the session. An
    /// approval covers each program of the command, or the exact operation, in
    /// every folder and for every agent. A rejection holds in the folder and for
    /// the agent that asked, and covers a command that runs the same programs,
    /// or the exact operation.
    static func permissionOptionsV2(for request: AgentToolAuthorizationRequest) -> [PermissionOptionV2] {
        let allowed: String
        let rejected: String
        switch LocalExecPermissionPolicy.alwaysGrant(for: request) {
        case let .executables(identities):
            let programs = identities.count == 1 ? "program" : "programs"
            allowed = "\(identities.count == 1 ? "this" : "these") \(programs), any arguments, any folder, for this session"
            rejected = "the same \(programs)"
        case .operation:
            allowed = "this exact operation in any folder, for this session"
            rejected = "this exact operation"
        }
        let rejectionScope = request.delegatedIdentity == nil ? "folder and session" : "agent, folder and session"
        return [
            PermissionOptionV2(id: "allow_once", name: "Allow Once", decision: .allowOnce),
            PermissionOptionV2(id: "allow_always", name: "Always allow \(allowed)", decision: .allowAlways),
            PermissionOptionV2(id: "reject_once", name: "Reject", decision: .denyOnce),
            PermissionOptionV2(
                id: "reject_always",
                name: "Reject \(rejected) for this \(rejectionScope)",
                decision: .denyAlways
            )
        ]
    }

    /// Reads the answer of a v2 request. Only an outcome `selected` that names
    /// one of the `offered` options decides; `cancelled` is no decision; any
    /// other answer refuses this call alone, and never approves it.
    static func permissionDecisionV2(
        from result: JSONValue?,
        offered: [PermissionOptionV2]
    ) -> ChatConsentDecision? {
        let outcome = result?.objectValue?["outcome"]?.objectValue
        switch outcome?["outcome"]?.acpStringValue {
        case "cancelled":
            return nil
        case "selected":
            let optionID = outcome?["optionId"]?.acpStringValue
            return offered.first { $0.id == optionID }?.decision ?? .denyOnce
        default:
            return .denyOnce
        }
    }

    /// The `title`: the request's own readable title on one line, after the
    /// delegated agent that asks, when one does and its session does not say it.
    private static func permissionPromptTitle(
        for request: AgentToolAuthorizationRequest,
        namesAgent: Bool
    ) -> String {
        let title = (request.titleWithoutDelegatedAgent.nilIfBlank
            ?? request.toolName.nilIfBlank
            ?? "Permission required")
            .split(whereSeparator: \.isNewline)
            .joined(separator: " ")
        guard namesAgent, let identity = request.delegatedIdentity else { return title }
        return ACPToolCallPresentation.delegatedTitle(
            agentName: request.delegatedAgentName?.nilIfBlank ?? identity.agentID,
            title: title
        )
    }

    /// The `description`, which is Markdown: the text of the consent as it is,
    /// in a code block whose fence no run of backticks of the text closes.
    private static func permissionDescription(
        for request: AgentToolAuthorizationRequest,
        namesAgent: Bool
    ) -> String {
        let text = permissionText(for: request, namesAgent: namesAgent)
        var longestRun = 0
        var run = 0
        for character in text {
            run = character == "`" ? run + 1 : 0
            longestRun = max(longestRun, run)
        }
        let fence = String(repeating: "`", count: max(3, longestRun + 1))
        return "\(fence)text\n\(text)\n\(fence)"
    }

    /// The `subject`: the command of a shell request whose directory is
    /// absolute, as the schema requires; the tool call otherwise, with its
    /// state alone when the client shows it, and described as ``ACPConsentHost``
    /// describes it when it does not.
    private static func permissionSubject(
        for request: AgentToolAuthorizationRequest,
        clientKnowsCall: Bool,
        target: ACPPermissionTarget
    ) -> [String: Any] {
        if isShellCommand(request), (request.workingDirectory as NSString).isAbsolutePath {
            var subject: [String: Any] = [
                "type": "command",
                "command": request.command,
                "cwd": request.workingDirectory
            ]
            subject["toolCallId"] = target.toolCallID.nilIfBlank
            return subject
        }
        var toolCall = clientKnowsCall
            ? consentOnlyToolCallFields(for: request, target: target)
            : selfDescribingToolCallFields(for: request, target: target)
        toolCall["status"] = "pending"
        return ["type": "tool_call", "toolCall": toolCall]
    }
}
