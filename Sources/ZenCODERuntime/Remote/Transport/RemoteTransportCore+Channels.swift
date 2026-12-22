import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import NIOWebSocket
import Synchronization

extension RemoteTransportCore {
    func connectWebSocketWithoutTimeout(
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
    func makeHTTPChannel(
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
    static func writeHTTP(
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

    static func withTimeout<T: Sendable>(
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
