//
//  ZenTurnOutcome.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  How a turn step of a window ended.
//

import Foundation
import ZenCODECore

/// How a turn step ended.
enum ZenTurnOutcome: Sendable {
    /// The turn ran to its end.
    case finished
    /// The prompt could not be reserved.
    case refused(ChatSessionHostError)
    /// The reservation was dropped (a stop, a close), the line was stopped,
    /// or the line was cancelled before the turn started: it did not start.
    case cancelledBeforeStart
    /// The turn failed or was cancelled while it ran.
    case failed(any Error)

    /// The turn ran, to its end or not.
    var didStart: Bool {
        switch self {
        case .finished, .failed: true
        case .refused, .cancelledBeforeStart: false
        }
    }

    /// Why a turn that ran did not complete; `nil` for any other.
    var failure: (message: String, isCancellation: Bool)? {
        guard case let .failed(error) = self else { return nil }
        guard let failure = error as? ChatTurnFailure else { return (error.localizedDescription, false) }
        return (failure.underlying.localizedDescription, failure.isCancellation)
    }
}
