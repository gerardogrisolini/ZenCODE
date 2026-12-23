//
//  Deadlines.swift
//  ZenCODECoreTests
//

import Foundation

private struct DeadlineExceeded: Error {}

/// Runs `operation`, failing instead of hanging when it does not finish within
/// 30 seconds.
func withDeadline<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask {
            try await operation()
        }
        group.addTask {
            try await Task.sleep(for: .seconds(30))
            throw DeadlineExceeded()
        }
        defer { group.cancelAll() }
        guard let value = try await group.next() else {
            throw DeadlineExceeded()
        }
        return value
    }
}

/// Polls `condition` until it holds, for at most 30 seconds.
func eventuallyHolds(_ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: .seconds(30))
    while ContinuousClock.now < deadline {
        if condition() {
            return true
        }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}
