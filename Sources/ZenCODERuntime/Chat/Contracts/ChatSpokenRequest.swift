//
//  ChatSpokenRequest.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 03/01/27.
//

import Foundation

/// What the user asked a chat session for by voice, through the model of a live
/// call.
///
/// The text was heard, not typed: a session never runs it as a slash command,
/// nor resolves mentions in it. Like all that is said in a call, it is never
/// logged.
public struct ChatSpokenRequest: Sendable, Hashable, Identifiable {
    /// Tells this request from the others, also once it waited behind them.
    public let id: UUID
    /// What the user wants, as the chat shows it.
    public let text: String
    /// For the turn that answers the request only: what was said since the
    /// previous request, and how to answer somebody who listens. The chat does
    /// not show it.
    public let turnInstruction: String

    public init(id: UUID = UUID(), text: String, turnInstruction: String) {
        self.id = id
        self.text = text
        self.turnInstruction = turnInstruction
    }
}

/// What a chat session did with a ``ChatSpokenRequest``.
public enum ChatSpokenRequestOutcome: Sendable, Hashable {
    /// A turn for the request starts now.
    case started
    /// The request waits for its turn, at `position` in the queue; the next one
    /// to start is at 1.
    case queued(position: Int)
    /// The turn that is running gets the request, as soon as the tool it runs
    /// ends. That turn answers it.
    case forwarded
    /// Nothing will be done. `reason` is one or more whole sentences for the
    /// user.
    case refused(reason: String)
}
