//
//  LocalEmbeddingServerExitFence.swift
//  ZenCODE
//

import Synchronization

/// One per client lease. Only a start holding the exclusive `server.lock` can
/// lend it to the last client's exit, and only while waiting for health checks:
/// the server is recorded and the start neither writes nor signals then.
final class LocalEmbeddingServerExitFence: Sendable {
    private struct State {
        var generation: UInt64 = 0
        var waitingDescriptor: Int32?
    }

    private let state = Mutex(State())

    /// Taken before acquiring the lease, so even a start still queued for
    /// `server.lock` cannot replace a successor after the last client exits.
    func admission() -> Admission {
        Admission(fence: self, generation: state.withLock { $0.generation })
    }

    /// Called only under the exclusive clients lock. Ownership of a waiting
    /// start's descriptor passes to the caller, including the duty to close it.
    func closeForExit() -> Int32? {
        state.withLock { state in
            state.generation &+= 1
            defer { state.waitingDescriptor = nil }
            return state.waitingDescriptor
        }
    }

    struct Admission: Sendable {
        fileprivate let fence: LocalEmbeddingServerExitFence
        fileprivate let generation: UInt64

        func whileCurrent(_ body: () -> Void = {}) throws {
            try fence.state.withLock { state throws in
                guard state.generation == generation else {
                    throw LocalEmbeddingServerError.stoppedForExit
                }
                body()
            }
        }

        /// The wait and the stop never hold the mutex. On return (including
        /// errors) either the start still owns its descriptor, or the exit took
        /// it and the start must not clean up, retry, or publish an endpoint.
        func waiting<T: Sendable>(
            with descriptor: inout Int32?,
            _ operation: () async throws -> T
        ) async throws -> T {
            try fence.state.withLock { state throws in
                guard state.generation == generation else {
                    throw LocalEmbeddingServerError.stoppedForExit
                }
                state.waitingDescriptor = descriptor
            }
            let result: Result<T, any Error>
            do {
                result = .success(try await operation())
            } catch {
                result = .failure(error)
            }
            try fence.state.withLock { state throws in
                guard state.generation == generation else {
                    descriptor = nil
                    throw LocalEmbeddingServerError.stoppedForExit
                }
                state.waitingDescriptor = nil
            }
            return try result.get()
        }
    }
}
