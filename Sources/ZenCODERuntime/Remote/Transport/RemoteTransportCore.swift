import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import NIOWebSocket
import Synchronization

/// Shared cross-platform SwiftNIO transport for remote generation clients.
///
/// The default initializer borrows `NIOSingletons.posixEventLoopGroup`, whose
/// lifetime is the process and therefore is intentionally never shut down by
/// this type. `init(owningEventLoopThreads:)` is for an explicitly-owned
/// application scope or deterministic tests; call `shutdown()` exactly once at
/// the end of that scope. Neither initializer creates an event-loop group per
/// HTTP request or WebSocket connection.
///
/// HTTP/1.1 connections are kept alive: a connection whose response ended
/// cleanly goes to a small per-endpoint pool of idle connections
/// (`RemoteHTTPConnectionPool`) and serves a later request to the same scheme,
/// host, port, and TLS configuration. Every other connection is closed when
/// its request ends, and `shutdown()` closes the idle ones. WebSocket
/// connections are never pooled.
///
/// A transport may also be released without `shutdown()` (only with the
/// shared group: an owned one must still be shut down). Its connections and
/// their run-tasks never retain it, so it is released as soon as no call is
/// under way, and its deinitialization empties the pool: the idle connections
/// are closed at once instead of at the end of their idle timeout, and an
/// exchange still running then (a body still being read) closes its
/// connection at its end, because the pool refuses to park once it was shut
/// down.
public final class RemoteTransportCore: Sendable {
    public static let defaultMaximumCollectedResponseBodyBytes = 16 * 1_024 * 1_024
    private let eventLoopGroup: any EventLoopGroup
    private let ownsEventLoopGroup: Bool
    private let maximumCollectedResponseBodyBytes: Int
    private let lifecycle: RemoteTransportLifecycle

    /// Uses the process-wide POSIX event-loop group shared by all transport
    /// instances in the process.
    public init(maximumCollectedResponseBodyBytes: Int = RemoteTransportCore.defaultMaximumCollectedResponseBodyBytes) {
        eventLoopGroup = NIOSingletons.posixEventLoopGroup
        ownsEventLoopGroup = false
        self.maximumCollectedResponseBodyBytes = max(1, maximumCollectedResponseBodyBytes)
        lifecycle = RemoteTransportLifecycle()
    }

    /// Same as `init(maximumCollectedResponseBodyBytes:)`, on the shared
    /// group, with explicit limits for the idle HTTP/1.1 connections, which
    /// tests change.
    init(
        maximumCollectedResponseBodyBytes: Int = RemoteTransportCore.defaultMaximumCollectedResponseBodyBytes,
        httpPoolConfiguration: RemoteHTTPConnectionPoolConfiguration
    ) {
        eventLoopGroup = NIOSingletons.posixEventLoopGroup
        ownsEventLoopGroup = false
        self.maximumCollectedResponseBodyBytes = max(1, maximumCollectedResponseBodyBytes)
        lifecycle = RemoteTransportLifecycle(httpPoolConfiguration: httpPoolConfiguration)
    }

    /// Creates one event-loop group owned by this long-lived transport scope.
    /// This is chiefly useful for an embedding application boundary and local
    /// tests. It must be paired with `shutdown()`.
    public convenience init(
        owningEventLoopThreads: Int,
        maximumCollectedResponseBodyBytes: Int = RemoteTransportCore.defaultMaximumCollectedResponseBodyBytes
    ) {
        self.init(
            owningEventLoopThreads: owningEventLoopThreads,
            maximumCollectedResponseBodyBytes: maximumCollectedResponseBodyBytes,
            httpPoolConfiguration: .default
        )
    }

    /// Same as `init(owningEventLoopThreads:)` with explicit limits for the
    /// idle HTTP/1.1 connections, which tests shorten.
    init(
        owningEventLoopThreads: Int,
        maximumCollectedResponseBodyBytes: Int = RemoteTransportCore.defaultMaximumCollectedResponseBodyBytes,
        httpPoolConfiguration: RemoteHTTPConnectionPoolConfiguration
    ) {
        eventLoopGroup = MultiThreadedEventLoopGroup(numberOfThreads: max(1, owningEventLoopThreads))
        ownsEventLoopGroup = true
        self.maximumCollectedResponseBodyBytes = max(1, maximumCollectedResponseBodyBytes)
        lifecycle = RemoteTransportLifecycle(httpPoolConfiguration: httpPoolConfiguration)
    }

    /// Empties the pool of a transport released without `shutdown()`: the
    /// idle connections are closed now, and an exchange still running can no
    /// longer park its connection (see the type's documentation). After
    /// `shutdown()` the pool is already empty and this does nothing.
    deinit {
        for connection in lifecycle.httpPool.shutdown() {
            connection.closeIfUnused()
        }
    }

    /// Number of idle HTTP/1.1 connections currently kept for reuse.
    var idleHTTPConnectionCount: Int {
        lifecycle.httpPool.idleConnectionCount
    }

    /// Opens an HTTP/1.1 streaming response.
    ///
    /// This returns only after the status and headers arrive. Reading the body
    /// is pull-driven through `NIOAsyncChannel` high/low-watermark backpressure;
    /// cancellation or dropping the body closes the corresponding channel. A
    /// body read to its end leaves the connection available to a later request
    /// when the server allows keep-alive.
    public func openHTTPStream(
        _ request: RemoteHTTPStreamingRequest
    ) async throws -> RemoteHTTPStreamingResponse {
        try await performRequest(timeout: request.timeout) { [self] in
            try await openHTTPStreamWithoutTimeout(request)
        }
    }

    /// Connects and upgrades an RFC 6455 WebSocket. The returned actor exposes
    /// text, binary, ping, pong and close frames directly.
    public func connectWebSocket(
        _ request: RemoteWebSocketRequest
    ) async throws -> RemoteWebSocketConnection {
        try await performRequest(timeout: request.timeout) { [self] in
            try await connectWebSocketWithoutTimeout(request)
        }
    }

    /// Closes active HTTP/WebSocket channels and the idle HTTP connections kept
    /// for reuse. For an explicitly-owned event-loop
    /// group this also shuts down its threads; for the default shared group only
    /// the transport's channels are closed. The operation is idempotent and
    /// concurrent callers await the same shutdown work.
    public func shutdown() async throws {
        try await lifecycle.shutdown(eventLoopGroup: ownsEventLoopGroup ? eventLoopGroup : nil)
    }

    /// Single request/response helper: opens an HTTP stream and collects the
    /// entire response body before returning. Intended for non-streaming JSON
    /// exchanges such as OAuth token endpoints.
    public func sendRequest(
        _ request: RemoteHTTPStreamingRequest
    ) async throws -> (status: Int, headers: RemoteHTTPHeaders, body: Data) {
        try await performRequest(timeout: request.timeout) { [self] in
            try await sendRequestWithoutTimeout(request)
        }
    }

    private func performRequest<Value: Sendable>(
        timeout: Duration?,
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        do {
            if let timeout {
                return try await Self.withTimeout(timeout, operation: operation)
            }
            return try await operation()
        } catch {
            throw remoteTransportMappedError(error)
        }
    }

    /// Non-streaming HTTP requests own the deadline until their complete body
    /// has been consumed. This deliberately does not use `openHTTPStream`,
    /// whose timeout covers only opening a pull-driven streaming response.
    private func sendRequestWithoutTimeout(
        _ initialRequest: RemoteHTTPStreamingRequest
    ) async throws -> (status: Int, headers: RemoteHTTPHeaders, body: Data) {
        var request = initialRequest
        var redirectCount = 0

        while true {
            let response = try await openHTTPStreamWithoutTimeout(request)
            var body = Data()
            for try await chunk in response.body {
                guard chunk.count <= maximumCollectedResponseBodyBytes - body.count else {
                    throw RemoteTransportError.protocolViolation(
                        "HTTP response body exceeds the \(maximumCollectedResponseBodyBytes)-byte limit."
                    )
                }
                body.append(chunk)
            }

            guard Self.isRedirect(response.status) else {
                return (response.status, response.headers, body)
            }
            guard redirectCount < Self.maximumHTTPRedirects,
                  let location = response.headers.firstValue(for: "location"),
                  let url = URL(string: location, relativeTo: request.url)?
                    .absoluteURL else {
                throw RemoteTransportError.protocolViolation("Invalid or excessive HTTP redirect.")
            }

            redirectCount += 1
            request = try Self.redirectRequest(request, to: url, status: response.status)
        }
    }

    private static let maximumHTTPRedirects = 5

    private static func isRedirect(_ status: Int) -> Bool {
        switch status {
        case 301, 302, 303, 307, 308:
            true
        default:
            false
        }
    }

    static func redirectRequest(
        _ request: RemoteHTTPStreamingRequest,
        to url: URL,
        status: Int
    ) throws -> RemoteHTTPStreamingRequest {
        let changesOrigin = !sameOrigin(request.url, url)
        if isHTTPSDowngrade(from: request.url, to: url) {
            throw RemoteTransportError.protocolViolation("Refusing an HTTPS to HTTP redirect.")
        }
        if changesOrigin, request.body != nil {
            throw RemoteTransportError.protocolViolation("Refusing to resend an HTTP request body across origins.")
        }
        let rewritesToGET = status == 303 ||
            ((status == 301 || status == 302) &&
                !["GET", "HEAD"].contains(request.method.uppercased()))
        let headers = request.headers.filter { header in
            let name = header.name.lowercased()
            if name == "host" {
                return false
            }
            if changesOrigin && ["authorization", "cookie", "proxy-authorization", "x-api-key"].contains(name) {
                return false
            }
            if rewritesToGET && ["content-length", "content-type", "transfer-encoding"].contains(name) {
                return false
            }
            return true
        }
        return RemoteHTTPStreamingRequest(
            url: url,
            method: rewritesToGET ? "GET" : request.method,
            headers: headers,
            body: rewritesToGET ? nil : request.body,
            timeout: nil,
            tls: request.tls
        )
    }

    private static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let lhsEndpoint = try? RemoteTransportEndpoint(httpURL: lhs),
              let rhsEndpoint = try? RemoteTransportEndpoint(httpURL: rhs) else {
            return false
        }
        return lhsEndpoint.isSecure == rhsEndpoint.isSecure &&
            lhsEndpoint.host.caseInsensitiveCompare(rhsEndpoint.host) == .orderedSame &&
            lhsEndpoint.port == rhsEndpoint.port
    }

    private static func isHTTPSDowngrade(from source: URL, to destination: URL) -> Bool {
        source.scheme?.lowercased() == "https" && destination.scheme?.lowercased() == "http"
    }

    private func openHTTPStreamWithoutTimeout(
        _ request: RemoteHTTPStreamingRequest
    ) async throws -> RemoteHTTPStreamingResponse {
        let endpoint = try RemoteTransportEndpoint(httpURL: request.url)
        let key = RemoteHTTPConnectionPool.Key(endpoint: endpoint, tls: request.tls)
        let pendingConnection = RemotePendingConnection(lifecycle: lifecycle)

        return try await withTaskCancellationHandler {
            // An idle connection to the same endpoint is reused when it is
            // within its idle timeout and its channel is still active. It
            // leaves the pool here, so concurrent requests never share one.
            // There is no retry: a reused connection the server closed in the
            // meantime fails this request like any other connection failure.
            let connection: RemoteHTTPConnection
            if let idle = lifecycle.httpPool.checkOut(key) {
                connection = idle
            } else {
                connection = try await openHTTPConnection(
                    key: key,
                    endpoint: endpoint,
                    tls: request.tls,
                    pendingConnection: pendingConnection
                )
            }
            let channel = connection.channel
            // The lease is the exchange's hold on the channel: closing it
            // closes the connection, unless the exchange ended cleanly and the
            // connection went back to the pool first.
            let lease = RemoteChannelLease(channel: channel, lifecycle: lifecycle)
            pendingConnection.attach(channel)

            let bodyStorage = RemoteHTTPBodyStorage(lease: lease)
            let lifetime = RemoteTransportLifetimeToken(lease: lease)
            // The exchange reaches the token weakly, so the token can be
            // released by the public handle without the connection's run-task
            // forming a retain cycle back to it. The token cancels that task,
            // while it still serves this exchange, and abandons the driver when
            // the last handle is released, which is what unblocks
            // `nextRequest()`.
            let exchange = RemoteHTTPExchange(
                request: request,
                endpoint: endpoint,
                bodyStorage: bodyStorage,
                lease: lease,
                runDidFinish: { [weak lifetime] in lifetime?.runDidFinish() }
            )
            lifetime.install(
                cancelRun: { [weak connection, weak exchange] in
                    if let connection, let exchange {
                        connection.cancel(exchange)
                    }
                },
                teardown: { [weak bodyStorage] in
                    await bodyStorage?.abandon()
                }
            )
            guard connection.submit(exchange) else {
                // The connection was closed after it was reserved: by the
                // shutdown of the transport, or, for a connection taken from
                // the pool, because its channel ended or input arrived
                // (`closeWhenUnusable(removingFrom:)`). A new connection has
                // no such handler yet, so its own failures reach its exchange.
                lifetime.invalidate()
                connection.closeIfUnused()
                throw RemoteTransportError.closed
            }
            do {
                let head = try await bodyStorage.receiveHead()
                return RemoteHTTPStreamingResponse(
                    status: head.status,
                    headers: RemoteHTTPHeaders(head.headers),
                    body: RemoteHTTPBody(storage: bodyStorage, lifetime: lifetime)
                )
            } catch {
                lifetime.invalidate()
                lease.close()
                throw error
            }
        } onCancel: {
            pendingConnection.cancel()
        }
    }

    /// Connects a new HTTP/1.1 channel, registers it and starts its run-task.
    ///
    /// The run-task stays inside `NIOAsyncChannel.executeThenClose` for the
    /// whole life of the channel and serves one exchange at a time. After an
    /// exchange that parked the connection in the pool it waits for the next
    /// one; after any other it leaves the scope, which closes the channel. The
    /// lifecycle tracks the run for as long as the channel lives, idle time
    /// included: `shutdown()` of an owned event-loop group ends it before the
    /// loops disappear.
    ///
    /// The connection is returned reserved for its opener and without the
    /// handler that closes it when it stops being reusable: the pool installs
    /// it the first time it parks the connection. Until then a failure of the
    /// channel, a TLS handshake that fails before the first request, stays in
    /// its inbound stream and is the outcome of the first exchange.
    private func openHTTPConnection(
        key: RemoteHTTPConnectionPool.Key,
        endpoint: RemoteTransportEndpoint,
        tls: RemoteTransportTLSConfiguration,
        pendingConnection: RemotePendingConnection
    ) async throws -> RemoteHTTPConnection {
        let (asyncChannel, connectionGuard) = try await makeHTTPChannel(
            endpoint: endpoint,
            tls: tls,
            pendingConnection: pendingConnection
        )
        let channel = asyncChannel.channel
        let lifecycle = self.lifecycle
        let run: RemoteTransportRuns.Run
        do {
            run = try await lifecycle.register(channel)
        } catch {
            lifecycle.closeGate.close(channel)
            throw error
        }

        let connection = RemoteHTTPConnection(
            key: key,
            asyncChannel: asyncChannel,
            connectionGuard: connectionGuard,
            closeGate: lifecycle.closeGate
        )
        let runs = lifecycle.runs
        let pool = lifecycle.httpPool
        let runTask = Task<Void, Never>(name: "Remote transport background task") {
            var failure: (any Error)?
            do {
                try await asyncChannel.executeThenClose { inbound, outbound in
                    var iterator = inbound.makeAsyncIterator()
                    while let exchange = await connection.nextExchange() {
                        let allowsReuse = try await Self.writeHTTP(
                            exchange.request,
                            endpoint: exchange.endpoint,
                            outbound: outbound,
                            allocator: channel.allocator
                        )
                        let isParked = try await exchange.bodyStorage.run(iterator: &iterator) {
                            // The parts of a read reach the stream, with the
                            // NIO in use, only once the whole read went
                            // through the pipeline, so whatever followed the
                            // `.end` was already judged. `confirmResponseEnd()`
                            // keeps that true should NIO deliver them earlier.
                            guard allowsReuse, await connection.confirmResponseEnd() else {
                                return false
                            }
                            return pool.park(connection, after: exchange)
                        }
                        guard isParked else {
                            break
                        }
                    }
                }
            } catch {
                failure = error
            }
            pool.remove(connection)
            if let exchange = connection.finishRun() {
                if let failure {
                    await exchange.bodyStorage.fail(failure)
                }
                exchange.runDidFinish()
            }
            await lifecycle.unregister(channel)
            runs.end(run)
        }
        connection.attach(runTask: runTask)
        runs.install({ await connection.abandon() }, into: run)
        return connection
    }

    private func connectWebSocketWithoutTimeout(
        _ request: RemoteWebSocketRequest
    ) async throws -> RemoteWebSocketConnection {
        let endpoint = try RemoteTransportEndpoint(webSocketURL: request.url)
        guard request.maximumFrameSize > 0,
              request.maximumFrameSize <= Int(UInt32.max) else {
            throw RemoteTransportError.invalidWebSocketFrameSize(request.maximumFrameSize)
        }
        try Self.validateWebSocketHeaders(request.headers)

        let pendingConnection = RemotePendingConnection(lifecycle: lifecycle)
        let upgradeState = RemoteWebSocketUpgradeState()

        return try await withTaskCancellationHandler {
            let bootstrap = ClientBootstrap(group: eventLoopGroup)
                .channelInitializer { channel in
                    pendingConnection.attach(channel)
                    return channel.eventLoop.makeCompletedFuture {
                        if endpoint.isSecure {
                            try channel.pipeline.syncOperations.addHandler(
                                try Self.makeTLSHandler(
                                    serverHostname: request.tls.serverName
                                        ?? endpoint.host,
                                    tls: request.tls
                                )
                            )
                        }

                        let requestHandler =
                            RemoteWebSocketHandshakeRequestHandler(
                                requestHead: HTTPRequestHead(
                                    version: .http1_1,
                                    method: .GET,
                                    uri: endpoint.requestTarget,
                                    headers: try Self.makeHTTPHeaders(request.headers, hostHeader: endpoint.hostHeader)
                                ),
                                upgradeState: upgradeState
                            )
                        let upgrader = NIOWebSocketClientUpgrader(
                            maxFrameSize: request.maximumFrameSize,
                            upgradePipelineHandler: { channel, _ in
                                channel.pipeline.removeHandler(requestHandler)
                                    .flatMap { _ in
                                        do {
                                            let asyncChannel = try NIOAsyncChannel<
                                                WebSocketFrame,
                                                WebSocketFrame
                                            >(
                                                wrappingChannelSynchronously: channel,
                                                configuration: .init(
                                                    backPressureStrategy: .init(lowWatermark: 1, highWatermark: 4)
                                                )
                                            )
                                            upgradeState.succeed(asyncChannel)
                                            return channel.eventLoop.makeSucceededFuture(())
                                        } catch {
                                            upgradeState.fail(error)
                                            return channel.eventLoop.makeFailedFuture(error)
                                        }
                                    }
                            }
                        )
                        let upgradeConfiguration:
                            NIOHTTPClientUpgradeSendableConfiguration = (
                                upgraders: [upgrader],
                                // This callback is invoked for a successful
                                // HTTP upgrade after its HTTP handlers are
                                // removed. `upgradePipelineHandler` resolves
                                // `upgradeState` once WebSocket framing is ready.
                                completionHandler: { _ in }
                            )
                        try channel.pipeline.syncOperations.addHTTPClientHandlers(
                            leftOverBytesStrategy: .forwardBytes,
                            withClientUpgrade: upgradeConfiguration
                        )
                        try channel.pipeline.syncOperations.addHandler(requestHandler)
                    }
                }

            let channel = try await bootstrap.connect(host: endpoint.host, port: endpoint.port).get()

            do {
                let run = try await lifecycle.register(channel)
                let lease = RemoteChannelLease(channel: channel, lifecycle: lifecycle)
                pendingConnection.attach(channel)
                do {
                    let asyncChannel = try await upgradeState.wait()
                    let driver = RemoteWebSocketDriver(allocator: channel.allocator, lease: lease)
                    let lifetime = RemoteTransportLifetimeToken(lease: lease)
                    // Tracked like the HTTP run: `shutdown()` of an owned
                    // event-loop group ends it before the loops disappear.
                    let runs = lifecycle.runs
                    let runTask = Task<Void, Never>(name: "Remote transport background task") { [weak lifetime] in
                        defer { runs.end(run) }
                        do {
                            try await asyncChannel.executeThenClose(isolation: driver) { inbound, outbound in
                                try await driver.run(inbound: inbound, outbound: outbound)
                            }
                        } catch {
                            await driver.fail(error)
                        }
                        lifetime?.runDidFinish()
                    }
                    let teardown: @Sendable () async -> Void = { [weak driver] in
                        await driver?.abandon()
                    }
                    lifetime.install(runTask: runTask, teardown: teardown)
                    runs.install(teardown, into: run)
                    return RemoteWebSocketConnection(driver: driver, lifetime: lifetime)
                } catch {
                    // The upgrade failed before its run-task started: no task is
                    // left to end this run.
                    lifecycle.runs.end(run)
                    lease.close()
                    throw error
                }
            } catch {
                lifecycle.closeGate.close(channel)
                throw error
            }
        } onCancel: {
            pendingConnection.cancel()
            upgradeState.fail(CancellationError())
        }
    }

    /// Connects an HTTP/1.1 channel whose exchanges are guarded by one
    /// `RemoteHTTPConnectionGuard`, shared by its two handlers:
    /// `RemoteHTTPInboundBytesGuard` between TLS and the HTTP codec, and
    /// `RemoteHTTPResponsePartGuard` right before the async bridge.
    private func makeHTTPChannel(
        endpoint: RemoteTransportEndpoint,
        tls: RemoteTransportTLSConfiguration,
        pendingConnection: RemotePendingConnection
    ) async throws -> (RemoteHTTPConnection.AsyncChannel, RemoteHTTPConnectionGuard) {
        let bootstrap = ClientBootstrap(group: eventLoopGroup)
            .channelOption(ChannelOptions.maxMessagesPerRead, value: 1)
            .channelInitializer { channel in
                pendingConnection.attach(channel)
                return channel.eventLoop.makeCompletedFuture {
                    if endpoint.isSecure {
                        try channel.pipeline.syncOperations.addHandler(
                            try Self.makeTLSHandler(serverHostname: tls.serverName ?? endpoint.host, tls: tls)
                        )
                    }
                    // One guard per channel: the initializer runs for every
                    // address Happy Eyeballs tries, and an attempt that loses
                    // must not share its state with the one that wins.
                    try channel.pipeline.syncOperations.addHandler(
                        RemoteHTTPInboundBytesGuard(connectionGuard: RemoteHTTPConnectionGuard())
                    )
                    try channel.pipeline.syncOperations.addHTTPClientHandlers()
                }
            }

        let channel = try await bootstrap.connect(host: endpoint.host, port: endpoint.port).get()
        pendingConnection.attach(channel)

        return try await channel.eventLoop.submit {
            guard let inboundGuard = try? channel.pipeline.syncOperations.handler(
                type: RemoteHTTPInboundBytesGuard.self
            ) else {
                // The channel closed, and its pipeline was torn down, before
                // the bridge could be installed.
                throw ChannelError.ioOnClosedChannel
            }
            let connectionGuard = inboundGuard.connectionGuard
            // Added last, right before the async bridge, so that it sees the
            // decoded response parts, the request parts going out, and the
            // end of the channel.
            try channel.pipeline.syncOperations.addHandler(
                RemoteHTTPResponsePartGuard(connectionGuard: connectionGuard)
            )
            let asyncChannel = try RemoteHTTPConnection.AsyncChannel(
                wrappingChannelSynchronously: channel,
                configuration: .init(backPressureStrategy: .init(lowWatermark: 1, highWatermark: 4))
            )
            return (asyncChannel, connectionGuard)
        }.get()
    }

    /// Writes one request in a single write: a server may answer and close the
    /// connection before a `.end` written on its own leaves the client, which
    /// would fail the request despite a complete response. Returns whether the
    /// connection may be reused after its response, which a caller-supplied
    /// `Connection: close` forbids.
    private static func writeHTTP(
        _ request: RemoteHTTPStreamingRequest,
        endpoint: RemoteTransportEndpoint,
        outbound: NIOAsyncChannelOutboundWriter<HTTPClientRequestPart>,
        allocator: ByteBufferAllocator
    ) async throws -> Bool {
        let method = request.method.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !method.isEmpty,
              !method.contains(where: { $0.isWhitespace || $0.isNewline }) else {
            throw RemoteTransportError.invalidHTTPMethod(request.method)
        }

        var headers = try Self.makeHTTPHeaders(request.headers, hostHeader: endpoint.hostHeader)
        if let body = request.body,
           headers["content-length"].isEmpty {
            headers.add(name: "Content-Length", value: String(body.count))
        }
        // HTTP/1.1 connections are persistent by default, so no `Connection`
        // header is added: the connection is reused when the response allows
        // it (see `RemoteHTTPConnectionPool`). A caller that sends its own
        // `Connection: close` gets a connection that is closed afterwards.
        let allowsReuse = !headers[canonicalForm: "connection"].contains {
            $0.caseInsensitiveCompare("close") == .orderedSame
        }

        let head = HTTPRequestHead(
            version: .http1_1,
            method: HTTPMethod(rawValue: method.uppercased()),
            uri: endpoint.requestTarget,
            headers: headers
        )
        var parts: [HTTPClientRequestPart] = [.head(head)]
        if let body = request.body {
            var buffer = allocator.buffer(capacity: body.count)
            buffer.writeBytes(body)
            parts.append(.body(.byteBuffer(buffer)))
        }
        parts.append(.end(nil))
        try await outbound.write(contentsOf: parts)
        return allowsReuse
    }

    /// Only the handler is per connection: it carries the supplied hostname
    /// used for both TLS SNI and certificate matching. The context, with full
    /// certificate-chain and hostname verification and platform trust roots
    /// (see `RemoteTransportTLSContextCache.makeConfiguration`), is shared by
    /// every connection with the same trust configuration.
    static func makeTLSHandler(
        serverHostname: String,
        tls: RemoteTransportTLSConfiguration,
        contextCache: RemoteTransportTLSContextCache = .shared
    ) throws -> NIOSSLClientHandler {
        let context = try contextCache.context(for: tls)
        return try NIOSSLClientHandler(context: context, serverHostname: serverHostname)
    }

    private static func makeHTTPHeaders(
        _ source: [RemoteHTTPHeader],
        hostHeader: String
    ) throws -> HTTPHeaders {
        var headers = HTTPHeaders()
        var hasHost = false
        for header in source {
            let name = header.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty,
                  !name.contains(where: { $0 == "\r" || $0 == "\n" }),
                  !header.value.contains(where: { $0 == "\r" || $0 == "\n" })
            else {
                throw RemoteTransportError.invalidHeader(header.name)
            }
            if name.caseInsensitiveCompare("host") == .orderedSame {
                hasHost = true
            }
            headers.add(name: name, value: header.value)
        }
        if !hasHost {
            headers.add(name: "Host", value: hostHeader)
        }
        return headers
    }

    private static func validateWebSocketHeaders(_ headers: [RemoteHTTPHeader]) throws {
        let reserved = Set([
            "connection",
            "upgrade",
            "sec-websocket-key",
            "sec-websocket-version"
        ])
        for header in headers {
            if reserved.contains(header.name.lowercased()) {
                throw RemoteTransportError.invalidHeader(header.name)
            }
        }
    }

    private static func withTimeout<T: Sendable>(
        _ timeout: Duration,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        guard timeout > .zero else {
            throw RemoteTransportError.timeout
        }
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask(name: "Remote transport operation") {
                try await operation()
            }
            group.addTask(name: "Remote transport timeout") {
                try await Task.sleep(for: timeout)
                throw RemoteTransportError.timeout
            }
            defer { group.cancelAll() }
            guard let value = try await group.next() else {
                throw RemoteTransportError.timeout
            }
            return value
        }
    }
}
