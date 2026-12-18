//
//  SubscriptionRefreshLock.swift
//  ZenCODE
//
//  Serialises the OAuth token refresh of the Claude and ChatGPT subscriptions
//  across every `zen` process of a support directory.
//

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// An exclusive lock between processes on `<support>/.subscription-refresh.lock`.
///
/// The subscription tokens live in the `settings.json` every process shares, and
/// the authorization server can rotate the refresh token on each use: when
/// several processes refresh with the same one, only the first succeeds. Holding
/// this lock from the re-read of the stored credentials to their save lets the
/// others find the renewed tokens instead of spending the consumed one.
///
/// The lock is polled with `LOCK_NB` and `Task.sleep`, so no thread blocks while
/// another process refreshes. It is advisory and never a new failure: when the
/// file cannot be opened or the wait exceeds `timeout`, `body` runs without it,
/// as it did before the lock existed. Only cancellation is thrown.
enum SubscriptionRefreshLock {
    static let lockFilename = ".subscription-refresh.lock"
    static let defaultTimeout: Duration = .seconds(30)
    private static let pollInterval: Duration = .milliseconds(100)

    static func withLock<T>(
        timeout: Duration = defaultTimeout,
        _ body: () async throws -> T
    ) async throws -> T {
        #if canImport(Darwin) || canImport(Glibc)
        let descriptor = try await acquire(timeout: timeout)
        defer {
            if let descriptor {
                _ = flock(descriptor, LOCK_UN)
                _ = close(descriptor)
            }
        }
        #endif
        return try await body()
    }

    #if canImport(Darwin) || canImport(Glibc)
    /// The descriptor holding the lock, or `nil` when `body` has to go on without it.
    private static func acquire(timeout: Duration) async throws -> Int32? {
        let directory = AppStorageDirectory.appSupportDirectoryURL()
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: NSNumber(value: 0o700)]
            )
        } catch {
            return nil
        }
        // O_CLOEXEC: a child spawned while the lock is held must not inherit it.
        let descriptor = open(
            directory.appendingPathComponent(lockFilename).path,
            O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW,
            0o600
        )
        guard descriptor >= 0 else {
            return nil
        }
        _ = fchmod(descriptor, 0o600)

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            guard (code == EWOULDBLOCK || code == EINTR), clock.now < deadline else {
                _ = close(descriptor)
                return nil
            }
            do {
                try await Task.sleep(for: pollInterval)
            } catch {
                _ = close(descriptor)
                throw error
            }
        }
        return descriptor
    }
    #endif
}
