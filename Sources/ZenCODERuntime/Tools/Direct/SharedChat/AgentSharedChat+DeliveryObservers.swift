//
//  AgentSharedChat+DeliveryObservers.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import Synchronization

extension AgentSharedChat {
    /// Observers of mailbox deliveries, by participant identifier. It only
    /// shortens waits: an observer is told that a message reached a mailbox,
    /// never what it holds, and every wait still re-reads the mailbox and
    /// keeps polling as its fallback. Delivery itself and the mailbox's
    /// single destructive owner are unchanged.
    final class DeliverySignal: Sendable {
        private struct Observer: Sendable {
            let participantID: String
            let callback: @Sendable () -> Void
        }

        private let observers = Mutex<[UUID: Observer]>([:])

        /// Calls `callback` after each delivery to the mailbox of
        /// `participantID`, until ``cancel(_:)`` is called with the returned
        /// token. The callback runs after the delivery is committed, on the
        /// delivering actor: it must only schedule work.
        func observe(
            participantID: String,
            _ callback: @escaping @Sendable () -> Void
        ) -> UUID {
            let token = UUID()
            observers.withLock {
                $0[token] = Observer(participantID: participantID, callback: callback)
            }
            return token
        }

        func cancel(_ token: UUID) {
            _ = observers.withLock { $0.removeValue(forKey: token) }
        }

        func notify(recipientIDs: [String]) {
            let callbacks = observers.withLock { observers -> [@Sendable () -> Void] in
                guard !observers.isEmpty else { return [] }
                return observers.values
                    .filter { recipientIDs.contains($0.participantID) }
                    .map(\.callback)
            }
            for callback in callbacks {
                callback()
            }
        }
    }
}
