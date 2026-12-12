//
//  RemoteTransportRuns.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Tracks the scoped NIO run-tasks of the remote transport so `shutdown()` can
//  end them before it shuts down an event-loop group it owns.
//

import Foundation
import Synchronization

/// The run-tasks one `RemoteTransportCore` started for its HTTP streams and
/// WebSocket connections.
///
/// A run-task drives `NIOAsyncChannel.executeThenClose`, whose teardown closes
/// the channel from the task's thread. That close, like every other NIO call of
/// the task, is delivered to the channel's event loop, and SwiftNIO logs
/// `Cannot schedule tasks on an EventLoop that has already shut down` (a forced
/// crash in future versions) once the loop is gone. A transport that owns its
/// event-loop group therefore ends its runs before `shutdownGracefully()`: the
/// channels are closed first, then every run parked in its driver is resumed
/// through the same teardown the lifetime token uses when the last public handle
/// is released, and `shutdown()` waits for them to finish.
///
/// The transport's default initializer borrows the process-wide group, which is
/// never shut down, so this coordination applies only to an owned group.
final class RemoteTransportRuns: Sendable {
    /// Identity of one run-task. It is created before the task starts, so
    /// `install(_:into:)` and `end(_:)` cannot disagree about a missing entry.
    final class Run: Sendable {}

    private struct Entry {
        var teardown: (@Sendable () async -> Void)?
    }

    private struct State {
        var entries: [ObjectIdentifier: Entry] = [:]
        var waiters: [CheckedContinuation<Void, Never>] = []
        var isAbandoning = false
    }

    private let state = Mutex(State())

    /// Registers a run before its task starts.
    func begin() -> Run {
        let run = Run()
        state.withLock { state in
            state.entries[ObjectIdentifier(run)] = Entry()
        }
        return run
    }

    /// Records how to resume the run when it is parked in its driver. Called
    /// once, right after the task starts. When the transport already abandoned
    /// its runs, the teardown runs at once instead of being recorded: the run
    /// was started while the shutdown was under way.
    func install(
        _ teardown: @escaping @Sendable () async -> Void,
        into run: Run
    ) {
        let abandonNow = state.withLock { state -> Bool in
            guard var entry = state.entries[ObjectIdentifier(run)] else {
                // The run already ended: there is nothing to resume.
                return false
            }
            entry.teardown = teardown
            state.entries[ObjectIdentifier(run)] = entry
            return state.isAbandoning
        }
        guard abandonNow else {
            return
        }
        Task(name: "Remote transport shutdown abandonment") {
            await teardown()
        }
    }

    /// Ends `run`, whose task returned. Idempotent: a run can end before its
    /// teardown is installed, and `end` is also reached after an abandonment.
    /// Resumes the waiters of ``waitForAllEnded()`` with the last run.
    func end(_ run: Run) {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.entries.removeValue(forKey: ObjectIdentifier(run))
            guard state.entries.isEmpty else {
                return []
            }
            let waiters = state.waiters
            state.waiters.removeAll()
            return waiters
        }
        for waiter in waiters {
            waiter.resume()
        }
    }

    /// Resumes every run parked in its driver so its scoped channel task can
    /// finish. A run whose teardown is installed while the abandonment is under
    /// way is resumed by ``install(_:into:)``.
    func abandonAll() async {
        let teardowns = state.withLock { state -> [@Sendable () async -> Void] in
            state.isAbandoning = true
            return state.entries.values.compactMap(\.teardown)
        }
        for teardown in teardowns {
            await teardown()
        }
    }

    /// Waits until every run that was active when it was called has ended.
    func waitForAllEnded() async {
        await withCheckedContinuation { continuation in
            let isIdle = state.withLock { state -> Bool in
                guard !state.entries.isEmpty else {
                    return true
                }
                state.waiters.append(continuation)
                return false
            }
            if isIdle {
                continuation.resume()
            }
        }
    }
}
