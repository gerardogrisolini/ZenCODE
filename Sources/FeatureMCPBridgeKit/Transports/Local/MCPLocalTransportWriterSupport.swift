//
//  MCPLocalTransportWriterSupport.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

#if os(macOS)
import Foundation
import Synchronization

/// Resolves a bounded wait exactly once, whichever racer wins.
///
/// The waiter is resumed by the FIRST of "consumer finished" / "deadline
/// elapsed" and never observes the loser, so a wedged consumer cannot keep the
/// waiter suspended and the late racer cannot double-resume it.
final class MCPLocalTransportWriterDeadlineBox: Sendable {
    private struct State {
        var completed: Bool?
        var waiter: CheckedContinuation<Bool, Never>?
    }

    private let state = Mutex(State())

    /// Publishes the outcome. Only the first call resumes the waiter.
    func resolve(completed: Bool) {
        let waiter = state.withLock { state -> CheckedContinuation<Bool, Never>? in
            guard state.completed == nil else { return nil }
            state.completed = completed
            let pending = state.waiter
            state.waiter = nil
            return pending
        }
        waiter?.resume(returning: completed)
    }

    /// Suspends until the first racer resolves the box. Returns immediately when
    /// the outcome was already published (the resolve-before-await race).
    func value() async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let resolved = state.withLock { state -> Bool? in
                if let completed = state.completed {
                    return completed
                }
                state.waiter = continuation
                return nil
            }
            if let resolved {
                continuation.resume(returning: resolved)
            }
        }
    }
}

/// Sole holder of the local bridge's stdin descriptor.
///
/// Every `write()` of the writer is issued inside `withDescriptor`, under a lock,
/// and only while the gate is still valid. `invalidate()` therefore establishes a
/// hard happens-before edge: once it returns, no write can be in progress and no
/// further write can ever start. That is what allows the owner to close the FD
/// without first joining the consumer task — the ordering constraint that made
/// teardown deadlock-prone when a wedged frame could not finish.
final class MCPLocalTransportWriterDescriptorGate: Sendable {
    private struct State {
        var descriptor: Int32
        var isValid: Bool
    }

    private let state: Mutex<State>

    init(descriptor: Int32) {
        state = Mutex(State(descriptor: descriptor, isValid: true))
    }

    var isValid: Bool {
        state.withLock { $0.isValid }
    }

    /// Runs `body` with the descriptor while the gate is valid. Throws
    /// `descriptorClosed` once teardown detached it, so a straggling consumer
    /// fails fast instead of writing on a closed — or recycled — FD.
    func withDescriptor<T>(_ body: (Int32) -> T) throws -> T {
        try state.withLock { state -> T in
            guard state.isValid else {
                throw MCPLocalTransportWriterError.descriptorClosed
            }
            return body(state.descriptor)
        }
    }

    /// Permanently detaches the descriptor. Idempotent.
    func invalidate() {
        state.withLock { $0.isValid = false }
    }
}

/// Publishes a writer job id to its own cancellation handler.
///
/// `enqueue` only learns the job id inside the continuation body, while the
/// `onCancel` handler runs outside it and may fire BEFORE registration. The
/// ticket closes that race: a cancellation that arrives first makes `adopt`
/// return `false`, so the registering side withdraws the job itself.
final class MCPLocalTransportWriterJobTicket: Sendable {
    private struct State {
        var id: UInt64?
        var isCancelled = false
    }

    private let state = Mutex(State())

    /// Publishes `id`, or returns `false` when cancellation already fired and the
    /// caller must withdraw the job itself.
    func adopt(_ id: UInt64) -> Bool {
        state.withLock { state -> Bool in
            guard !state.isCancelled else { return false }
            state.id = id
            return true
        }
    }

    /// Returns the job id to withdraw, exactly once, or `nil` when no id was
    /// published yet (the registering side will observe the cancellation).
    func cancel() -> UInt64? {
        state.withLock { state -> UInt64? in
            state.isCancelled = true
            let id = state.id
            state.id = nil
            return id
        }
    }
}
#endif
