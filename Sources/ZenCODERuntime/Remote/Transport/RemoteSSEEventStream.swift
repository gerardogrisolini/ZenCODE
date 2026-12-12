//
//  RemoteSSEEventStream.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 20/07/26.
//

import Foundation

/// A decoded server-sent event.
public struct RemoteSSEEvent: Sendable, Equatable {
    public let event: String?
    public let data: String
    public let id: String?
    public let retryMilliseconds: Int?

    public init(
        event: String?,
        data: String,
        id: String?,
        retryMilliseconds: Int?
    ) {
        self.event = event
        self.data = data
        self.id = id
        self.retryMilliseconds = retryMilliseconds
    }
}

/// The stream produced no data for the configured post-head idle timeout.
///
/// Mirrors the WebSocket path's per-receive idle timeout (`nil` disables it):
/// a stalled SSE body would otherwise park the NIO read forever, because the
/// request timeout only covers connect plus the response head. Thrown after
/// the stream's lifetime token has torn the channel down, so the generation
/// surfaces a clear error instead of hanging.
public struct RemoteSSEIdleTimeoutError: Error, Sendable, Equatable, LocalizedError {
    /// The configured idle budget in nanoseconds. Zero is never produced; the
    /// stream only throws this once the budget exceeded a strictly positive
    /// value.
    public let timeoutNanoseconds: UInt64

    init(timeoutNanoseconds: UInt64) {
        self.timeoutNanoseconds = timeoutNanoseconds
    }

    public var errorDescription: String? {
        let seconds = timeoutNanoseconds / 1_000_000_000
        return "SSE stream stalled: no data for \(seconds)s (idle timeout)"
    }
}

public enum RemoteSSEParsingError: Error, Sendable, Equatable, LocalizedError {
    case lineLimitExceeded(maximumBytes: Int)
    case eventLimitExceeded(maximumBytes: Int)

    public var errorDescription: String? {
        switch self {
        case .lineLimitExceeded(let maximumBytes):
            return "SSE line exceeds the \(maximumBytes)-byte limit."
        case .eventLimitExceeded(let maximumBytes):
            return "SSE event exceeds the \(maximumBytes)-byte limit."
        }
    }
}

/// The complete SSE response exceeded its absolute body budget. Kept separate
/// from per-line/event parser errors because an unlimited sequence of individually
/// valid events is a stream-lifetime failure, not malformed SSE syntax.
public struct RemoteSSEStreamLimitError: Error, Sendable, Equatable, LocalizedError {
    public let maximumBytes: Int

    public init(maximumBytes: Int) {
        self.maximumBytes = maximumBytes
    }

    public var errorDescription: String? {
        "SSE stream exceeds the \(maximumBytes)-byte limit."
    }
}

/// A unicast SSE sequence layered over `RemoteHTTPBody`.
public struct RemoteSSEEventStream: AsyncSequence, Sendable {
    public typealias Element = RemoteSSEEvent

    /// Post-head idle budget: no body bytes for this long aborts the stream.
    /// Every received chunk (including SSE heartbeat comments) resets it.
    ///
    /// Mirrors the WebSocket path's configuration mechanism: an optional
    /// nanosecond knob where `nil` disables the watchdog. The default is
    /// deliberately generous — thinking models can stay silent for minutes
    /// between legitimate events — and reuses the WS convention so both paths
    /// can be tuned through one code-level knob.
    public static let defaultIdleTimeoutNanoseconds: UInt64 = 300 * 1_000_000_000
    public static let defaultMaximumLineBytes = 1 * 1_024 * 1_024
    public static let defaultMaximumEventBytes = 8 * 1_024 * 1_024
    /// Absolute response-body budget. Per-line and per-event limits do not stop
    /// an endless provider from sending an unlimited number of small deltas.
    public static let defaultMaximumStreamBytes = 64 * 1_024 * 1_024
    /// Total time a consumer that stopped at its own end marker (`[DONE]`, a
    /// terminal event) may spend reading the rest of the response, so that the
    /// connection can return to the keep-alive pool; see
    /// `AsyncIterator.drainToEnd(budget:maximumBytes:)`.
    static let defaultDrainBudget: Duration = .milliseconds(200)
    /// Most bytes that read may discard before the connection is closed instead.
    static let defaultDrainMaximumBytes = 64 * 1_024

    private let body: RemoteHTTPBody
    private let idleTimeoutNanoseconds: UInt64?
    private let maximumLineBytes: Int
    private let maximumEventBytes: Int
    private let maximumStreamBytes: Int

    /// Creates an SSE decoder over the unicast body. The idle watchdog is
    /// enabled by default with `defaultIdleTimeoutNanoseconds`; `nil` or a
    /// non-positive value disables it, mirroring the WebSocket path's
    /// optional timeout knob.
    public init(
        body: RemoteHTTPBody,
        idleTimeoutNanoseconds: UInt64? = defaultIdleTimeoutNanoseconds,
        maximumLineBytes: Int = defaultMaximumLineBytes,
        maximumEventBytes: Int = defaultMaximumEventBytes,
        maximumStreamBytes: Int = defaultMaximumStreamBytes
    ) {
        self.body = body
        self.idleTimeoutNanoseconds = (idleTimeoutNanoseconds ?? 0) > 0
            ? idleTimeoutNanoseconds
            : nil
        self.maximumLineBytes = Swift.max(1, maximumLineBytes)
        self.maximumEventBytes = Swift.max(1, maximumEventBytes)
        self.maximumStreamBytes = Swift.max(1, maximumStreamBytes)
    }

    public func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(
            body: body,
            idleTimeoutNanoseconds: idleTimeoutNanoseconds,
            maximumLineBytes: maximumLineBytes,
            maximumEventBytes: maximumEventBytes,
            maximumStreamBytes: maximumStreamBytes
        )
    }

    public struct AsyncIterator: AsyncIteratorProtocol {
        private var bodyIterator: RemoteHTTPBody.AsyncIterator
        private let idleTimeoutNanoseconds: UInt64?
        private var lineBytes: [UInt8] = []
        private var pendingEvents: [RemoteSSEEvent] = []
        private var builder = EventBuilder()
        private var reachedEnd = false
        private var previousByteWasCR = false
        private let maximumLineBytes: Int
        private let maximumEventBytes: Int
        private let maximumStreamBytes: Int
        private var consumedStreamBytes = 0

        fileprivate init(
            body: RemoteHTTPBody,
            idleTimeoutNanoseconds: UInt64?,
            maximumLineBytes: Int,
            maximumEventBytes: Int,
            maximumStreamBytes: Int
        ) {
            bodyIterator = body.makeAsyncIterator()
            self.idleTimeoutNanoseconds = idleTimeoutNanoseconds
            self.maximumLineBytes = maximumLineBytes
            self.maximumEventBytes = maximumEventBytes
            self.maximumStreamBytes = maximumStreamBytes
        }

        public mutating func next() async throws -> RemoteSSEEvent? {
            if !pendingEvents.isEmpty {
                return pendingEvents.removeFirst()
            }
            guard !reachedEnd else {
                return nil
            }

            while let chunk = try await bodyIterator.next(
                idleTimeoutNanoseconds: idleTimeoutNanoseconds
            ) {
                guard chunk.count <= maximumStreamBytes - consumedStreamBytes else {
                    throw RemoteSSEStreamLimitError(
                        maximumBytes: maximumStreamBytes
                    )
                }
                consumedStreamBytes += chunk.count
                try consume(chunk)
                if !pendingEvents.isEmpty {
                    return pendingEvents.removeFirst()
                }
            }

            reachedEnd = true
            if !lineBytes.isEmpty {
                try consumeLine(lineBytes)
                lineBytes.removeAll(keepingCapacity: false)
            }
            if let event = builder.finish() {
                builder = EventBuilder()
                return event
            }
            return nil
        }

        /// Reads what is left of the response body and discards it, for a
        /// consumer that stops at its own end marker before the body ended.
        ///
        /// The connection pool only takes back a connection whose body was read
        /// to its end, so a consumer that leaves the loop on `[DONE]` would
        /// close a connection that is otherwise reusable. The bytes are thrown
        /// away without reaching the SSE parser: events, comments and parse
        /// limits no longer matter once the consumer has its result.
        ///
        /// The read is bounded twice. `budget` is a total deadline, not a
        /// per-read timeout: every read gets the time that is left, so a peer
        /// that keeps sending small chunks cannot extend it. `maximumBytes` caps
        /// the bytes discarded. When either limit is hit, when a read fails, or
        /// when the task is cancelled, the connection is closed exactly as if
        /// the iterator had been abandoned; the error is swallowed, because the
        /// consumer's result must not depend on this courtesy read.
        ///
        /// Call it only on an iterator whose `next()` has not thrown.
        ///
        /// - Returns: `true` when the body ended within the limits, which puts
        ///   a keep-alive connection back in the pool; `false` otherwise.
        @discardableResult
        mutating func drainToEnd(
            budget: Duration = RemoteSSEEventStream.defaultDrainBudget,
            maximumBytes: Int = RemoteSSEEventStream.defaultDrainMaximumBytes
        ) async -> Bool {
            pendingEvents.removeAll()
            lineBytes.removeAll()
            builder = EventBuilder()
            previousByteWasCR = false
            guard !reachedEnd else {
                return true
            }
            guard !Task.isCancelled else {
                bodyIterator.cancel()
                return false
            }

            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: budget)
            var discardedBytes = 0
            do {
                while true {
                    // A zero timeout would disable the idle watchdog of the
                    // read, so an exhausted budget ends the drain here.
                    let remaining = Self.nanoseconds(
                        of: clock.now.duration(to: deadline)
                    )
                    guard remaining > 0 else {
                        bodyIterator.cancel()
                        return false
                    }
                    // On expiry or cancellation `next(idleTimeoutNanoseconds:)`
                    // invalidates the lifetime token itself before it throws.
                    guard let chunk = try await bodyIterator.next(
                        idleTimeoutNanoseconds: remaining
                    ) else {
                        reachedEnd = true
                        return true
                    }
                    discardedBytes += chunk.count
                    guard discardedBytes <= maximumBytes else {
                        bodyIterator.cancel()
                        return false
                    }
                }
            } catch {
                return false
            }
        }

        /// A positive `duration` in whole nanoseconds, at least one; zero for
        /// an exhausted one.
        private static func nanoseconds(of duration: Duration) -> UInt64 {
            guard duration > .zero else {
                return 0
            }
            let components = duration.components
            let seconds = UInt64(Swift.min(components.seconds, 86_400))
            let fraction = UInt64(components.attoseconds / 1_000_000_000)
            return Swift.max(1, seconds * 1_000_000_000 + fraction)
        }

        private mutating func consume(_ chunk: Data) throws {
            for byte in chunk {
                if previousByteWasCR {
                    previousByteWasCR = false
                    if byte == 0x0A { // CRLF was already consumed at CR.
                        continue
                    }
                }
                if byte == 0x0A || byte == 0x0D { // LF or CR
                    try consumeLine(lineBytes)
                    lineBytes.removeAll(keepingCapacity: true)
                    previousByteWasCR = byte == 0x0D
                } else {
                    guard lineBytes.count < maximumLineBytes else {
                        throw RemoteSSEParsingError.lineLimitExceeded(
                            maximumBytes: maximumLineBytes
                        )
                    }
                    lineBytes.append(byte)
                }
            }
        }

        private mutating func consumeLine(_ bytes: [UInt8]) throws {
            guard !bytes.isEmpty else {
                if let event = builder.finish() {
                    pendingEvents.append(event)
                }
                builder = EventBuilder()
                return
            }

            // Comments are intentionally ignored, including heartbeat lines.
            guard bytes.first != 0x3A else { // ':'
                return
            }
            let line = String(decoding: bytes, as: UTF8.self)
            let separator = line.firstIndex(of: ":")
            let field: String
            let rawValue: String
            if let separator {
                field = String(line[..<separator])
                var value = String(line[line.index(after: separator)...])
                if value.first == " " {
                    value.removeFirst()
                }
                rawValue = value
            } else {
                field = line
                rawValue = ""
            }

            switch field {
            case "event":
                builder.event = rawValue
            case "data":
                try builder.appendDataLine(
                    rawValue,
                    maximumEventBytes: maximumEventBytes
                )
            case "id":
                // Per the SSE spec, an id containing NUL is ignored.
                if !rawValue.utf8.contains(0) {
                    builder.id = rawValue
                }
            case "retry":
                builder.retryMilliseconds = Int(rawValue)
            default:
                break
            }
        }
    }

    private struct EventBuilder {
        var event: String?
        var dataLines: [String] = []
        var id: String?
        var retryMilliseconds: Int?
        var dataBytes = 0

        mutating func appendDataLine(
            _ line: String,
            maximumEventBytes: Int
        ) throws {
            let separatorBytes = dataLines.isEmpty ? 0 : 1
            let addedBytes = line.utf8.count + separatorBytes
            guard addedBytes <= maximumEventBytes - dataBytes else {
                throw RemoteSSEParsingError.eventLimitExceeded(
                    maximumBytes: maximumEventBytes
                )
            }
            dataLines.append(line)
            dataBytes += addedBytes
        }

        mutating func finish() -> RemoteSSEEvent? {
            guard !dataLines.isEmpty else {
                return nil
            }
            return RemoteSSEEvent(
                event: event,
                data: dataLines.joined(separator: "\n"),
                id: id,
                retryMilliseconds: retryMilliseconds
            )
        }
    }
}
