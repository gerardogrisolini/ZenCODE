//
//  RemoteHTTPConnectionPool.swift
//  ZenCODE
//
//  Keep-alive reuse of the HTTP/1.1 connections of the remote transport.
//

import Foundation
import NIOCore
import NIOHTTP1
import Synchronization

/// Limits of the idle HTTP/1.1 connections one transport keeps for reuse.
struct RemoteHTTPConnectionPoolConfiguration: Sendable {
    /// How long a connection may stay idle and still be reused. Deliberately
    /// well below the keep-alive timeouts servers usually apply (60 seconds and
    /// more), so that a reused connection is rarely one the server is closing.
    var idleTimeout: Duration = .seconds(20)
    /// Idle connections kept for one endpoint.
    var maximumIdleConnectionsPerEndpoint = 4
    /// Idle connections kept for all endpoints together.
    var maximumIdleConnections = 16
    /// Monotonic clock deciding whether an idle connection is still within
    /// its idle timeout when a request asks for it; injected by tests. The
    /// timer that closes an expired connection runs on real time.
    var now: @Sendable () -> ContinuousClock.Instant = { .now }

    static let `default` = Self()
}

/// One request/response exchange on an HTTP/1.1 connection: the values the
/// connection's run-task needs to write the request and drive its response.
final class RemoteHTTPExchange: Sendable {
    let request: RemoteHTTPStreamingRequest
    let endpoint: RemoteTransportEndpoint
    let bodyStorage: RemoteHTTPBodyStorage
    let lease: RemoteChannelLease
    /// Tells the exchange's lifetime token, held weakly, that the run no longer
    /// serves it.
    let runDidFinish: @Sendable () -> Void

    init(
        request: RemoteHTTPStreamingRequest,
        endpoint: RemoteTransportEndpoint,
        bodyStorage: RemoteHTTPBodyStorage,
        lease: RemoteChannelLease,
        runDidFinish: @escaping @Sendable () -> Void
    ) {
        self.request = request
        self.endpoint = endpoint
        self.bodyStorage = bodyStorage
        self.lease = lease
        self.runDidFinish = runDidFinish
    }
}

/// The exchange state of one HTTP/1.1 client connection, kept by its event
/// loop and shared by the two handlers that guard the connection:
/// ``RemoteHTTPInboundBytesGuard`` before the HTTP codec and
/// ``RemoteHTTPResponsePartGuard`` after it.
///
/// The phase changes on the event loop, as the parts cross the pipeline: the
/// `.end` of a response going in ends the exchange, the head of the next
/// request going out starts the next one. Between the two nothing may come in.
/// Bytes, a response part, or an error that arrive then are unsolicited: the
/// channel is closed without forwarding them, so they can never become the
/// response of the next request, and the connection is no longer reusable.
///
/// A new connection starts in its own phase, before any request: bytes and
/// response parts are unsolicited there too (a server that speaks first breaks
/// the protocol), but an error is not. It is the failure of the connection
/// itself, a TLS handshake that did not complete for one, and it is forwarded
/// to the stream, so that the first exchange, which is about to use the
/// connection, sees it as the outcome of its own request.
///
/// Because nothing is forwarded between two exchanges, the inbound buffer of
/// the `NIOAsyncChannel` holds nothing once the run-task consumed the `.end`
/// of a response: everything forwarded before it was consumed before it. A
/// parked connection therefore never holds response parts for the next
/// exchange; the end of the channel is the only event that can still be
/// buffered there.
final class RemoteHTTPConnectionGuard: Sendable {
    private enum Phase {
        /// A new connection: no request head went out yet.
        case fresh
        /// No request is outstanding after a first exchange: from the `.end` of
        /// a response to the head of the next request.
        case betweenExchanges
        /// A request head went out and its response has not ended.
        case exchanging
        /// Unsolicited input arrived outside an exchange and the channel was
        /// closed.
        case discarded
    }

    private struct State {
        var phase = Phase.fresh
        var isInactive = false
        var onUnusable: (@Sendable () -> Void)?
    }

    private let state = Mutex(State())

    /// Whether the connection can serve another exchange: nothing unsolicited
    /// arrived and the channel did not end. Read off the event loop by the
    /// pool.
    var isReusable: Bool {
        state.withLock { state in
            if case .discarded = state.phase {
                return false
            }
            return !state.isInactive
        }
    }

    /// Records what to run once the connection is no longer reusable, because
    /// unsolicited input arrived or the channel ended; runs it at once when
    /// that already happened. It runs at most once: on the event loop when the
    /// connection becomes unusable later, on the calling thread, before this
    /// returns, when it already is. Call it without holding a lock the handler
    /// takes.
    func setUnusableHandler(_ handler: @escaping @Sendable () -> Void) {
        let runNow = state.withLock { state -> Bool in
            if case .discarded = state.phase {
                return true
            }
            guard !state.isInactive else {
                return true
            }
            state.onUnusable = handler
            return false
        }
        if runNow {
            handler()
        }
    }

    // MARK: Event loop

    /// Whether inbound input belongs to an exchange.
    fileprivate var acceptsInput: Bool {
        state.withLock { state in
            if case .exchanging = state.phase {
                return true
            }
            return false
        }
    }

    /// Whether an inbound error is forwarded: during an exchange, and on a
    /// new connection before its first request, whose exchange then fails with
    /// it. Between two exchanges it is unsolicited like any other input.
    fileprivate var acceptsError: Bool {
        state.withLock { state in
            switch state.phase {
            case .fresh, .exchanging:
                return true
            case .betweenExchanges, .discarded:
                return false
            }
        }
    }

    /// The `.end` of the response is going in.
    fileprivate func responseWillEnd() {
        state.withLock { state in
            if case .exchanging = state.phase {
                state.phase = .betweenExchanges
            }
        }
    }

    /// A request part is going out; its head starts the next exchange.
    /// Returns `false` when the connection was discarded, in which case the
    /// part must not be written.
    fileprivate func admitsRequestPart(isHead: Bool) -> Bool {
        state.withLock { state in
            if case .discarded = state.phase {
                return false
            }
            if isHead {
                state.phase = .exchanging
            }
            return true
        }
    }

    /// Closes the channel for unsolicited input. The first call also reports
    /// the connection as unusable.
    fileprivate func discard(closing context: ChannelHandlerContext) {
        let handler = state.withLock { state -> (@Sendable () -> Void)? in
            state.phase = .discarded
            defer { state.onUnusable = nil }
            return state.onUnusable
        }
        context.close(promise: nil)
        handler?()
    }

    fileprivate func becomeInactive() {
        let handler = state.withLock { state -> (@Sendable () -> Void)? in
            state.isInactive = true
            defer { state.onUnusable = nil }
            return state.onUnusable
        }
        handler?()
    }
}

/// First handler after TLS of an HTTP/1.1 client connection: it lets the
/// decrypted bytes reach the HTTP decoder only during an exchange.
///
/// The decoder keeps the start of an incomplete message to itself, without
/// emitting anything, so ``RemoteHTTPResponsePartGuard`` alone would let a
/// fragment of unsolicited response wait in the decoder and become the start
/// of the next response. Checking the bytes before the decoder closes that
/// gap. The last byte of every read is forwarded on its own: a response whose
/// `.end` came out of the rest of the read was followed by at least that
/// byte, which then arrives between two exchanges and discards the connection.
/// A response that ends exactly with the read leaves nothing behind.
final class RemoteHTTPInboundBytesGuard: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer

    /// Shared with the ``RemoteHTTPResponsePartGuard`` of the same channel.
    let connectionGuard: RemoteHTTPConnectionGuard

    init(connectionGuard: RemoteHTTPConnectionGuard) {
        self.connectionGuard = connectionGuard
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var buffer = Self.unwrapInboundIn(data)
        guard buffer.readableBytes > 0 else {
            return
        }
        if buffer.readableBytes > 1,
           let leading = buffer.readSlice(length: buffer.readableBytes - 1) {
            guard forward(leading, context: context) else {
                return
            }
        }
        forward(buffer, context: context)
    }

    @discardableResult
    private func forward(_ bytes: ByteBuffer, context: ChannelHandlerContext) -> Bool {
        guard connectionGuard.acceptsInput else {
            connectionGuard.discard(closing: context)
            return false
        }
        context.fireChannelRead(Self.wrapInboundOut(bytes))
        return true
    }
}

/// Last handler before the `NIOAsyncChannel` bridge of an HTTP/1.1 client
/// connection; see ``RemoteHTTPConnectionGuard``.
///
/// Inbound, it ends the exchange when the `.end` of the response passes and
/// closes the channel, without forwarding, on a part that arrives outside an
/// exchange or an error that arrives between two exchanges; an error on a new
/// connection, before its first request, is forwarded. Outbound, the head of a
/// request starts the next exchange, or is refused once the connection was
/// discarded. It also reports the end of the channel, which is how a
/// connection the peer closed leaves the pool at once.
final class RemoteHTTPResponsePartGuard: ChannelDuplexHandler {
    typealias InboundIn = HTTPClientResponsePart
    typealias InboundOut = HTTPClientResponsePart
    typealias OutboundIn = HTTPClientRequestPart
    typealias OutboundOut = HTTPClientRequestPart

    private let connectionGuard: RemoteHTTPConnectionGuard

    init(connectionGuard: RemoteHTTPConnectionGuard) {
        self.connectionGuard = connectionGuard
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard connectionGuard.acceptsInput else {
            connectionGuard.discard(closing: context)
            return
        }
        if case .end = Self.unwrapInboundIn(data) {
            connectionGuard.responseWillEnd()
        }
        context.fireChannelRead(data)
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        guard connectionGuard.acceptsError else {
            connectionGuard.discard(closing: context)
            return
        }
        context.fireErrorCaught(error)
    }

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        let isHead = if case .head = Self.unwrapOutboundIn(data) { true } else { false }
        guard connectionGuard.admitsRequestPart(isHead: isHead) else {
            // The connection was discarded after it was handed to this
            // request. The reader learns it at once, instead of waiting for
            // the end of a closing TLS channel.
            promise?.fail(ChannelError.ioOnClosedChannel)
            if isHead {
                context.fireErrorCaught(ChannelError.ioOnClosedChannel)
            }
            return
        }
        context.write(data, promise: promise)
    }

    func channelInactive(context: ChannelHandlerContext) {
        connectionGuard.becomeInactive()
        context.fireChannelInactive()
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        connectionGuard.becomeInactive()
    }
}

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
    fileprivate func park(after exchange: RemoteHTTPExchange) -> Bool {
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
    fileprivate func reserve() -> Bool {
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

/// Idle HTTP/1.1 connections of one `RemoteTransportCore`, kept for reuse.
///
/// A connection enters only through ``park(_:after:)``, after a response that
/// ended cleanly, and leaves through ``checkOut(_:)`` (reuse), its idle
/// timeout, the end of its channel, unsolicited input, a limit, or
/// ``shutdown()``, which also runs when the transport is released. Whatever
/// leaves without being reused is closed. WebSocket connections never enter.
///
/// There is no retry: when a reused connection turns out to be closed, the
/// request fails like any other connection failure. The idle timeout and the
/// liveness check of ``checkOut(_:)`` keep that window small.
final class RemoteHTTPConnectionPool: Sendable {
    /// The endpoint a connection can be reused for: scheme, host, port, and the
    /// whole TLS configuration (verification hostname and trust roots).
    struct Key: Hashable, Sendable {
        let isSecure: Bool
        let host: String
        let port: Int
        let serverName: String?
        let additionalTrustRootPEMs: [Data]

        init(endpoint: RemoteTransportEndpoint, tls: RemoteTransportTLSConfiguration) {
            isSecure = endpoint.isSecure
            host = endpoint.host.lowercased()
            port = endpoint.port
            // A cleartext connection has no TLS state to tell apart.
            serverName = endpoint.isSecure ? tls.serverName : nil
            additionalTrustRootPEMs = endpoint.isSecure ? tls.additionalTrustRootPEMs : []
        }
    }

    private struct Entry {
        let connection: RemoteHTTPConnection
        let idleSince: ContinuousClock.Instant
        /// Tells this stay in the pool from an earlier one of the same
        /// connection, for the expiry timer.
        let generation: UInt64
        /// The timer that closes the connection at the end of its idle
        /// timeout, cancelled when the connection leaves the pool before.
        var expiry: Scheduled<Void>?
    }

    private struct State {
        /// Per endpoint, ordered from least to most recently used.
        var entries: [Key: [Entry]] = [:]
        var count = 0
        var nextGeneration: UInt64 = 0
        var isShutDown = false
    }

    private let configuration: RemoteHTTPConnectionPoolConfiguration
    private let state = Mutex(State())

    init(configuration: RemoteHTTPConnectionPoolConfiguration = .default) {
        self.configuration = configuration
    }

    /// Number of idle connections.
    var idleConnectionCount: Int {
        state.withLock { $0.count }
    }

    /// Takes the most recently used idle connection for `key` that is still
    /// within its idle timeout and still reusable (see
    /// ``RemoteHTTPConnection/isReusable``). Expired and unusable connections
    /// found on the way are closed.
    func checkOut(_ key: Key) -> RemoteHTTPConnection? {
        let now = configuration.now()
        var removed: [Entry] = []
        let connection = state.withLock { state -> RemoteHTTPConnection? in
            guard !state.isShutDown, var entries = state.entries[key] else {
                return nil
            }
            defer {
                state.entries[key] = entries.isEmpty ? nil : entries
            }
            while let entry = entries.popLast() {
                state.count -= 1
                removed.append(entry)
                if entry.idleSince.duration(to: now) < configuration.idleTimeout,
                   entry.connection.reserve() {
                    return entry.connection
                }
            }
            return nil
        }
        for entry in removed {
            entry.expiry?.cancel()
            if entry.connection !== connection {
                entry.connection.closeIfUnused()
            }
        }
        return connection
    }

    /// Parks `connection` for reuse after `exchange`, whose response ended
    /// cleanly. Returns `false` when the connection must be closed instead: the
    /// caller cancelled or released the exchange (its lease is closed), the
    /// run-task was cancelled, or the connection is not reusable (its channel
    /// ended, or input arrived after the response). The pool is left unchanged,
    /// but the exchange's lease may already be detached when it is the
    /// connection's own checks that fail; that is harmless, because the caller
    /// closes the channel itself (the run-task leaves `executeThenClose`).
    ///
    /// On success the exchange's lease is detached, so no later close through
    /// it reaches a channel that now belongs to another request.
    ///
    /// The first time a connection is parked it also gets its unusable handler
    /// (see ``RemoteHTTPConnection/closeWhenUnusable(removingFrom:)``). That
    /// happens before the connection turns idle, hence before it can be taken
    /// from the pool, and before it has an entry. A handler that runs before
    /// `connection.park` leaves the connection, still serving, alone, and
    /// `connection.park` then refuses it, because the guard already reports it
    /// unusable. One that runs after it closes the connection; when that is
    /// before the entry exists it finds nothing to remove, and the recheck of
    /// ``RemoteHTTPConnection/isReusable`` that follows the insertion removes
    /// the entry. One that runs after the insertion removes the entry itself.
    func park(_ connection: RemoteHTTPConnection, after exchange: RemoteHTTPExchange) -> Bool {
        guard !Task.isCancelled,
              connection.isReusable,
              !state.withLock({ $0.isShutDown }),
              exchange.lease.detach() else {
            return false
        }
        connection.closeWhenUnusable(removingFrom: self)
        guard connection.park(after: exchange) else {
            return false
        }
        exchange.runDidFinish()

        let now = configuration.now()
        var evicted: [Entry] = []
        let stored = state.withLock { state -> UInt64? in
            guard !state.isShutDown,
                  configuration.maximumIdleConnectionsPerEndpoint > 0,
                  configuration.maximumIdleConnections > 0 else {
                return nil
            }
            var entries = state.entries[connection.key] ?? []
            if entries.count >= configuration.maximumIdleConnectionsPerEndpoint {
                let excess = entries.count - configuration.maximumIdleConnectionsPerEndpoint + 1
                evicted.append(contentsOf: entries.prefix(excess))
                entries.removeFirst(excess)
                state.count -= excess
            }
            state.nextGeneration += 1
            entries.append(Entry(connection: connection, idleSince: now, generation: state.nextGeneration))
            state.entries[connection.key] = entries
            state.count += 1
            while state.count > configuration.maximumIdleConnections,
                  let oldest = Self.removeOldest(from: &state, sparing: connection) {
                evicted.append(oldest)
            }
            return state.nextGeneration
        }
        Self.close(evicted)
        guard let generation = stored else {
            connection.closeIfUnused()
            return true
        }
        guard connection.isReusable else {
            // The connection stopped being reusable while it was being
            // parked: its unusable handler may have run before the entry
            // existed.
            remove(connection)
            connection.closeIfUnused()
            return true
        }
        // The run-task of the connection is still alive here, so its event loop
        // is too, even while an owned group is being shut down. The timer
        // holds neither the pool nor the connection, and it is cancelled when
        // the connection leaves the pool before it fires.
        let expiry = connection.channel.eventLoop.scheduleTask(
            in: Self.timeAmount(configuration.idleTimeout)
        ) { [weak self, weak connection] in
            guard let self, let connection else {
                return
            }
            expire(connection, generation: generation)
        }
        let isStillParked = state.withLock { state -> Bool in
            guard var entries = state.entries[connection.key],
                  let index = entries.firstIndex(where: { $0.generation == generation }) else {
                return false
            }
            entries[index].expiry = expiry
            state.entries[connection.key] = entries
            return true
        }
        if !isStillParked {
            expiry.cancel()
        }
        return true
    }

    /// Removes `connection` when it is idle, without closing it.
    func remove(_ connection: RemoteHTTPConnection) {
        let entry = state.withLock { state in
            Self.remove(connection, generation: nil, from: &state)
        }
        entry?.expiry?.cancel()
    }

    /// Stops pooling and returns the idle connections, which the caller closes.
    func shutdown() -> [RemoteHTTPConnection] {
        let entries = state.withLock { state -> [Entry] in
            state.isShutDown = true
            let entries = state.entries.values.flatMap { $0 }
            state.entries.removeAll()
            state.count = 0
            return entries
        }
        for entry in entries {
            entry.expiry?.cancel()
        }
        return entries.map(\.connection)
    }

    private func expire(_ connection: RemoteHTTPConnection, generation: UInt64) {
        let entry = state.withLock { state in
            Self.remove(connection, generation: generation, from: &state)
        }
        if entry != nil {
            connection.closeIfUnused()
        }
    }

    /// Closes connections that left the pool without being reused.
    private static func close(_ entries: [Entry]) {
        for entry in entries {
            entry.expiry?.cancel()
            entry.connection.closeIfUnused()
        }
    }

    private static func remove(
        _ connection: RemoteHTTPConnection,
        generation: UInt64?,
        from state: inout State
    ) -> Entry? {
        guard var entries = state.entries[connection.key],
              let index = entries.firstIndex(where: { $0.connection === connection }) else {
            return nil
        }
        if let generation, entries[index].generation != generation {
            return nil
        }
        let entry = entries.remove(at: index)
        state.entries[connection.key] = entries.isEmpty ? nil : entries
        state.count -= 1
        return entry
    }

    private static func removeOldest(
        from state: inout State,
        sparing spared: RemoteHTTPConnection
    ) -> Entry? {
        var oldest: Entry?
        for entries in state.entries.values {
            guard let first = entries.first(where: { $0.connection !== spared }) else {
                continue
            }
            if oldest == nil || first.generation < oldest!.generation {
                oldest = first
            }
        }
        guard let oldest else {
            return nil
        }
        return remove(oldest.connection, generation: nil, from: &state)
    }

    private static func timeAmount(_ duration: Duration) -> TimeAmount {
        let components = duration.components
        let nanoseconds = components.seconds.multipliedReportingOverflow(by: 1_000_000_000)
        guard !nanoseconds.overflow else {
            return .nanoseconds(.max)
        }
        let total = nanoseconds.partialValue.addingReportingOverflow(components.attoseconds / 1_000_000_000)
        return .nanoseconds(total.overflow ? .max : max(0, total.partialValue))
    }
}
