//
//  RealtimeSockets.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Synchronization

// MARK: - Production sockets

/// The production sockets of the live connection.
package enum RealtimeSockets {
    /// How long a WebSocket upgrade may take.
    private static let connectTimeout: Duration = .seconds(30)
    /// How long a close may wait for the close frame to be written before the
    /// channel is closed anyway.
    fileprivate static let closeGracePeriod: Duration = .seconds(2)

    /// A factory that opens a WebSocket to `match` over `transport`. Every call
    /// opens a new connection.
    package static func production(
        transport: RemoteTransportCore,
        match: RealtimeModelMatch
    ) -> RealtimeSocketFactory {
        production(transport: transport, request: webSocketRequest(for: match))
    }

    /// A factory that opens a WebSocket to `url` with `headers` over
    /// `transport`, for a connection that no model match describes. Every call
    /// opens a new connection.
    package static func production(
        transport: RemoteTransportCore,
        url: URL,
        headers: [RemoteHTTPHeader]
    ) -> RealtimeSocketFactory {
        production(
            transport: transport,
            request: RemoteWebSocketRequest(url: url, headers: headers, timeout: connectTimeout)
        )
    }

    private static func production(
        transport: RemoteTransportCore,
        request: RemoteWebSocketRequest
    ) -> RealtimeSocketFactory {
        {
            let connection = try await transport.connectWebSocket(request)
            return RemoteRealtimeSocket(connection: connection)
        }
    }

    /// The upgrade request of `match`: its endpoint (which never contains the
    /// API key) and its authentication headers.
    package static func webSocketRequest(for match: RealtimeModelMatch) -> RemoteWebSocketRequest {
        RemoteWebSocketRequest(url: match.endpoint, headers: match.headers, timeout: connectTimeout)
    }
}

/// Adapts a transport WebSocket to ``RealtimeSocket``. It reassembles the
/// frames and maps the close codes and the transport errors to
/// `RealtimeFailure`. Only the single reader of the live connection calls
/// `receive()`.
private actor RemoteRealtimeSocket: RealtimeSocket {
    private let connection: RemoteWebSocketConnection
    private var assembler = RealtimeFrameAssembler()

    init(connection: RemoteWebSocketConnection) {
        self.connection = connection
    }

    func send(_ text: String) async throws {
        do {
            try await connection.send(.text(text))
        } catch {
            throw Self.mapped(error)
        }
    }

    func receive() async throws -> String? {
        while true {
            let frame: RemoteWebSocketFrame?
            do {
                frame = try await connection.receive()
            } catch {
                throw Self.mapped(error)
            }
            // The transport reports a clean closure of the channel as `nil`.
            guard let frame else {
                return nil
            }
            switch try assembler.append(frame) {
            case .pending:
                continue
            case let .message(text):
                return text
            case .closed:
                return nil
            }
        }
    }

    /// Sends the close frame and closes the channel. If the frame is not
    /// written within the grace period, or the caller is cancelled, the close
    /// is cancelled, which makes the transport close the channel at once.
    func close() async {
        let connection = connection
        let closing = Task(name: "Realtime socket close") {
            _ = try? await connection.close(code: 1000)
        }
        let deadline = Task(name: "Realtime socket close deadline") {
            guard (try? await Task.sleep(for: RealtimeSockets.closeGracePeriod)) != nil else {
                return
            }
            closing.cancel()
        }
        await withTaskCancellationHandler {
            await closing.value
        } onCancel: {
            closing.cancel()
        }
        deadline.cancel()
    }

    private static func mapped(_ error: any Error) -> any Error {
        if error is CancellationError {
            return error
        }
        return RealtimeFailure.transportFailure(error)
    }
}

// MARK: - Handshake gate

/// A one-shot gate that the handshake waits on. It resolves exactly once, with
/// success or a failure, from any thread, and a cancelled wait resolves it with
/// `CancellationError` so that the waiting task is never left parked.
final class RealtimeHandshakeGate: Sendable {
    private enum State: Sendable {
        case waiting
        case parked(CheckedContinuation<Void, any Error>)
        case resolved(Result<Void, any Error>)
    }

    private let state = Mutex<State>(.waiting)

    /// Suspends until the gate is resolved. Only one task may wait.
    func wait() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let outcome: Result<Void, any Error>? = state.withLock { state in
                    switch state {
                    case let .resolved(result):
                        return result
                    case .waiting:
                        state = .parked(continuation)
                        return nil
                    case .parked:
                        return .failure(RealtimeFailure(.unknown))
                    }
                }
                if let outcome {
                    continuation.resume(with: outcome)
                }
            }
        } onCancel: {
            resolve(.failure(CancellationError()))
        }
    }

    /// Resolves the gate; later calls have no effect.
    func resolve(_ result: Result<Void, any Error>) {
        let parked: CheckedContinuation<Void, any Error>? = state.withLock { state in
            switch state {
            case .resolved:
                return nil
            case .waiting:
                state = .resolved(result)
                return nil
            case let .parked(continuation):
                state = .resolved(result)
                return continuation
            }
        }
        parked?.resume(with: result)
    }
}
