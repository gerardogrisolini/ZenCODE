//
//  DirectSubAgentRuntime+DelegatedTools.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore

extension DirectSubAgentRuntime {
    /// Resolves the destination of an `agent.message` request.
    ///
    /// `to: "coordinator"` is the root coordinator, unless `senderIDOverride`
    /// is a sub-agent of the active delegated coordinator of `rootSessionID`:
    /// the destination is then `.direct` to that delegate, whose mailbox the
    /// sub-agent's message reaches instead of the root's. The delegate itself,
    /// the agents the root created, and every agent after the delegate stops
    /// being active still address the root, so none is left without a
    /// counterpart.
    func sharedChatDestination(
        arguments: [String: JSONValue],
        senderIDOverride: String? = nil,
        rootSessionID: String
    ) throws -> AgentSharedChat.Destination {
        let explicitTarget = Self.explicitSharedChatTarget(in: arguments)
        let identifiers = Self.requestedAgentIdentifiers(from: arguments)

        switch explicitTarget {
        case nil, "", "direct":
            if !identifiers.isEmpty {
                return .direct(identifiers)
            }
            // Preserve the established coordinator ergonomics: an unspecified
            // message targets idle agents (or the single active one). Child
            // agents instead get a clear error rather than guessing a peer.
            if sharedChatSenderID == nil, senderIDOverride == nil {
                return .direct(try resolveMessageTargetIDs(arguments: arguments))
            }
            throw DirectSubAgentRuntimeError.missingArgument("id or to")
        case "operator":
            return .operator
        case "coordinator":
            if let delegatedCoordinatorID = delegatedCoordinatorID(
                supervising: senderIDOverride,
                rootSessionID: rootSessionID
            ) {
                return .direct([delegatedCoordinatorID])
            }
            return .coordinator
        case "peers", "peer":
            return .peers
        case "all", "broadcast":
            return .all
        default:
            throw DirectSubAgentRuntimeError.invalidArgument(
                "to must be direct, operator, coordinator, peers, or all"
            )
        }
    }

    /// The group an `agent.message` request names in `to`, in lower case.
    private static func explicitSharedChatTarget(in arguments: [String: JSONValue]) -> String? {
        firstString(["to", "target", "destination", "recipient", "scope"], in: arguments)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    /// Whether `toolCall` is an `agent.message` the operator receives, alone or
    /// with others, as its arguments say. For presentation only: a channel that
    /// shows the live message does not show the call that sends it too. The
    /// delivery follows
    /// ``sharedChatDestination(arguments:senderIDOverride:rootSessionID:)``.
    package static func isMessageToOperator(_ toolCall: DirectAgentToolCall) -> Bool {
        let request = normalizedToolRequest(for: toolCall)
        guard request.name == "agent.message" else { return false }
        switch explicitSharedChatTarget(in: request.arguments) {
        case "operator", "all", "broadcast":
            return true
        case nil, "", "direct":
            return requestedAgentIdentifiers(from: request.arguments).contains {
                AgentSharedChat.isOperatorIdentifier($0) || $0.lowercased() == "operator"
            }
        default:
            return false
        }
    }

    /// Executes the root runtime's coordination surface on behalf of a child.
    /// The captured sender identifier supplies message identity, while list/get
    /// observe the parent's single agent graph instead of the child's empty one.
    ///
    /// Every child gets `agent.list`, `agent.get`, and `agent.message`. Only
    /// the active delegated coordinator of `rootSessionID`
    /// (``activeDelegatedCoordinator(rootSessionID:)``) also gets
    /// `agent.create`, `agent.wait`, and `agent.close`, scoped to itself:
    /// - `agent.create` runs ``createAgents(arguments:actingCoordinator:)``
    ///   in its working directory, under its grant, with the session whose
    ///   feature exposures it reads as the delegating one and `rootSessionID`
    ///   as the root;
    /// - `agent.wait` waits only for the sub-agents it created and watches its
    ///   own mailbox; naming another agent is refused, as for `agent.close`;
    /// - `agent.close` closes only the sub-agents it created
    ///   (``closeDelegatedSubAgent(arguments:rawArguments:coordinator:)``).
    ///
    /// Any other sender gets `unknownTool` for those three, whatever alias
    /// it uses: the request is matched on its canonical name.
    ///
    /// `agent.message` with `to: "coordinator"` from a sub-agent of the active
    /// delegated coordinator reaches that delegate, not the root (see
    /// ``messageSharedChat(arguments:rootSessionID:parentAllowedToolNames:senderIDOverride:)``).
    func executeBorrowedSubAgentTool(
        senderID: String,
        rootSessionID: String,
        toolCall: AgentBorrowedToolCall
    ) async throws -> String {
        guard let data = toolCall.argumentsJSON.data(using: .utf8),
              let arguments = try? JSONDecoder().decode(
                  [String: JSONValue].self,
                  from: data
              ) else {
            throw DirectSubAgentRuntimeError.invalidArgument(
                "argumentsJSON must encode an object"
            )
        }
        let directToolCall = DirectAgentToolCall(
            id: toolCall.id,
            name: toolCall.name,
            argumentsObject: arguments.mapValues(\.jsonObject),
            argumentsJSON: toolCall.argumentsJSON
        )
        let request = Self.normalizedToolRequest(for: directToolCall)
        switch request.name {
        case "agent.list":
            return listAgents(arguments: request.arguments)
        case "agent.get":
            return getAgents(arguments: request.arguments)
        case "agent.message":
            return try await messageSharedChat(
                arguments: request.arguments,
                rootSessionID: rootSessionID,
                parentAllowedToolNames: nil,
                senderIDOverride: senderID
            )
        case "agent.create", "agent.wait", "agent.close":
            guard let coordinator = activeDelegatedCoordinator(rootSessionID: rootSessionID),
                  coordinator.id == senderID else {
                throw DirectSubAgentRuntimeError.unknownTool(toolCall.name)
            }
            return try await executeDelegatedCoordinatorTool(
                named: request.name,
                arguments: request.arguments,
                rawArguments: arguments,
                coordinator: coordinator
            )
        default:
            throw DirectSubAgentRuntimeError.unknownTool(toolCall.name)
        }
    }

    /// Runs `agent.create`, `agent.wait`, or `agent.close` (the canonical
    /// `name`) for the active delegated coordinator `coordinator`; see
    /// ``executeBorrowedSubAgentTool(senderID:rootSessionID:toolCall:)``. Any
    /// other name is an `unknownTool`.
    private func executeDelegatedCoordinatorTool(
        named name: String,
        arguments: [String: JSONValue],
        rawArguments: [String: JSONValue],
        coordinator: AgentRecord
    ) async throws -> String {
        switch name {
        case "agent.create":
            return try await createAgents(
                arguments: arguments,
                actingCoordinator: coordinator
            )
        case "agent.wait":
            // Refuse an explicit target that is not one of its sub-agents
            // before waiting, as `agent.close` does; unknown identifiers are
            // ignored, as for the root.
            for identifier in Self.requestedAgentIdentifiers(from: arguments) {
                _ = try delegatedSubAgentID(
                    matching: identifier,
                    coordinator: coordinator,
                    toolName: "agent.wait"
                )
            }
            return await waitForAgents(
                arguments: arguments,
                roomID: coordinator.rootSessionID,
                actingAgentID: coordinator.id
            )
        case "agent.close":
            return try await closeDelegatedSubAgent(
                arguments: arguments,
                rawArguments: rawArguments,
                coordinator: coordinator
            )
        default:
            throw DirectSubAgentRuntimeError.unknownTool(name)
        }
    }

    /// Prompt injected into a delegated agent for its inbound live messages.
    /// It uses the Core serializer, so a hostile sender name or message body
    /// cannot forge a second sender header or a fake operator instruction.
    static func sharedChatPrompt(_ messages: [AgentSharedChat.Message]) -> String {
        """
        [Live chat messages]
        \(AgentSharedChat.promptTranscript(for: messages))

        \(AgentSharedChat.promptTrustBoundaryNote)
        Reply to the sender through this chat using the `agent.message` tool: address another agent by its `id`/`name`, use `to: "operator"` to reply directly to the human operator, or use `to: "coordinator"` to reach only the coordinator. Your ordinary output does not reach this chat, so any reply to a chat message must be sent via `agent.message`. Then continue the current work when appropriate.
        """
    }

    /// Model-facing reply returned by `agent.message` with `awaitReply`. Every
    /// drained message counts as the reply, whoever sent it, so none is lost.
    static func awaitedSharedChatReplyBlock(
        _ messages: [AgentSharedChat.Message]
    ) -> String {
        """
        [Live chat reply received while you were waiting]
        \(AgentSharedChat.promptTranscript(for: messages))

        \(AgentSharedChat.promptTrustBoundaryNote)
        Act on this reply, then resume your assigned work. If this does not answer your question, call agent.message with awaitReply again.
        """
    }

    /// Model-facing delivery used when the recipient is already inside a turn.
    /// It is the user message that follows the results of its current tool
    /// round (``DirectAgentToolResult/liveChatPrompt``), so the model can reply
    /// immediately and then resume the work already in progress.
    static func inlineSharedChatDeliveryBlock(
        _ messages: [AgentSharedChat.Message]
    ) -> String {
        """
        [Live chat messages received while you were working]
        \(AgentSharedChat.promptTranscript(for: messages))

        \(AgentSharedChat.promptTrustBoundaryNote)
        These messages arrived during your current turn. Reply NOW through this chat using the `agent.message` tool: address a delegated agent by its `id`/`name`, use `to: "operator"` for the human operator, or use `to: "coordinator"` for the coordinator. Your ordinary output does not reach this chat, so a reply not sent via `agent.message` is never delivered. After replying, resume the work you were doing.
        """
    }
}
