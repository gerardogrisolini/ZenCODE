import Foundation
import Synchronization

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// The single writer of one persistent feature process' stdout.
///
/// Responses, the shutdown acknowledgement, and events are all JSON lines on the
/// same descriptor. The lock is held for the whole write and every line goes out
/// as `json + "\n"` in one buffer, so lines produced by concurrent tasks (a
/// response while a background task emits events) never interleave.
///
/// The writer starts closed and writes nothing until `open()`; `close()` makes
/// every later write fail. A failed write (broken pipe, host gone) closes it,
/// because a half-written line must not be followed by another one.
package final class FeaturePersistentOutput: Sendable {
    private struct State: Sendable {
        var isOpen: Bool
    }

    private let descriptor: Int32
    private let state: Mutex<State>

    package init(descriptor: Int32, isOpen: Bool = false) {
        self.descriptor = descriptor
        self.state = Mutex(State(isOpen: isOpen))
    }

    package var isOpen: Bool {
        state.withLock { $0.isOpen }
    }

    package func open() {
        state.withLock { $0.isOpen = true }
    }

    package func close() {
        state.withLock { $0.isOpen = false }
    }

    /// Writes `json` followed by a newline. Returns false, writing nothing, when
    /// the writer is closed, and false after a write failure.
    @discardableResult
    package func writeLine(_ json: Data) -> Bool {
        var line = json
        line.append(0x0A)
        return state.withLock { current in
            guard current.isOpen else {
                return false
            }
            guard writeAll(line) else {
                current.isOpen = false
                return false
            }
            return true
        }
    }

    private func writeAll(_ payload: Data) -> Bool {
        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        return payload.withUnsafeBytes { rawBuffer -> Bool in
            guard let baseAddress = rawBuffer.baseAddress else {
                return true
            }
            var offset = 0
            while offset < rawBuffer.count {
                let bytesWritten = write(descriptor, baseAddress.advanced(by: offset), rawBuffer.count - offset)
                if bytesWritten > 0 {
                    offset += bytesWritten
                    continue
                }
                guard bytesWritten < 0 else {
                    return false
                }
                let capturedErrno = errno
                if capturedErrno == EINTR {
                    continue
                }
                if capturedErrno == EAGAIN || capturedErrno == EWOULDBLOCK {
                    waitUntilWritable()
                    continue
                }
                return false
            }
            return true
        }
        #else
        _ = payload
        return false
        #endif
    }

    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
    /// Only reached when the descriptor was switched to non-blocking by someone
    /// else: wait for room in the pipe instead of spinning.
    private func waitUntilWritable() {
        var pollDescriptor = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
        _ = poll(&pollDescriptor, 1, 50)
    }
    #endif
}
