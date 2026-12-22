//
//  DirectExecJobOutputReader.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import FeatureKit
import Foundation
import Synchronization
import ToolCore

#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#endif

#if os(macOS) || os(Linux)
/// Serializes readability callbacks with the final pipe drain. Once `finish()`
/// returns, every byte already written by the exited process is in the transcript.
///
/// Internal (not private) only so tests can observe `diagnostics`.
final class DirectExecJobOutputReader: Sendable {
    /// Observable reader state, for tests: a regression where an exhausted pipe
    /// keeps invoking the handler shows up as an ever-growing `callbackCount`.
    struct Diagnostics: Equatable, Sendable {
        /// Readability callbacks delivered, including ones ignored after `finish()`.
        var callbackCount = 0
        /// True once `read` returned 0: every write end is closed, so no byte can
        /// arrive anymore and the readability handler has been removed.
        var hasReachedEndOfFile = false
    }

    /// What a non-blocking drain found when it stopped reading.
    private enum DrainOutcome {
        /// `read` returned 0: all write ends are closed.
        case endOfFile
        /// `read` failed for a reason other than EINTR, EAGAIN or EWOULDBLOCK
        /// (EBADF, EIO, ...): such a failure persists, so no byte will ever be
        /// read from this descriptor again.
        case readFailed
        /// `read` would block: the pipe is empty for now, more may come.
        case noMoreDataForNow
    }

    private struct State {
        var isFinishing = false
        /// True once the readability handler has been removed because the pipe
        /// reached EOF or `read` failed for good: later callbacks, still queued
        /// on the monitor queue, are ignored.
        var isDetached = false
        var diagnostics = Diagnostics()
    }

    private static let readChunkSize = 65_536

    private let state = Mutex(State())
    private let handle: FileHandle
    private let transcript: DirectExecJobTranscript

    init(handle: FileHandle, transcript: DirectExecJobTranscript) {
        self.handle = handle
        self.transcript = transcript

        let descriptor = handle.fileDescriptor
        let currentFlags = fcntl(descriptor, F_GETFL)
        if currentFlags >= 0 {
            _ = fcntl(descriptor, F_SETFL, currentFlags | O_NONBLOCK)
        }
    }

    /// Releases the descriptor of a reader that already finished. Called on the
    /// runtime actor when the job record is dropped, never from `deinit`: the
    /// last release can happen on the handle's own queue, where closing traps.
    /// On Linux Foundation keeps a launched `Process`, and the pipes it
    /// references, alive unless `waitUntilExit()` ran, so the descriptor would
    /// otherwise stay open for the life of the process.
    func close() {
        try? handle.close()
    }

    /// Snapshot of the callback counter and EOF flag, taken under the reader lock.
    var diagnostics: Diagnostics {
        state.withLock { $0.diagnostics }
    }

    func start() {
        handle.readabilityHandler = { [self] _ in
            state.withLock { state in
                state.diagnostics.callbackCount += 1
                guard !state.isFinishing, !state.isDetached else { return }
                let outcome = drainAvailableBytes()
                guard outcome != .noMoreDataForNow else { return }
                // A pipe at EOF stays readable forever, and so does a descriptor
                // whose `read` keeps failing (EBADF, EIO): Foundation would keep
                // re-invoking this handler in a busy loop until the process
                // exits. Both end the callbacks the same way; only EOF is also
                // reported in the diagnostics. Removing our own handler from
                // inside its callback is safe on Darwin and in
                // swift-corelibs-foundation: the setter only swaps the dispatch
                // source under a short internal lock and cancels it
                // asynchronously, and handlers run on the monitor queue without
                // that lock held. `finish()` takes the Foundation setter before
                // this lock and never both at once, so the lock order cannot
                // form a cycle.
                if outcome == .endOfFile {
                    state.diagnostics.hasReachedEndOfFile = true
                }
                state.isDetached = true
                handle.readabilityHandler = nil
            }
        }
    }

    /// Stops future callbacks, waits for an in-flight callback, then performs a
    /// non-blocking drain. A descendant may still hold the write end open, so
    /// waiting for EOF here would incorrectly keep an exited shell alive forever.
    /// Idempotent, also after an early EOF or a read failure already removed the
    /// handler: the extra drain just reads 0 (or fails) again.
    func finish() {
        handle.readabilityHandler = nil
        state.withLock { state in
            state.isFinishing = true
            _ = drainAvailableBytes()
        }
    }

    /// Reads until the pipe is empty, at EOF, or unreadable. The descriptor is
    /// non-blocking, so EAGAIN/EWOULDBLOCK ends the drain with the pipe merely
    /// empty for now; EINTR retries; any other error is reported as
    /// `.readFailed`, so the callback can stop being invoked. The read buffer is
    /// uninitialized temporary storage, so no 64 KiB zero-fill happens per
    /// callback.
    private func drainAvailableBytes() -> DrainOutcome {
        let descriptor = handle.fileDescriptor
        return withUnsafeTemporaryAllocation(
            of: UInt8.self,
            capacity: Self.readChunkSize
        ) { buffer in
            guard let baseAddress = buffer.baseAddress else { return .noMoreDataForNow }
            while true {
                let bytesRead = read(descriptor, baseAddress, buffer.count)
                if bytesRead > 0 {
                    transcript.append(Data(bytes: baseAddress, count: bytesRead))
                    continue
                }
                if bytesRead == 0 {
                    return .endOfFile
                }
                let error = errno
                if error == EINTR {
                    continue
                }
                if error == EAGAIN || error == EWOULDBLOCK {
                    return .noMoreDataForNow
                }
                return .readFailed
            }
        }
    }
}
#endif
