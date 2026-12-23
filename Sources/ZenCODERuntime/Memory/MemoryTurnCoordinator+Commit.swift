//
//  MemoryTurnCoordinator+Commit.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 23/12/26.
//
//  The last step of a recall: the block and the maintenance it justifies.
//

import Foundation
import Synchronization

extension MemoryTurnCoordinator {
    /// Builds the block of `selection`, whose text with its notes is
    /// `annotated`, and records the maintenance of the entries whose text is in
    /// it. `nil` when the store failed: as for a failed retrieval, the turn gets
    /// no block, and nothing is recorded for it.
    ///
    /// The commit is cancelled when `bound` expires first, typically because
    /// another process holds the graph's lock: the selection was not confirmed
    /// under that lock, so the result is `nil` and nothing is recorded. A commit
    /// that had already confirmed it (its save is still running) delivers that
    /// block, the one its maintenance is about.
    static func committing(
        _ selection: MemoryGraphStore.RecallSelection,
        annotated: String,
        in store: MemoryGraphStore,
        within bound: Duration
    ) async -> MemoryRecallDelivery? {
        // Read and built here: the closure below runs under the file lock.
        let budget = MemoryAutomationSettings.recallBudgetCharacters
        let prepared = formattedDelivery(annotated, budgetCharacters: budget)
        let raw = selection.text
        let revalidated = RevalidatedDelivery()
        let outcome = await racingDeadline(
            local: bound,
            semantic: bound,
            store: { store },
            operation: { store in
                try await store.commitRecall(selection) { current in
                    let delivery = current == raw ? prepared : formattedDelivery(
                        applyingNotes(of: annotated, from: raw, to: current),
                        budgetCharacters: budget
                    )
                    revalidated.value.withLock { $0 = delivery }
                    return delivery
                }
            },
            fallback: { _ in nil }
        )
        switch outcome.resolution {
        case .completed:
            return outcome.value
        case .failed:
            return nil
        case .deadline:
            // The race has cancelled the commit by now: one that has not built
            // its delivery yet will not record anything.
            return revalidated.value.withLock { $0 }
        }
    }

    /// The delivery a commit built from the selection it revalidated under the
    /// graph's lock; `nil` until it has.
    private final class RevalidatedDelivery: Sendable {
        let value = Mutex<MemoryRecallDelivery?>(nil)
    }
}
