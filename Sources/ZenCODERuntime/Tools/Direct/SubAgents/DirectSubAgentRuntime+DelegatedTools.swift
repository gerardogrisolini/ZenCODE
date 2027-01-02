//
//  DirectSubAgentRuntime+DelegatedTools.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore

extension DirectSubAgentRuntime {
    /// Resolves the destination of an `agent.message` request sent by
    /// `senderID`, `nil` for the coordinator of `rootSessionID`.
    func sharedChatDestination(
        arguments: [String: JSONValue],
        senderID: String?,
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
            if senderID == nil {
                return .direct(try resolveMessageTargetIDs(
                    arguments: arguments,
                    rootSessionID: rootSessionID
                ))
            }
            throw DirectSubAgentRuntimeError.missingArgument("id or to")
        case "operator":
            return .operator
        case "coordinator":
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
    /// ``sharedChatDestination(arguments:senderID:rootSessionID:)``.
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

    /// The text of `toolCall` when the operator receives it
    /// (``isMessageToOperator(_:)``), and `nil` for any other call.
    static func messageToOperator(_ toolCall: DirectAgentToolCall) -> String? {
        guard isMessageToOperator(toolCall) else { return nil }
        return firstString(sharedChatTextKeys, in: normalizedToolRequest(for: toolCall).arguments)
    }

    /// The arguments of `agent.message` that may hold its text.
    static let sharedChatTextKeys = ["message", "prompt", "input"]

    /// Executes the root runtime's coordination surface on behalf of a child.
    /// The captured sender identifier supplies message identity, while list/get
    /// observe the agents of `rootSessionID` in the parent's graph instead of the
    /// child's empty one.
    ///
    /// A child gets `agent.list`, `agent.get`, and `agent.message`; any other
    /// tool, whatever alias names it, is an `unknownTool`.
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
            return listAgents(arguments: request.arguments, rootSessionID: rootSessionID)
        case "agent.get":
            return getAgents(arguments: request.arguments, rootSessionID: rootSessionID)
        case "agent.message":
            return try await messageSharedChat(
                arguments: request.arguments,
                rootSessionID: rootSessionID,
                parentAllowedToolNames: nil,
                senderIDOverride: senderID
            )
        default:
            throw DirectSubAgentRuntimeError.unknownTool(toolCall.name)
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
    ///
    /// The instructions of the turn messages come last, after all that a summary
    /// of the conversation keeps (``AgentSharedChat/transcript(inDeliveredPrompt:)``).
    static func inlineSharedChatDeliveryBlock(
        _ messages: [AgentSharedChat.TurnMessage]
    ) -> String {
        let instructions = messages.enumerated().compactMap { index, message in
            message.instruction.nilIfBlank.map { "About [message \(index + 1)]:\n\($0)" }
        }
        let context = instructions.isEmpty
            ? "" : "\n\n" + AgentSpokenContext.marked(instructions.joined(separator: "\n\n"))
        return """
        [Live chat messages received while you were working]
        \(AgentSharedChat.promptTranscript(for: messages.map(\.message)))

        \(AgentSharedChat.promptTrustBoundaryNote)
        These messages arrived during your current turn. Reply NOW through this chat using the `agent.message` tool: address a delegated agent by its `id`/`name`, use `to: "operator"` for the human operator, or use `to: "coordinator"` for the coordinator. Your ordinary output does not reach this chat, so a reply not sent via `agent.message` is never delivered. After replying, resume the work you were doing.\(context)
        """
    }
}
