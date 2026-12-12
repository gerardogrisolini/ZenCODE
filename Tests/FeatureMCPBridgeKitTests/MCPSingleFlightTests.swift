//
//  MCPSingleFlightTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

@testable import FeatureMCPBridgeKit
import Foundation
import Synchronization
import Testing

/// Deterministic coverage for `MCPSingleFlight`, the coalescing primitive behind
/// HTTP `connect()` and browser OAuth. The gate lets each test drive the shared
/// operation to a precise point instead of relying on timing.
@Suite(.timeLimit(.minutes(1)))
struct MCPSingleFlightTests {
    /// One-shot async gate: `wait()` suspends until `open()` is called.
    private final class Gate: Sendable {
        private struct State {
            var isOpen = false
            var waiters: [CheckedContinuation<Void, Never>] = []
        }
        private let state = Mutex(State())

        func wait() async {
            if state.withLock({ $0.isOpen }) { return }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let resumeNow = state.withLock { state -> Bool in
                    if state.isOpen { return true }
                    state.waiters.append(continuation)
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        }

        func open() {
            let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
                state.isOpen = true
                let pending = state.waiters
                state.waiters.removeAll()
                return pending
            }
            for waiter in waiters { waiter.resume() }
        }
    }

    private final class Counter: Sendable {
        private let storage = Mutex(0)
        var value: Int { storage.withLock { $0 } }
        func increment() { storage.withLock { $0 += 1 } }
    }

    private static func waitUntilWaiterCount(
        _ expected: Int,
        in flight: MCPSingleFlight<Int>
    ) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        repeat {
            if flight.waiterCount == expected {
                return true
            }
            try? await Task.sleep(for: .milliseconds(1))
        } while ContinuousClock.now < deadline
        return flight.waiterCount == expected
    }

    @Test
    func concurrentCallersShareASingleExecution() async throws {
        let flight = MCPSingleFlight<Int>()
        let gate = Gate()
        let leaderStarted = Gate()
        let invocations = Counter()

        let first = Task {
            try await flight.run {
                invocations.increment()
                leaderStarted.open()
                await gate.wait()
                return 7
            }
        }
        await leaderStarted.wait()

        let second = Task {
            try await flight.run {
                invocations.increment()
                return 99
            }
        }

        #expect(
            await Self.waitUntilWaiterCount(2, in: flight),
            "Both callers did not register with the shared flight within 30 seconds"
        )
        gate.open()

        let results = try await [first.value, second.value]
        #expect(results == [7, 7])
        #expect(invocations.value == 1)
    }


    @Test
    func cancellingEveryCallerCancelsTheSharedOperation() async throws {
        let flight = MCPSingleFlight<Int>()
        let observedCancellation = Counter()
        let operationStarted = Gate()

        let caller = Task {
            try await flight.run {
                operationStarted.open()
                do {
                    try await Task.sleep(nanoseconds: 10_000_000_000)
                } catch {
                    observedCancellation.increment()
                    throw error
                }
                return 1
            }
        }
        await operationStarted.wait()
        caller.cancel()

        do {
            _ = try await caller.value
            Issue.record("Expected the cancelled single-flight caller to throw.")
        } catch is CancellationError {
            // Expected.
        }

        // The shared operation must not outlive its last caller.
        for _ in 0..<3_000 where observedCancellation.value == 0 {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(observedCancellation.value == 1)
        #expect(!flight.isRunning)
    }

    @Test
    func invalidationFencesALateResult() async throws {
        let flight = MCPSingleFlight<Int>()
        let gate = Gate()
        let operationStarted = Gate()
        let operationFinished = Gate()
        let applied = Counter()

        let caller = Task {
            try await flight.run {
                operationStarted.open()
                await gate.wait()
                applied.increment()
                operationFinished.open()
                return 42
            }
        }
        await operationStarted.wait()

        // Equivalent to disconnect() while the handshake is still running.
        flight.cancel()

        do {
            _ = try await caller.value
            Issue.record("Expected the invalidated single-flight caller to throw.")
        } catch is CancellationError {
            // Expected.
        }

        // Even if the shared operation now finishes, it must not be published.
        gate.open()
        await operationFinished.wait()
        #expect(applied.value == 1)
        #expect(!flight.isRunning)
    }


}
