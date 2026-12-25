//
//  ZenLineStop.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The stop of one exclusive line of a window, and the turn it runs.
//

import Foundation
import Synchronization

/// The stop of one exclusive line, shared by ``ZenWindowSession/stop()``
/// (main actor) and the turn step (chat actor). The stop sets it before it
/// suspends and the step reads it in the same check as the reservation, so
/// a stop that lands before the prompt is even reserved still keeps the
/// line's turn from starting.
///
/// It also names the turn the line runs now, so a stop that asked first
/// applies to that turn only, never to a later one.
final class ZenLineStop: Sendable {
    private struct State {
        var requested = false
        var turn: UUID?
        var promptID: UUID?
    }

    private let state = Mutex(State())

    /// The operator stopped the line.
    var isRequested: Bool {
        state.withLock { $0.requested }
    }

    func request() {
        state.withLock { $0.requested = true }
    }

    /// The turn the line runs now; `nil` while it runs none.
    var turn: UUID? {
        state.withLock { $0.turn }
    }

    /// The line starts a turn.
    func beginTurn() {
        state.withLock {
            $0.turn = UUID()
            $0.promptID = nil
        }
    }

    /// The turn reserved `promptID`.
    func turnDidReserve(_ promptID: UUID) {
        state.withLock { $0.promptID = promptID }
    }

    /// The turn of the line ended.
    func endTurn() {
        state.withLock {
            $0.turn = nil
            $0.promptID = nil
        }
    }

    /// The prompt the turn `turn` reserved, while the line still runs it.
    func promptID(of turn: UUID) -> UUID? {
        state.withLock { $0.turn == turn ? $0.promptID : nil }
    }
}
