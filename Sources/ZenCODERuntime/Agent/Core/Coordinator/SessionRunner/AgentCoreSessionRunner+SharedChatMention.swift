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
}
