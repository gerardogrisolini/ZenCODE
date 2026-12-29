//
//  SessionToolWatch.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  What is news of a session that another one guides: the turns that end, the
//  requests that open, and the messages to the user. What each one says is in
//  `SessionToolNoticeText`.
//

import Foundation

/// The end of a turn of a guided session.
public struct SessionToolTurnEnd: Sendable {
    /// `nil` when the turn ended before the model was asked.
    public let outcome: DirectAgentTurnOutcome?
    public let answer: String?
    /// Certain; a turn stops for other reasons too.
    public let isStoppedByUser: Bool

    /// `nil` when `snapshot` does not show the end of the turn `id`.
    fileprivate init?(of id: Int, in snapshot: ChatSessionSnapshot, isStoppedByUser: Bool) {
        self.isStoppedByUser = isStoppedByUser
        let phases = snapshot.log.reversed().lazy
            .filter { $0.turnID == id }
            .compactMap { if case let .turnPhase(phase) = $0.kind { phase } else { nil } }
        guard phases.contains(.finishing) else { return nil }
        outcome = phases.compactMap { if case let .ended(outcome) = $0 { outcome } else { nil } }.first
        answer = snapshot.transcript.reversed().lazy
            .filter { $0.turnID == id }
            .compactMap { if case let .assistantText(text) = $0.kind { text } else { nil } }
            .first
    }
}

/// What a guided session already showed: only what follows is news.
public struct SessionToolWatch: Sendable {
    /// Something that happened in the session.
    public enum News: Sendable {
        case turnEnded(SessionToolTurnEnd)
        case request(ChatPendingRequest)
        /// A message to the operator in the shared chat.
        case message(AgentSharedChat.Message)
    }

    private var epoch: UInt64?
    /// The latest turn that ended.
    private var endedTurnID = 0
    private var requestIDs: Set<UUID> = []
    private var messageIDs: Set<UUID> = []
    private let start = Date()
    /// The turn the guiding session stops: its end is no news.
    private var stoppedTurnID: Int?
    private var userStoppedTurnID: Int?

    /// Starts from `snapshot`: the end of the turn it runs is news.
    public init(_ snapshot: ChatSessionSnapshot?) {
        guard let snapshot else { return }
        epoch = snapshot.epoch
        if let turnID = snapshot.turn.turnID {
            endedTurnID = snapshot.turn.isGenerating ? turnID - 1 : turnID
        }
        requestIDs = Set(snapshot.pendingRequests.map(\.id))
    }

    /// The guiding session is about to stop the turn that `snapshot` shows.
    public mutating func controllerStopsTurn(of snapshot: ChatSessionSnapshot?) {
        if let turn = snapshot?.turn, turn.isGenerating {
            stoppedTurnID = turn.turnID
        }
    }

    /// The user is about to stop the turn that `snapshot` shows.
    public mutating func userStopsTurn(of snapshot: ChatSessionSnapshot?) {
        if let turn = snapshot?.turn, turn.isGenerating {
            userStoppedTurnID = turn.turnID
        }
    }

    /// The turn that ended and the requests that opened since the last call.
    /// Called for every streamed token too.
    public mutating func news(in snapshot: ChatSessionSnapshot) -> [News] {
        if epoch != snapshot.epoch {
            // A new session in the slot numbers its turns from 1.
            epoch = snapshot.epoch
            endedTurnID = 0
            stoppedTurnID = nil
            userStoppedTurnID = nil
        }
        var news: [News] = []
        if let turnID = snapshot.turn.turnID {
            // The next turn may have started since the last snapshot.
            let ended = snapshot.turn.isGenerating ? turnID - 1 : turnID
            if ended > endedTurnID {
                endedTurnID = ended
                if let end = SessionToolTurnEnd(of: ended, in: snapshot, isStoppedByUser: ended == userStoppedTurnID),
                   ended != stoppedTurnID || end.outcome?.status == .completed {
                    news.append(.turnEnded(end))
                }
            }
        }
        for request in snapshot.pendingRequests where !requestIDs.contains(request.id) {
            requestIDs.insert(request.id)
            news.append(.request(request))
        }
        return news
    }

    /// Those of `messages` that someone wrote to the operator since the watch
    /// started, each once: a room that is observed again sends its old ones too.
    public mutating func news(in messages: [AgentSharedChat.Message]) -> [News] {
        messages.filter { message in
            message.sentAt >= start && message.sender.kind != .operator
                && message.recipientIDs.contains(where: AgentSharedChat.isOperatorIdentifier)
                && messageIDs.insert(message.id).inserted
        }.map(News.message)
    }
}
