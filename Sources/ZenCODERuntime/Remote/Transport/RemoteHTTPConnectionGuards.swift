//
//  RemoteHTTPConnectionGuards.swift
//  ZenCODE
//

import Foundation
import NIOCore
import NIOHTTP1
import Synchronization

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
