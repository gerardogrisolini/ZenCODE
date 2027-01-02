//
//  AgentCoreSessionRunner+SharedChatMention.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/12/26.
//
//  The live `@mentions` of the operator, from the line to the room: the one
//  path of every channel (the terminal, the macOS app, Telegram, and ACP). A
//  channel decides only when it reads a line and how it shows the outcome.
//

import Foundation

/// What became of a message the operator sent to the live shared chat.
public enum SharedChatOperatorDelivery: Sendable {
    /// The room has the message.
    case delivered(AgentSharedChat.Delivery)
    /// The agent it names is no longer active. Nothing was sent.
    case inactiveAgent
    /// The room did not take it.
    case failed(any Error)

    /// The answer to a message that was not delivered, `nil` for one that was.
    /// Without a line ending: each channel adds its own.
    public var failureMessage: String? {
        switch self {
        case .delivered:
            nil
        case .inactiveAgent:
            SharedChatMentionParser.inactiveAgentMessage
        case let .failed(error):
            SharedChatMentionParser.failureMessage(description: error.localizedDescription)
        }
    }
}

extension AgentCoreSessionRunner {
    /// Reads the live mention `line` starts with, by the handles of the agents
    /// that are active now in the room of `rootSessionID` (see
    /// ``SharedChatMentionParser/parse(from:readableHandles:)``).
    public func parseSharedChatMention(
        _ line: String,
        rootSessionID: String
    ) async -> SharedChatMentionParser.Parse {
        SharedChatMentionParser.parse(
            from: line,
            readableHandles: await sharedChatMentionHandles(rootSessionID: rootSessionID)
        )
    }

    /// Publishes `text` as the operator's message to `destination`, in the room
    /// of `rootSessionID`.
    ///
    /// The room accepts a display name as a direct identifier, an ambiguous
    /// fallback the operator's messages must not use: a direct destination has to
    /// name one active agent by its stable id
    /// (``AgentSharedChat/Destination/isCurrent(participants:)``).
    ///
    /// A channel that keeps something by the id of the message records it before
    /// the call, with a `messageID` of its own: the room wakes the coordinator
    /// before this returns.
    ///
    /// The coordinator can be addressed before the first prompt of the runner,
    /// also by a channel that loads no model at its start: the backend that holds
    /// the room is resolved here.
    public func deliverSharedChatMessage(
        _ text: String,
        to destination: AgentSharedChat.Destination,
        rootSessionID: String,
        messageID: UUID = UUID()
    ) async -> SharedChatOperatorDelivery {
        guard await destination.isCurrent(participants: {
            await sharedChatParticipants(rootSessionID: rootSessionID)
        }) else {
            return .inactiveAgent
        }
        do {
            try await backend?.prepareSharedChat()
            return .delivered(try await sendSharedChatMessage(
                text: text,
                destination: destination,
                rootSessionID: rootSessionID,
                messageID: messageID
            ))
        } catch {
            return .failed(error)
        }
    }

    /// ``deliverSharedChatMessage(_:to:rootSessionID:messageID:)``, or with an
    /// `instruction` a message for the running turn of the coordinator alone
    /// (``ChatSessionManagementRuntime/deliverSharedChatMessage(_:instruction:to:rootSessionID:messageID:)``).
    public func deliverSharedChatMessage(
        _ text: String,
        instruction: String?,
        to destination: AgentSharedChat.Destination,
        rootSessionID: String,
        messageID: UUID
    ) async -> SharedChatOperatorDelivery {
        guard let instruction else {
            return await deliverSharedChatMessage(
                text, to: destination, rootSessionID: rootSessionID, messageID: messageID
            )
        }
        // A turn that runs has a backend, so none is resolved here.
        guard destination == .coordinator, let backend else {
            return .failed(AgentSharedChat.Error.unavailable)
        }
        do {
            return .delivered(try await backend.sendSharedChatTurnMessage(
                text: text,
                instruction: instruction,
                rootSessionID: rootSessionID,
                messageID: messageID
            ))
        } catch {
            return .failed(error)
        }
    }

    /// See ``ChatSessionManagementRuntime/takeBackSharedChatMessage(id:rootSessionID:)``.
    public func takeBackSharedChatMessage(id: UUID, rootSessionID: String) async -> Bool {
        await backend?.takeBackSharedChatTurnMessage(id: id, rootSessionID: rootSessionID) ?? true
    }
}
