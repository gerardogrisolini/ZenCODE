import Foundation
import NIOCore
import NIOHTTP1
import NIOWebSocket
import Synchronization

struct RemoteTransportEndpoint: Sendable {
    let host: String
    let port: Int
    let requestTarget: String
    let hostHeader: String
    let isSecure: Bool

    init(httpURL url: URL) throws {
        try self.init(url: url, secureSchemes: ["https"], cleartextSchemes: ["http"])
    }

    init(webSocketURL url: URL) throws {
        try self.init(url: url, secureSchemes: ["wss"], cleartextSchemes: ["ws"])
    }

    private init(url: URL, secureSchemes: Set<String>, cleartextSchemes: Set<String>) throws {
        guard let scheme = url.scheme?.lowercased() else {
            throw RemoteTransportError.invalidURL(url.absoluteString)
        }
        guard secureSchemes.contains(scheme) || cleartextSchemes.contains(scheme)
        else {
            throw RemoteTransportError.unsupportedScheme(scheme)
        }
        guard let host = url.host?.nilIfBlank else {
            throw RemoteTransportError.invalidURL(url.absoluteString)
        }
        guard url.user == nil, url.password == nil else {
            throw RemoteTransportError.invalidURL(url.absoluteString)
        }

        let isSecure = secureSchemes.contains(scheme)
        let defaultPort = isSecure ? 443 : 80
        let port = url.port ?? defaultPort
        guard (1...65_535).contains(port) else {
            throw RemoteTransportError.invalidURL(url.absoluteString)
        }

        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let path = components?.percentEncodedPath.nilIfBlank ?? "/"
        let query = components?.percentEncodedQuery.map { "?\($0)" } ?? ""
        self.host = host
        self.port = port
        requestTarget = path + query
        let printableHost = host.contains(":") ? "[\(host)]" : host
        hostHeader = port == defaultPort ? printableHost : "\(printableHost):\(port)"
        self.isSecure = isSecure
    }
}

actor RemoteTransportLifecycle {
    private enum State {
        case active
        case shuttingDown
        case shutDown
    }

    private var state: State = .active
    private var channels: [ObjectIdentifier: any Channel] = [:]
    private var shutdownTask: Task<Void, Error>?

    /// The run-tasks this transport started, ended before an owned event-loop
    /// group is shut down.
    nonisolated let runs = RemoteTransportRuns()

    /// The gate every transport-side channel close goes through.
    nonisolated let closeGate = RemoteTransportCloseGate()

    /// The idle HTTP/1.1 connections kept for reuse. They stay registered
    /// here, with their run, for as long as their channel lives.
    nonisolated let httpPool: RemoteHTTPConnectionPool

    init(httpPoolConfiguration: RemoteHTTPConnectionPoolConfiguration = .default) {
        httpPool = RemoteHTTPConnectionPool(configuration: httpPoolConfiguration)
    }

    /// Registers `channel` and the run-task that will drive it, in one step, so
    /// a shutdown cannot observe the channel without its run.
    func register(_ channel: any Channel) throws -> RemoteTransportRuns.Run {
        guard case .active = state else {
            closeGate.close(channel)
            throw RemoteTransportError.shutdown
        }
        channels[ObjectIdentifier(channel)] = channel
        return runs.begin()
    }

    func unregister(_ channel: any Channel) {
        channels.removeValue(forKey: ObjectIdentifier(channel))
    }

    func shutdown(eventLoopGroup: (any EventLoopGroup)?) async throws {
        if let shutdownTask {
            return try await shutdownTask.value
        }

        guard case .active = state else {
            if case .shutDown = state {
                return
            }
            return
        }
        state = .shuttingDown
        // From here on no connection is parked or reused. The idle ones are
        // closed first, which also ends their parked run-tasks.
        let idleConnections = httpPool.shutdown()
        let channelsToClose = Array(channels.values)
        channels.removeAll()
        let runs = self.runs
        let closeGate = self.closeGate
        let task = Task<Void, Error>(name: "Remote transport shutdown") {
            for connection in idleConnections {
                connection.closeIfUnused()
            }
            for channel in channelsToClose {
                _ = try? await channel.close().get()
            }
            if let eventLoopGroup {
                // The channels are closed: let every scoped channel task finish
                // before its event loop disappears. A run that is still going
                // would otherwise schedule its own channel teardown on a loop
                // that already shut down.
                await runs.abandonAll()
                await runs.waitForAllEnded()
                // From here on the group closes whatever is left of its own
                // channels: a close from a late handle or a cancelled opener
                // would reach a loop that no longer schedules.
                closeGate.seal()
                try await eventLoopGroup.shutdownGracefully()
            }
        }
        shutdownTask = task
        do {
            try await task.value
            state = .shutDown
        } catch {
            state = .shutDown
            throw error
        }
    }
}

/// Closes transport channels until the transport seals it, which it does when
/// it starts shutting down an event-loop group it owns.
///
/// A `close` is delivered to the channel's event loop, and SwiftNIO logs
/// `Cannot schedule tasks on an EventLoop that has already shut down` (a forced
/// crash in future versions) when that loop is gone, so no path may close a
/// channel of an owned group once its loops are going away: the group's own
/// shutdown closes whatever channels its loops still hold, a connect included.
/// The process-wide group of the default initializer is never shut down and
/// never seals the gate, so every close there behaves as before: a channel that
/// is still connecting must be aborted, not skipped.
final class RemoteTransportCloseGate: Sendable {
    private let isSealed = Mutex(false)

    /// Refuses every later close: the owned event-loop group is shutting down.
    func seal() {
        isSealed.withLock { $0 = true }
    }

    func close(_ channel: any Channel) {
        guard !isSealed.withLock({ $0 }) else {
            return
        }
        channel.close(promise: nil)
    }
}

final class RemotePendingConnection: Sendable {
    private struct State {
        var channel: (any Channel)?
        var cancelled = false
    }

    private let lifecycle: RemoteTransportLifecycle
    private let state = Mutex(State())

    /// The connection being opened, closed through the transport's gate: a
    /// cancellation must abort a channel that is still connecting, while a
    /// transport that is shutting down an owned event-loop group has already
    /// closed it.
    init(lifecycle: RemoteTransportLifecycle) {
        self.lifecycle = lifecycle
    }

    func attach(_ channel: any Channel) {
        let shouldClose = state.withLock { state in
            state.channel = channel
            return state.cancelled
        }
        if shouldClose {
            lifecycle.closeGate.close(channel)
        }
    }

    func cancel() {
        let channel = state.withLock { state in
            state.cancelled = true
            return state.channel
        }
        if let channel {
            lifecycle.closeGate.close(channel)
        }
    }
}

/// Sends the caller-supplied WebSocket upgrade request once the TCP/TLS
/// channel becomes active. It is removed before the NIO async frame bridge is
/// installed, so it can never receive post-upgrade WebSocket bytes.
final class RemoteWebSocketHandshakeRequestHandler:
    ChannelInboundHandler,
    RemovableChannelHandler,
    @unchecked Sendable
{
    typealias InboundIn = HTTPClientResponsePart
    typealias OutboundOut = HTTPClientRequestPart

    private let requestHead: HTTPRequestHead
    private let upgradeState: RemoteWebSocketUpgradeState
    private var didWriteRequest = false
    /// Status code captured from the rejection response head, if any.
    private var rejectionStatus: Int?
    /// Accumulated rejection body for diagnostics (bounded).
    private var rejectionBody = ""
    /// Guards against unbounded body accumulation.
    private static let maxRejectionBodyBytes = 512

    init(requestHead: HTTPRequestHead, upgradeState: RemoteWebSocketUpgradeState) {
        self.requestHead = requestHead
        self.upgradeState = upgradeState
    }

    func channelActive(context: ChannelHandlerContext) {
        guard !didWriteRequest else {
            context.fireChannelActive()
            return
        }
        didWriteRequest = true
        context.write(Self.wrapOutboundOut(.head(requestHead)), promise: nil)
        context.write(Self.wrapOutboundOut(.body(.byteBuffer(ByteBuffer()))), promise: nil)
        context.writeAndFlush(Self.wrapOutboundOut(.end(nil)), promise: nil)
        context.fireChannelActive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        // On a successful upgrade the NIO upgrade handler buffers the 101
        // response and removes this handler before WebSocket framing is
        // installed. Any HTTP part that reaches us therefore declined it.
        // Capture the status code and a bounded excerpt of the response body
        // so the caller can distinguish a 401 (expired token), 403 (forbidden),
        // or 429 (rate limited) from a genuine protocol error.
        let part = Self.unwrapInboundIn(data)
        switch part {
        case .head(let head):
            rejectionStatus = Int(head.status.code)
        case .body(let byteBuffer):
            if rejectionBody.utf8.count < Self.maxRejectionBodyBytes {
                rejectionBody += String(buffer: byteBuffer)
            }
        case .end:
            failUpgradeRejected()
        @unknown default:
            upgradeState.fail(
                RemoteTransportError.protocolViolation("Unsupported HTTP response part during WebSocket upgrade")
            )
        }
        context.fireChannelRead(data)
    }

    private func failUpgradeRejected() {
        upgradeState.fail(RemoteTransportError.upgradeRejected(status: rejectionStatus ?? 0, body: rejectionBody))
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        upgradeState.fail(remoteTransportMappedError(error))
        context.fireErrorCaught(error)
    }

    func channelInactive(context: ChannelHandlerContext) {
        // If we already saw a rejection head but the connection closed before
        // .end, surface the diagnostic status instead of a bare .closed.
        if rejectionStatus != nil {
            failUpgradeRejected()
        } else {
            upgradeState.fail(RemoteTransportError.closed)
        }
        context.fireChannelInactive()
    }
}

final class RemoteChannelLease: Sendable {
    private struct State {
        var isClosed = false
        let channel: any Channel
    }

    private let state: Mutex<State>
    private let lifecycle: RemoteTransportLifecycle

    init(channel: any Channel, lifecycle: RemoteTransportLifecycle) {
        state = Mutex(State(channel: channel))
        self.lifecycle = lifecycle
    }

    func close() {
        let channel = state.withLock { state -> (any Channel)? in
            guard !state.isClosed else {
                return nil
            }
            state.isClosed = true
            return state.channel
        }
        guard let channel else {
            return
        }

        lifecycle.closeGate.close(channel)
        Task(name: "Remote channel lease cleanup") { [lifecycle, channel] in
            await lifecycle.unregister(channel)
        }
    }

    /// Gives the channel up without closing it, for an HTTP/1.1 connection
    /// that goes back to the pool: every later `close()` is a no-op. Returns
    /// `false` when the lease was already closed, in which case the connection
    /// must not be reused.
    func detach() -> Bool {
        state.withLock { state in
            guard !state.isClosed else {
                return false
            }
            state.isClosed = true
            return true
        }
    }

    deinit {
        close()
    }
}

final class RemoteWebSocketUpgradeState: Sendable {
    private struct State {
        var result: Result<NIOAsyncChannel<WebSocketFrame, WebSocketFrame>, Error>?
        var continuation: CheckedContinuation<
            NIOAsyncChannel<WebSocketFrame, WebSocketFrame>,
            Error
        >?
    }

    private let state = Mutex(State())

    func wait() async throws -> NIOAsyncChannel<WebSocketFrame, WebSocketFrame> {
        try await withCheckedThrowingContinuation { continuation in
            let result = state.withLock { state -> Result<
                NIOAsyncChannel<WebSocketFrame, WebSocketFrame>, Error
            >? in
                if let result = state.result {
                    return result
                }
                state.continuation = continuation
                return nil
            }
            if let result {
                continuation.resume(with: result)
            }
        }
    }

    func succeed(_ channel: NIOAsyncChannel<WebSocketFrame, WebSocketFrame>) {
        resolve(.success(channel))
    }

    func fail(_ error: Error) {
        resolve(.failure(error))
    }

    private func resolve(_ newResult: Result<NIOAsyncChannel<WebSocketFrame, WebSocketFrame>, Error>) {
        let continuation = state.withLock { state -> CheckedContinuation<
            NIOAsyncChannel<WebSocketFrame, WebSocketFrame>, Error
        >? in
            guard state.result == nil else {
                return nil
            }
            state.result = newResult
            defer { state.continuation = nil }
            return state.continuation
        }
        continuation?.resume(with: newResult)
    }
}

func remoteTransportMappedError(_ error: Error) -> Error {
    if error is CancellationError || Task.isCancelled {
        return CancellationError()
    }
    if let error = error as? RemoteTransportError {
        return error
    }
    let description = String(describing: error)
    let lowercased = description.lowercased()
    if lowercased.contains("tls") || lowercased.contains("ssl")
        || lowercased.contains("certificate") {
        return RemoteTransportError.tlsFailure(description)
    }
    return RemoteTransportError.connectionFailure(description)
}

private extension String {
    var nilIfBlank: String? {
        trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self
    }
}
