//
//  LocalEmbeddingClientLease.swift
//  ZenCODE
//
//  Ties the life of the shared `llama-server` to the processes that use it: it
//  stops when the last `zen`/ZenApp process that uses it exits.
//
//  Every process that uses the local provider takes, once, a shared `flock`
//  (`LOCK_SH`) on `<runtime>/clients.lock` before it first ensures the server
//  (`LocalEmbeddingServerCoordinator`), and keeps it, on one descriptor shared
//  by every store and provider of the process, until it exits. At its exit a
//  process
//
//  1. releases its shared lock, then tries `LOCK_EX | LOCK_NB`;
//  2. when it gets it, no other client is alive: it stops the server with the
//     logic of `LocalEmbeddingServerLauncher.stopForExit()` (verified pid and
//     binary, SIGTERM then SIGKILL after a short bound, state removed), and
//     only then releases the exclusive lock. A start of this process that
//     runs under the lease is fenced off first (`LocalEmbeddingServerExitFence`):
//     when it holds `server.lock` (the model is loading), the stop runs under
//     that lock instead of waiting for it, and the start touches nothing more;
//  3. when it does not, another client holds the lease and the server stays.
//
//  A process that wants the lease while the leaving one holds `LOCK_EX` waits
//  (a bounded poll with `LOCK_NB`) until the stop is over, then starts a new
//  server: an exit and a start never race. `clients.lock` is always taken
//  before `server.lock`; the exit takes `server.lock` only while it holds
//  `clients.lock` exclusively, and a process that holds a shared lock is
//  never waited for by the exit. No two processes can wait for each other.
//
//  A process that cannot get the lease in time (or cannot open the file)
//  goes on without it: it uses the server as before, and does not stop it at
//  its exit. A process that never used the local provider holds no lease, and
//  its exit does not touch a single file: `LocalEmbeddingClientLeases` keeps
//  the held leases in memory and the exit looks only at that.
//
//  After an unclean exit (crash, SIGKILL, a signal that bypasses the
//  shutdown) the kernel releases the lease and nobody stops the server: it
//  stays up until the last client of the next run exits.
//

import Foundation
import Synchronization
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// What ``LocalEmbeddingClientLease/releaseAtExit()`` did.
package enum LocalEmbeddingClientLeaseRelease: Equatable, Sendable {
    /// The process held no lease (never took it, or already released it):
    /// nothing was touched.
    case notHeld
    /// `clients.lock` was replaced while the lease was held (an imported
    /// backup replaced the support directory): the other processes cannot see
    /// this lease any more, so no decision about the server rests on it.
    case stale
    /// Another process still holds a lease: the server stays.
    case othersRemain
    /// This was the last client; `stopped` is `true` when a server process
    /// was signalled.
    case lastClient(stopped: Bool)
}

/// What the lease does to files and to the server: a seam, so that a test can
/// count the accesses (the exit of a process that holds no lease must make
/// none), and the live POSIX implementation.
package struct LocalEmbeddingClientLeaseFiles: Sendable {
    package enum LockKind: Sendable {
        case shared
        case exclusive
    }

    package enum LockAttempt: Equatable, Sendable {
        case acquired
        /// Another open file description holds a conflicting lock.
        case busy
        case failed
    }

    /// Creates the runtime directory (0700) the lock file lives in.
    package var prepareDirectories: @Sendable () throws -> Void
    /// Opens `clients.lock`, created 0600, never through a symbolic link, close
    /// on exec so the server never inherits it; `nil` when it cannot be opened.
    package var open: @Sendable () -> Int32?
    /// One non-blocking attempt at `kind`.
    package var tryLock: @Sendable (_ descriptor: Int32, _ kind: LockKind) -> LockAttempt
    package var unlock: @Sendable (_ descriptor: Int32) -> Void
    /// Closes the descriptor, which also drops whatever lock it holds.
    package var close: @Sendable (_ descriptor: Int32) -> Void
    /// Whether `descriptor` is still the file at the path of `clients.lock`
    /// (not replaced, not removed, not a link).
    package var isCurrent: @Sendable (_ descriptor: Int32) -> Bool
    /// Stops the recorded server (``LocalEmbeddingServerLauncher/stopForExit()``);
    /// `true` when a server process was signalled.
    package var stopServer: @Sendable () -> Bool

    package init(
        prepareDirectories: @escaping @Sendable () throws -> Void,
        open: @escaping @Sendable () -> Int32?,
        tryLock: @escaping @Sendable (Int32, LockKind) -> LockAttempt,
        unlock: @escaping @Sendable (Int32) -> Void,
        close: @escaping @Sendable (Int32) -> Void,
        isCurrent: @escaping @Sendable (Int32) -> Bool,
        stopServer: @escaping @Sendable () -> Bool
    ) {
        self.prepareDirectories = prepareDirectories
        self.open = open
        self.tryLock = tryLock
        self.unlock = unlock
        self.close = close
        self.isCurrent = isCurrent
        self.stopServer = stopServer
    }

    /// The real files of `launcher`'s layout.
    package static func live(for launcher: LocalEmbeddingServerLauncher) -> Self {
        live(for: launcher, exitFence: nil)
    }

    /// The real files of `launcher`'s layout; the stop fences off, first, the
    /// starts that run under `exitFence`'s lease.
    static func live(for launcher: LocalEmbeddingServerLauncher, exitFence: LocalEmbeddingServerExitFence?) -> Self {
        let layout = launcher.layout
        let path = layout.clientsLockFileURL.path
        return Self(
            prepareDirectories: { try layout.createRuntimeDirectories() },
            open: { LocalEmbeddingClientLeasePOSIX.openLockFile(path) },
            tryLock: { LocalEmbeddingClientLeasePOSIX.tryLock($0, $1) },
            unlock: { LocalEmbeddingClientLeasePOSIX.unlock($0) },
            close: { LocalEmbeddingClientLeasePOSIX.closeDescriptor($0) },
            isCurrent: { LocalEmbeddingClientLeasePOSIX.isFile($0, at: path) },
            stopServer: { launcher.stopForExit(fence: exitFence) }
        )
    }
}

/// The POSIX calls of ``LocalEmbeddingClientLeaseFiles/live(for:)``.
enum LocalEmbeddingClientLeasePOSIX {
    static func openLockFile(_ path: String) -> Int32? {
        let descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else {
            return nil
        }
        _ = fchmod(descriptor, 0o600)
        return descriptor
    }

    static func tryLock(
        _ descriptor: Int32,
        _ kind: LocalEmbeddingClientLeaseFiles.LockKind
    ) -> LocalEmbeddingClientLeaseFiles.LockAttempt {
        let operation = (kind == .shared ? LOCK_SH : LOCK_EX) | LOCK_NB
        while flock(descriptor, operation) != 0 {
            switch errno {
            case EINTR:
                continue
            case EWOULDBLOCK:
                return .busy
            default:
                return .failed
            }
        }
        return .acquired
    }

    static func unlock(_ descriptor: Int32) {
        _ = flock(descriptor, LOCK_UN)
    }

    static func closeDescriptor(_ descriptor: Int32) {
        _ = close(descriptor)
    }

    /// `true` when `descriptor` is the file now at `path`.
    static func isFile(_ descriptor: Int32, at path: String) -> Bool {
        return LocalEmbeddingServerPOSIX.isFile(descriptor, at: path)
    }
}

/// The lease of this process on the shared server of one support directory.
package final class LocalEmbeddingClientLease: Sendable {
    /// How long a process waits for the lease before it goes on without it.
    /// Longer than the exit of another process, which holds the lock for at
    /// most the lock and stop bounds of ``LocalEmbeddingServerLauncher/stopForExit()``.
    package static let defaultAcquireTimeout: Duration = .seconds(10)

    private struct State {
        var descriptor: Int32?
        var acquisition: Task<Bool, Never>?
        /// A release has taken the descriptor and has not finished yet.
        var releasing = false
    }

    package let launcher: LocalEmbeddingServerLauncher
    let files: LocalEmbeddingClientLeaseFiles
    /// Fences the starts that run under this lease off the stop at its release
    /// (memory only); the coordinator admits its starts with it.
    let exitFence: LocalEmbeddingServerExitFence
    let acquireTimeout: Duration
    /// Interval between attempts while another process holds the lock.
    let pollInterval: Duration
    /// Called when the lease becomes held (the registry's bookkeeping).
    private let onHeld: @Sendable () -> Void
    private let state = Mutex(State())
    /// Held for the whole of a release, so that a second release (the
    /// shutdown and an `atexit` handler, for example) waits for the first.
    private let releaseGate = Mutex(())

    /// A lease on `launcher.layout`, held by nobody until ``acquire()``.
    /// Nothing is opened here.
    package init(
        launcher: LocalEmbeddingServerLauncher,
        files: LocalEmbeddingClientLeaseFiles? = nil,
        acquireTimeout: Duration = defaultAcquireTimeout,
        pollInterval: Duration = .milliseconds(50),
        onHeld: @escaping @Sendable () -> Void = {}
    ) {
        self.launcher = launcher
        let exitFence = LocalEmbeddingServerExitFence()
        self.exitFence = exitFence
        self.files = files ?? .live(for: launcher, exitFence: exitFence)
        self.acquireTimeout = acquireTimeout
        self.pollInterval = pollInterval
        self.onHeld = onHeld
    }

    /// Whether this process holds the lease.
    package var isHeld: Bool {
        state.withLock { $0.descriptor != nil }
    }

    /// Whether the lease is held or a release of it is still running: the exit
    /// of the process must wait for that release instead of passing it by.
    var needsRelease: Bool {
        state.withLock { $0.descriptor != nil || $0.releasing }
    }

    /// The descriptor of the lease, for tests.
    var heldDescriptor: Int32? {
        state.withLock { $0.descriptor }
    }

    // MARK: Acquire

    /// Takes the lease once: returns at once when it is held, joins an
    /// acquisition in progress, and otherwise takes `LOCK_SH` on
    /// `clients.lock`, polling with `LOCK_NB` for at most `acquireTimeout`
    /// while another process holds it exclusively.
    ///
    /// Returns `false`, after the bound or when the file cannot be opened,
    /// and the caller goes on without a lease. A lease released at exit is
    /// taken again by the next call.
    @discardableResult
    package func acquire() async -> Bool {
        let acquisition: Task<Bool, Never>? = state.withLock { state in
            if state.descriptor != nil {
                return nil
            }
            if let inFlight = state.acquisition {
                return inFlight
            }
            // Unstructured: the callers that join it may be cancelled.
            let task = Task { await self.takeSharedLock() }
            state.acquisition = task
            return task
        }
        guard let acquisition else {
            return true
        }
        return await acquisition.value
    }

    private func takeSharedLock() async -> Bool {
        let descriptor = await openAndLockShared()
        state.withLock { state in
            state.acquisition = nil
            state.descriptor = descriptor
        }
        guard descriptor != nil else {
            return false
        }
        onHeld()
        return true
    }

    private func openAndLockShared() async -> Int32? {
        let system = launcher.system
        do {
            try files.prepareDirectories()
        } catch {
            return nil
        }
        let deadline = system.now().advanced(by: acquireTimeout)
        // A new attempt only when the file was replaced under the lock.
        for _ in 0..<5 {
            guard let descriptor = files.open() else {
                return nil
            }
            attempts: while true {
                switch files.tryLock(descriptor, .shared) {
                case .acquired:
                    break attempts
                case .failed:
                    files.close(descriptor)
                    return nil
                case .busy:
                    guard system.now() < deadline else {
                        files.close(descriptor)
                        return nil
                    }
                    do {
                        try await system.sleep(pollInterval)
                    } catch {
                        files.close(descriptor)
                        return nil
                    }
                }
            }
            if files.isCurrent(descriptor) {
                return descriptor
            }
            // The support directory was replaced between the open and the
            // lock: the lock is on a file nobody else will look at.
            files.close(descriptor)
        }
        return nil
    }

    // MARK: Release

    /// Releases the lease at the exit of the process, and stops the server
    /// when this was the last client (the steps are in the file header).
    ///
    /// Synchronous and bounded (see ``LocalEmbeddingServerLauncher/stopForExit()``),
    /// because it runs from an `atexit` handler as well as from the shutdown.
    /// Idempotent: without a lease it returns ``LocalEmbeddingClientLeaseRelease/notHeld``
    /// and touches nothing, and a second call waits for the first and finds
    /// none. The lease can be taken again afterwards (``acquire()``).
    @discardableResult
    package func releaseAtExit() -> LocalEmbeddingClientLeaseRelease {
        releaseGate.withLock { _ in
            let taken = state.withLock { state -> Int32? in
                defer { state.descriptor = nil }
                state.releasing = state.descriptor != nil
                return state.descriptor
            }
            defer { state.withLock { $0.releasing = false } }
            guard let descriptor = taken else {
                return .notHeld
            }
            // Closing the descriptor releases whatever lock it still holds.
            defer { files.close(descriptor) }
            guard files.isCurrent(descriptor) else {
                return .stale
            }
            files.unlock(descriptor)
            guard files.tryLock(descriptor, .exclusive) == .acquired else {
                return .othersRemain
            }
            let stopped = files.stopServer()
            files.unlock(descriptor)
            return .lastClient(stopped: stopped)
        }
    }
}

/// The leases of a process, one per support directory, and its exit.
///
/// In production there is one support directory, so one lease on one
/// descriptor shared by every memory store and provider of the process. The
/// registry exists so that tests, and a process that reaches another support
/// directory, never mix the leases of two directories.
package final class LocalEmbeddingClientLeases: Sendable {
    /// The registry of the process. Its exit hook is an `atexit` handler,
    /// registered the first time a lease is held (never when the process
    /// starts, and never under a test harness).
    package static let shared: LocalEmbeddingClientLeases = LocalEmbeddingClientLeases(registerExitHook: {
        guard LocalEmbeddingClientLeases.shouldRegisterExitHook else {
            return
        }
        atexit {
            LocalEmbeddingClientLeases.shared.releaseAllAtExit()
        }
    })

    /// `false` under a test harness: a test process never gets the handler.
    static var shouldRegisterExitHook: Bool {
        !AppStorageDirectory.isRunningUnderTestHarness
    }

    private struct State {
        var leases: [String: LocalEmbeddingClientLease] = [:]
        var exitHookRegistered = false
    }

    private let state = Mutex(State())
    private let registerExitHook: @Sendable () -> Void

    package init(registerExitHook: @escaping @Sendable () -> Void) {
        self.registerExitHook = registerExitHook
    }

    /// The lease of `launcher`'s support directory, created on first request
    /// and shared by every caller. Nothing is opened until it is acquired.
    /// The directory is compared once canonical, as the launcher does.
    package func lease(for launcher: LocalEmbeddingServerLauncher) -> LocalEmbeddingClientLease {
        let key = LocalEmbeddingServerPOSIX.canonicalPath(launcher.layout.supportDirectory.path)
        return state.withLock { state in
            if let lease = state.leases[key] {
                return lease
            }
            let lease = LocalEmbeddingClientLease(launcher: launcher, onHeld: { [weak self] in
                self?.leaseWasHeld()
            })
            state.leases[key] = lease
            return lease
        }
    }

    /// Registers the exit hook, once, when the first lease is held.
    private func leaseWasHeld() {
        let registers = state.withLock { state -> Bool in
            defer { state.exitHookRegistered = true }
            return !state.exitHookRegistered
        }
        if registers {
            registerExitHook()
        }
    }

    /// The leases this process holds, or is releasing: a read of memory,
    /// nothing else.
    var pendingLeases: [LocalEmbeddingClientLease] {
        state.withLock { state in state.leases.values.filter(\.needsRelease) }
    }

    /// The leases this process holds: a read of memory, nothing else.
    var heldLeases: [LocalEmbeddingClientLease] {
        state.withLock { state in state.leases.values.filter(\.isHeld) }
    }

    /// Releases every lease held (``LocalEmbeddingClientLease/releaseAtExit()``),
    /// blocking and bounded, and waits for a release that another thread has
    /// started (the shutdown and a signal, or an `atexit` handler, may overlap).
    /// With none held it only looks at memory: no file is opened, no lock
    /// taken, no setting read. Idempotent.
    package func releaseAllAtExit() {
        for lease in pendingLeases {
            lease.releaseAtExit()
        }
    }

    /// ``releaseAllAtExit()`` for an asynchronous shutdown: with no lease held
    /// it returns at once, without a task or a thread; otherwise the blocking
    /// release runs on a thread of its own, not on the cooperative pool.
    package func releaseAllOnShutdown() async {
        let pending = pendingLeases
        guard !pending.isEmpty else {
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                pending.forEach { $0.releaseAtExit() }
                continuation.resume()
            }
        }
    }
}
