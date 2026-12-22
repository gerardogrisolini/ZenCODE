//
//  FirstResultLatch.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

/// One-shot first-result latch used to bound recall without awaiting an
/// uncooperative loser.
actor FirstResultLatch<T: Sendable> {
    /// How the latch was resolved.
    enum Resolution: Sendable {
        /// The full retrieval finished within its bound.
        case completed
        /// The full retrieval failed; no value, regardless of the fallback.
        case failed
        /// The deadline fired; the prepared fallback was used when available.
        case deadline(fallbackAvailable: Bool)
    }

    private var resolved: (value: T?, resolution: Resolution)?
    /// Best lexical result produced while the semantic operation is in flight.
    /// It never resolves the latch by itself: semantic retrieval retains the
    /// entire configured budget and wins whenever it completes in time.
    private var fallback: T?
    /// Whether the resolved workspace store embeds; `nil` until a racer has
    /// obtained the store. Read by the deadline task to size its wait.
    private(set) var storeHasEmbedder: Bool?
    private var waiters: [CheckedContinuation<(T?, Resolution), Never>] = []

    func noteStore(hasEmbedder: Bool) {
        storeHasEmbedder = hasEmbedder
    }

    func offerFallback(_ value: T?) {
        guard resolved == nil else { return }
        fallback = value
    }

    func resolveUsingFallback() {
        settle(fallback, as: .deadline(fallbackAvailable: fallback != nil))
    }

    func resolve(_ value: T) {
        settle(value, as: .completed)
    }

    func fail() {
        settle(nil, as: .failed)
    }

    private func settle(_ value: T?, as resolution: Resolution) {
        guard resolved == nil else {
            return
        }
        resolved = (value, resolution)
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume(returning: (value, resolution))
        }
    }

    func value() async -> (T?, Resolution) {
        if let resolved {
            return (resolved.value, resolved.resolution)
        }
        return await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }
}
