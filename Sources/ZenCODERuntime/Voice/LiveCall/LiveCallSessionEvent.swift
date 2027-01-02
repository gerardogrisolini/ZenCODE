//
//  LiveCallSessionEvent.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 03/01/27.
//

import Foundation

/// What happens in the session that a live call is about. Whoever observes the
/// session hands it to ``LiveCallController/receive(_:)``, in the order in which
/// it happens.
enum LiveCallSessionEvent: Sendable, Equatable {
    /// A turn started. `requestID` is the ``ChatSpokenRequest/id`` of the spoken
    /// request it runs, and `nil` for any other turn. A turn that was running
    /// before the call is told too, when the observation starts: the call does
    /// not pause while it works.
    case turnStarted(requestID: UUID?)
    /// The turn ended its work without reading a request that it was handed
    /// (``ChatSpokenRequestOutcome/forwarded``), so it does not answer it.
    /// `outcome` is what the session did with the request then. It comes before
    /// the ``finalAnswer(_:)`` of the turn. It also tells of a request that
    /// waited in the queue and was refused before its turn started, whatever the
    /// session does then.
    case requestReturned(requestID: UUID, outcome: ChatSpokenRequestOutcome)
    /// A whole text of the turn that is not its last one: the model went on
    /// working after it.
    case textBlock(String)
    /// A message of an agent to the user, in a turn or outside of one.
    case operatorMessage(String)
    /// The last text of the turn, which answers the user. It comes before
    /// ``turnEnded(_:)``, and its text was not a ``textBlock(_:)`` before.
    case finalAnswer(String)
    /// The user has to approve a call of the tool `toolName` on the screen.
    /// Nothing else of the call is told.
    case consentPending(toolName: String)
    /// Every ``turnStarted(requestID:)`` is followed by one of these.
    case turnEnded(TurnEnd)

    enum TurnEnd: Sendable, Equatable {
        case completed
        case stoppedByUser
        /// `reason` is what the chat shows.
        case failed(reason: String)
    }
}
