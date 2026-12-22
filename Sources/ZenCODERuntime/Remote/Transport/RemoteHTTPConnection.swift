//
//  RemoteHTTPConnection.swift
//  ZenCODE
//

import Foundation
import NIOCore
import NIOHTTP1
import Synchronization

/// One HTTP/1.1 client connection and the hand-over of exchanges to its
/// run-task.
///
/// The run-task stays inside `NIOAsyncChannel.executeThenClose` for the whole
/// life of the channel and serves one exchange at a time, never two: there is
/// no pipelining. Between two exchanges it is parked in ``nextExchange()``
/// while the connection sits in the pool.
final class RemoteHTTPConnection: Sendable {
    typealias AsyncChannel = NIOAsyncChannel<HTTPClientResponsePart, HTTPClientRequestPart>

    private enum Phase {
        /// Owned by an opener that has not submitted its exchange yet.
        case reserved
        /// An exchange was submitted and the run-task has not taken it yet.
        case assigned(RemoteHTTPExchange)
        case serving(RemoteHTTPExchange)
        /// Parked for reuse.
        case idle
        case closed
    }

    private struct State {
        var phase = Phase.reserved
        var waiter: CheckedContinuation<RemoteHTTPExchange?, Never>?
        var runTask: Task<Void, Never>?
        /// The exchange being served was cancelled: the connection is never
        /// parked again.
        var isCancelled = false
        /// The unusable handler of ``closeWhenUnusable(removingFrom:)`` was
        /// installed.
        var isWatchingForUnusable = false
    }

    let key: RemoteHTTPConnectionPool.Key
    let asyncChannel: AsyncChannel
    private let connectionGuard: RemoteHTTPConnectionGuard
    private let closeGate: RemoteTransportCloseGate
    private let state = Mutex(State())

    var channel: any Channel {
        asyncChannel.channel
    }

    /// Whether the channel is active and nothing arrived on it between two
    /// exchanges.
    var isReusable: Bool {
        asyncChannel.channel.isActive && connectionGuard.isReusable
    }

    init(
        key: RemoteHTTPConnectionPool.Key,
        asyncChannel: AsyncChannel,
        connectionGuard: RemoteHTTPConnectionGuard,
        closeGate: RemoteTransportCloseGate
    ) {
        self.key = key
        self.asyncChannel = asyncChannel
        self.connectionGuard = connectionGuard
        self.closeGate = closeGate
    }

    /// Called by the run-task once it consumed the `.end` of a response,
    /// before the connection is parked: waits for the event loop to finish the
    /// read that carried the `.end`, then tells whether the connection is still
    /// reusable.
    ///
    /// Whatever follows a response in the same read is unsolicited and
    /// discards the connection (see ``RemoteHTTPInboundBytesGuard``), but only
    /// once the event loop reaches it. With the NIO in use, the run-task cannot
    /// see the `.end` before that: `NIOAsyncChannelHandler` hands the decoded
    /// parts of a read to the stream only in `channelReadComplete`, after the
    /// whole read went through the pipeline. This method does not rely on that
    /// detail of NIO. Were the parts delivered earlier, the run-task could
    /// consume the `.end` while the loop is still decoding the rest of the
    /// read, and park a connection just before it is discarded, which would
    /// then fail the request that takes it from the pool. A task submitted to
    /// the event loop runs after the read in progress, so its verdict covers
    /// the whole read.
    func confirmResponseEnd() async -> Bool {
        let connectionGuard = self.connectionGuard
        let isReusable = try? await asyncChannel.channel.eventLoop.submit {
            connectionGuard.isReusable
        }.get()
        return isReusable == true
    }

    /// The single wiring between the connection and `pool` for when the
    /// connection stops being reusable (its peer closed it, or input arrived
    /// between two exchanges): it leaves `pool` and, when it is idle or
    /// reserved, is closed, which also ends a run-task parked in
    /// ``nextExchange()`` and makes a later ``submit(_:)`` fail. A connection
    /// serving an exchange is left to that exchange, which sees the failure.
    /// Runs at once, on the calling thread, when the connection is already
    /// unusable.
    ///
    /// The pool installs it the first time it parks the connection, before the
    /// connection becomes idle, and not when the connection is opened: a new
    /// connection reaches its first exchange without it, so that a failure
    /// before the first request (a TLS handshake) cannot close the connection
    /// under its opener and is left to the exchange (see
    /// ``RemoteHTTPConnectionGuard``). A connection the pool hands out again is
    /// covered by the handler it already has. Calling it again does nothing.
    ///
    /// The handler holds the connection and the pool weakly: the pool holds
    /// its idle connections, and the guard that keeps the handler lives as
    /// long as the channel.
    func closeWhenUnusable(removingFrom pool: RemoteHTTPConnectionPool) {
        let isFirstCall = state.withLock { state -> Bool in
            defer { state.isWatchingForUnusable = true }
            return !state.isWatchingForUnusable
        }
        guard isFirstCall else {
            return
        }
        connectionGuard.setUnusableHandler { [weak self, weak pool] in
            guard let self else {
                return
            }
            pool?.remove(self)
            closeIfUnused()
        }
    }

    /// Records the run-task, cancelling it when its exchange was cancelled
    /// before the task was known.
    func attach(runTask: Task<Void, Never>) {
        let cancelNow = state.withLock { state -> Bool in
            if case .closed = state.phase {
                return false
            }
            state.runTask = runTask
            return state.isCancelled
        }
        if cancelNow {
            runTask.cancel()
        }
    }

    /// Hands `exchange` to the run-task. Fails when the connection was closed
    /// after it was reserved.
    func submit(_ exchange: RemoteHTTPExchange) -> Bool {
        let result = state.withLock { state -> (Bool, CheckedContinuation<RemoteHTTPExchange?, Never>?) in
            guard case .reserved = state.phase else {
                return (false, nil)
            }
            guard let waiter = state.waiter else {
                state.phase = .assigned(exchange)
                return (true, nil)
            }
            state.waiter = nil
            state.phase = .serving(exchange)
            return (true, waiter)
        }
        result.1?.resume(returning: exchange)
        return result.0
    }

    /// The run-task's wait for its next exchange; `nil` ends the run.
    func nextExchange() async -> RemoteHTTPExchange? {
        await withCheckedContinuation { continuation in
            let immediate = state.withLock { state -> RemoteHTTPExchange?? in
                switch state.phase {
                case let .assigned(exchange):
                    state.phase = .serving(exchange)
                    return .some(exchange)
                case .closed, .serving:
                    return .some(nil)
                case .reserved, .idle:
                    state.waiter = continuation
                    return nil
                }
            }
            if let immediate {
                continuation.resume(returning: immediate)
            }
        }
    }

    /// Cancels the run-task when it still serves `exchange`. A connection whose
    /// exchange already ended and that was parked for reuse is left alone.
    func cancel(_ exchange: RemoteHTTPExchange) {
        let runTask = state.withLock { state -> Task<Void, Never>? in
            switch state.phase {
            case let .assigned(current), let .serving(current):
                guard current === exchange else {
                    return nil
                }
                state.isCancelled = true
                return state.runTask
            case .reserved, .idle, .closed:
                return nil
            }
        }
        runTask?.cancel()
    }

    /// Serving `exchange` → idle. Fails when the exchange was cancelled or the
    /// connection is no longer reusable.
    func park(after exchange: RemoteHTTPExchange) -> Bool {
        state.withLock { state in
            guard case let .serving(current) = state.phase,
                  current === exchange,
                  !state.isCancelled,
                  connectionGuard.isReusable else {
                return false
            }
            state.phase = .idle
            return true
        }
    }

    /// Idle → reserved, only while the connection is still reusable: a
    /// connection that received EOF, a close from its peer, or unsolicited
    /// input is never handed out.
    func reserve() -> Bool {
        state.withLock { state in
            guard case .idle = state.phase, isReusable else {
                return false
            }
            state.phase = .reserved
            return true
        }
    }

    /// Closes a connection no exchange is using (idle or reserved) and ends its
    /// run-task. A connection that is serving an exchange is left to it.
    func closeIfUnused() {
        let result = state.withLock { state -> (Bool, CheckedContinuation<RemoteHTTPExchange?, Never>?) in
            switch state.phase {
            case .idle, .reserved:
                state.phase = .closed
                defer { state.waiter = nil }
                return (true, state.waiter)
            case .assigned, .serving, .closed:
                return (false, nil)
            }
        }
        guard result.0 else {
            return
        }
        closeGate.close(asyncChannel.channel)
        result.1?.resume(returning: nil)
    }

    /// Resumes the run-task wherever it is parked, for the shutdown of an owned
    /// event-loop group: the driver of the exchange being served is abandoned,
    /// an unused connection is closed.
    func abandon() async {
        let exchange = state.withLock { state -> RemoteHTTPExchange? in
            switch state.phase {
            case let .assigned(exchange), let .serving(exchange):
                return exchange
            case .reserved, .idle, .closed:
                return nil
            }
        }
        if let exchange {
            await exchange.bodyStorage.abandon()
        } else {
            closeIfUnused()
        }
    }

    /// Called by the run-task once `executeThenClose` returned. Returns the
    /// exchange the run still owned, if any.
    func finishRun() -> RemoteHTTPExchange? {
        let result = state.withLock { state -> (RemoteHTTPExchange?, CheckedContinuation<RemoteHTTPExchange?, Never>?) in
            let exchange: RemoteHTTPExchange? = switch state.phase {
            case let .assigned(exchange), let .serving(exchange):
                exchange
            case .reserved, .idle, .closed:
                nil
            }
            state.phase = .closed
            state.runTask = nil
            defer { state.waiter = nil }
            return (exchange, state.waiter)
        }
        result.1?.resume(returning: nil)
        return result.0
    }
}
