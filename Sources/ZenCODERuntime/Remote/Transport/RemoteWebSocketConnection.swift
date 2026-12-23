//
//  RemoteWebSocketConnection.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 20/07/26.
//

import Foundation
import Synchronization

/// Nil-safe holder for a single parked WebSocket receive continuation, so a
/// caller cancellation and the read loop can both try to resume it without
/// ever resuming a `CheckedContinuation` twice.
final class RemoteWebSocketReadHolder: Sendable {
    private struct State: Sendable {
        var continuation: CheckedContinuation<RemoteWebSocketFrame?, any Error>?
    }

    private let state: Mutex<State>

    init(_ continuation: CheckedContinuation<RemoteWebSocketFrame?, any Error>) {
        state = Mutex(State(continuation: continuation))
    }

    func resume(returning frame: RemoteWebSocketFrame?) {
        let continuation = state.withLock { state in
            defer { state.continuation = nil }
            return state.continuation
        }
        continuation?.resume(returning: frame)
    }

    func resume(throwing error: any Error) {
        let continuation = state.withLock { state in
            defer { state.continuation = nil }
            return state.continuation
        }
        continuation?.resume(throwing: error)
    }
}

/// Actor-isolated WebSocket connection returned by `RemoteTransportCore`.
///
/// This is a thin public handle. All NIO state, queues, waiters and frame
/// handling live in the internal `RemoteWebSocketDriver` actor, and this handle
/// retains the driver together with a `RemoteTransportLifetimeToken`. Releasing
/// the last reference to the connection closes the channel and tears down the
/// scoped run-task, so a caller that stops using an upgraded connection can no
/// longer leak the driver actor the run-task retains.
///
/// All access to NIO's inbound stream and outbound writer remains inside the
/// `executeThenClose` scope that owns the channel. Public operations are queued
/// by the driver and serviced by two scoped loops: one drains write requests,
/// the other drains read requests. Keeping the loops independent is required
/// for correctness: a caller must be able to send a frame while another caller
/// is already parked on `receive()`, otherwise a request/response protocol over
/// an idle connection deadlocks. Delegating to the reentrant driver actor
/// preserves that property.
public actor RemoteWebSocketConnection {
    let driver: RemoteWebSocketDriver
    private let lifetime: RemoteTransportLifetimeToken

    init(
        driver: RemoteWebSocketDriver,
        lifetime: RemoteTransportLifetimeToken
    ) {
        self.driver = driver
        self.lifetime = lifetime
    }

    /// Sends one WebSocket frame. Client frames are always masked as required
    /// by RFC 6455, including control frames.
    public func send(_ frame: RemoteWebSocketFrame) async throws {
        try await driver.send(frame)
    }

    /// Receives one frame, or `nil` after a clean peer/channel closure.
    public func receive() async throws -> RemoteWebSocketFrame? {
        try await driver.receive()
    }

    /// Sends a close control frame and closes the underlying transport channel.
    /// Callers that require the peer close acknowledgement can use `send(.close)`
    /// followed by `receive()` instead.
    public func close(
        code: UInt16 = 1000,
        reason: String? = nil
    ) async throws {
        try await driver.close(code: code, reason: reason)
    }
}
