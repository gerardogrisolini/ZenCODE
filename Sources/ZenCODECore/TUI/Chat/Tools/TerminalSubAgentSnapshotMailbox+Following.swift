//
//  TerminalSubAgentSnapshotMailbox+Following.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/12/26.
//

import ZenCODERuntime

extension TerminalSubAgentSnapshotMailbox {
    /// Follows one subscription to the sub-agent snapshots: a child task
    /// iterates `stream` into the mailbox (``pump(_:)``) while the caller
    /// takes each newest value (``next()``), applies it with `apply`, and
    /// waits for the throttle (``throttle(interval:sleep:)``). The child ends
    /// with the call, which releases the runtime's observer.
    ///
    /// The loop of the `/subagent` detail controller and of the sub-agent tabs
    /// of the macOS app. It runs in the caller's isolation, so `apply` may use
    /// the caller's state.
    ///
    /// - Parameters:
    ///   - stream: The snapshots the runtime published for the session.
    ///   - updateInterval: The shortest time between two applied updates that
    ///     do not change the agent's lifecycle.
    ///   - sleep: Waits for a duration; throws when the follower's task is
    ///     cancelled.
    ///   - apply: Applies a value taken from the mailbox. Returns `false` when
    ///     the follower is gone or no longer follows, which ends the call.
    /// - Returns: `true` when the throttle's sleep threw (the follower's task
    ///   was cancelled), `false` when the stream finished or `apply` returned
    ///   `false`.
    public nonisolated(nonsending) func follow(
        _ stream: AsyncStream<[DirectSubAgentRuntime.AgentSnapshot]>,
        updateInterval: Duration,
        sleep: @escaping @Sendable (Duration) async throws -> Void,
        apply: (Delivery) async -> Bool
    ) async -> Bool {
        await withTaskGroup(of: Void.self) { group -> Bool in
            group.addTask {
                await self.pump(stream)
            }
            defer { group.cancelAll() }
            while let delivery = await next() {
                guard await apply(delivery) else { return false }
                switch await throttle(interval: updateInterval, sleep: sleep) {
                case .elapsed, .lifecycleChanged:
                    continue
                case .failed:
                    return true
                }
            }
            return false
        }
    }
}
