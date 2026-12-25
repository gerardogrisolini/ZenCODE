//
//  TerminalConsentInputOwnership.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import Synchronization

/// Arbitrates who may consume bytes from the shared controlling terminal.
///
/// A consent prompt (`local.exec` / destructive tool authorization) blocks the
/// turn until the operator answers, but it is presented while other terminal
/// readers may be alive — most notably the Esc-to-stop monitor, which polls the
/// same TTY during generation. Two readers on one file descriptor split the
/// input stream non-deterministically: whichever `read` wins gets the byte, and
/// the monitor discards everything that is not ESC. The operator then sees the
/// authorization card still waiting after pressing `r` or `a`.
///
/// Consent therefore claims exclusive ownership for the whole prompt, including
/// its retry rounds, and background readers stand down while that claim is held.
/// `beginConsent()` additionally waits for an in-flight background read to
/// finish, so no keystroke can be stolen by a read that started moments earlier.
///
/// The card `Esc` opens during a turn (``TerminalStopConfirmation``) claims the
/// terminal in the same way. One card holds it at a time: the next one waits, in
/// order of arrival, and the terminal passes to it without a gap in which a
/// background reader could take a key.
///
/// `shared` guards the process's single controlling terminal; the type is
/// instantiable so tests can exercise the arbitration without contending on
/// that process-wide state.
final class TerminalConsentInputOwnership: Sendable {
    private struct State {
        var isClaimed = false
        /// The cards waiting for the one that holds the terminal, in order.
        var claimWaiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []
        var activeBackgroundReads = 0
    }

    static let shared = TerminalConsentInputOwnership()

    private let state = Mutex(State())

    /// Poll interval used while waiting for background readers to stand down.
    private let quiescencePollNanoseconds: UInt64 = 5_000_000
    /// Upper bound on that wait. Background reads are short (≤100 ms polls), so
    /// this only guards against a reader that never reports completion.
    private let quiescenceAttemptLimit = 60

    /// Whether a consent prompt currently owns terminal input.
    var isConsentActive: Bool {
        state.withLock { $0.isClaimed }
    }

    /// How many cards wait for the one that owns terminal input.
    var waitingConsentCount: Int {
        state.withLock { $0.claimWaiters.count }
    }

    /// Claims terminal input for a consent prompt, after the card that holds it
    /// and those already waiting, then waits until no background reader is
    /// mid-`read`.
    ///
    /// Returns `false`, with nothing claimed, when the task is cancelled first:
    /// its card must not be drawn. Otherwise the caller owes one
    /// ``endConsent()``.
    func beginConsent() async -> Bool {
        guard await claim() else {
            return false
        }
        // Handed over in the same moment the task was cancelled: the next card
        // gets the terminal instead.
        guard !Task.isCancelled else {
            endConsent()
            return false
        }
        for _ in 0..<quiescenceAttemptLimit {
            let isQuiescent = state.withLock { $0.activeBackgroundReads == 0 }
            if isQuiescent {
                break
            }
            try? await Task.sleep(nanoseconds: quiescencePollNanoseconds)
        }
        return true
    }

    /// Gives the terminal to the next waiting card, or back to the background
    /// readers when there is none.
    func endConsent() {
        let next = state.withLock { state -> CheckedContinuation<Bool, Never>? in
            guard !state.claimWaiters.isEmpty else {
                state.isClaimed = false
                return nil
            }
            return state.claimWaiters.removeFirst().continuation
        }
        next?.resume(returning: true)
    }

    private func claim() async -> Bool {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let outcome = state.withLock { state -> Bool? in
                    // Read under the lock `onCancel` takes: a cancellation that
                    // comes later finds the waiter registered below.
                    guard !Task.isCancelled else {
                        return false
                    }
                    guard state.isClaimed else {
                        state.isClaimed = true
                        return true
                    }
                    state.claimWaiters.append((id, continuation))
                    return nil
                }
                if let outcome {
                    continuation.resume(returning: outcome)
                }
            }
        } onCancel: {
            let cancelled = state.withLock { state -> CheckedContinuation<Bool, Never>? in
                guard let index = state.claimWaiters.firstIndex(where: { $0.id == id }) else {
                    return nil
                }
                return state.claimWaiters.remove(at: index).continuation
            }
            cancelled?.resume(returning: false)
        }
    }

    /// Attempts to start a background terminal read. Returns `false` when a
    /// consent prompt owns the terminal, in which case the caller must not read.
    func beginBackgroundRead() -> Bool {
        state.withLock { state in
            guard !state.isClaimed else {
                return false
            }
            state.activeBackgroundReads += 1
            return true
        }
    }

    func endBackgroundRead() {
        state.withLock { $0.activeBackgroundReads = max(0, $0.activeBackgroundReads - 1) }
    }

    /// Runs `body` only when no consent prompt owns the terminal, reporting the
    /// read as in flight so a concurrent `beginConsent()` waits for it.
    func withBackgroundRead<T>(_ body: () -> T) -> T? {
        guard beginBackgroundRead() else {
            return nil
        }
        defer { endBackgroundRead() }
        return body()
    }
}

extension TerminalConsentInputOwnership {
    /// Process-wide entry point used by the terminal's background readers,
    /// which all share one controlling terminal. The cards claim it through the
    /// ``TerminalConsentHost`` they belong to.
    static func withBackgroundRead<T>(_ body: () -> T) -> T? {
        shared.withBackgroundRead(body)
    }
}
