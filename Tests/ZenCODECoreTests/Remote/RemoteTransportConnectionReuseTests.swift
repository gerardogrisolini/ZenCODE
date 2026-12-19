//
//  RemoteTransportConnectionReuseTests.swift
//  ZenCODE
//
//  Keep-alive reuse of HTTP/1.1 connections by `RemoteTransportCore`, against
//  a local cleartext server that counts the connections it accepts.
//

import Foundation
import NIOCore
import NIOPosix
import Synchronization
import Testing
@testable import ZenCODERuntime

struct RemoteTransportConnectionReuseTests {
    @Test func sequentialCompleteResponsesShareOneConnection() async throws {
        try await withFixture { server, transport in
            for index in 0..<6 {
                if index.isMultiple(of: 2) {
                    let response = try await transport.sendRequest(server.request("/length"))
                    #expect(response.status == 200)
                    #expect(response.body == Data("hello".utf8))
                } else {
                    let response = try await transport.openHTTPStream(server.request("/sse"))
                    #expect(response.status == 200)
                    var events: [String] = []
                    for try await event in response.body.sseEvents() {
                        events.append(event.data)
                    }
                    #expect(events == ["one", "two"])
                }
                #expect(transport.idleHTTPConnectionCount == 1)
            }
            #expect(server.acceptedConnectionCount == 1)
        }
    }

    @Test func connectionCloseFromServerPreventsReuse() async throws {
        try await withFixture { server, transport in
            // The server announces the close but leaves the socket open: the
            // transport must honor the header by itself.
            let first = try await transport.sendRequest(server.request("/close-header"))
            #expect(first.body == Data("hello".utf8))
            #expect(transport.idleHTTPConnectionCount == 0)
            #expect(await eventually { server.openConnectionCount == 0 })

            let second = try await transport.sendRequest(server.request("/length"))
            #expect(second.body == Data("hello".utf8))
            #expect(server.acceptedConnectionCount == 2)
        }
    }

    @Test func httpOneZeroWithoutKeepAlivePreventsReuse() async throws {
        try await withFixture { server, transport in
            let first = try await transport.sendRequest(server.request("/http10"))
            #expect(first.body == Data("hello".utf8))
            #expect(transport.idleHTTPConnectionCount == 0)
            #expect(await eventually { server.openConnectionCount == 0 })

            _ = try await transport.sendRequest(server.request("/length"))
            #expect(server.acceptedConnectionCount == 2)
        }
    }

    @Test func requestConnectionCloseHeaderPreventsReuse() async throws {
        try await withFixture { server, transport in
            let request = server.request("/length", headers: [RemoteHTTPHeader(name: "Connection", value: "close")])
            let first = try await transport.sendRequest(request)
            #expect(first.body == Data("hello".utf8))
            #expect(transport.idleHTTPConnectionCount == 0)
            #expect(await eventually { server.openConnectionCount == 0 })
        }
    }

    @Test func abandonedBodyPreventsReuse() async throws {
        try await withFixture { server, transport in
            do {
                // Half of the body arrives, then the handles are released.
                // Chunk boundaries are not part of the contract: the five
                // bytes may come in more than one chunk.
                let response = try await transport.openHTTPStream(server.request("/stall"))
                var iterator = response.body.makeAsyncIterator()
                var received = Data()
                while received.count < 5, let chunk = try await iterator.next() {
                    received.append(chunk)
                }
                #expect(received == Data("hello".utf8))
            }
            #expect(await eventually { server.openConnectionCount == 0 })
            #expect(transport.idleHTTPConnectionCount == 0)

            do {
                // A complete response whose body is never read.
                _ = try await transport.openHTTPStream(server.request("/length"))
            }
            #expect(await eventually { server.openConnectionCount == 0 })
            #expect(transport.idleHTTPConnectionCount == 0)

            let third = try await transport.sendRequest(server.request("/length"))
            #expect(third.body == Data("hello".utf8))
            #expect(server.acceptedConnectionCount == 3)
        }
    }

    @Test func cancelledReadPreventsReuse() async throws {
        try await withFixture { server, transport in
            let receivedFirstChunk = Mutex(false)
            let reader = Task {
                let response = try await transport.openHTTPStream(server.request("/stall"))
                for try await _ in response.body {
                    receivedFirstChunk.withLock { $0 = true }
                }
            }
            #expect(await eventually { receivedFirstChunk.withLock { $0 } })
            reader.cancel()
            await #expect(throws: (any Error).self) {
                try await reader.value
            }
            #expect(await eventually { server.openConnectionCount == 0 })
            #expect(transport.idleHTTPConnectionCount == 0)

            let next = try await transport.sendRequest(server.request("/length"))
            #expect(next.body == Data("hello".utf8))
            #expect(server.acceptedConnectionCount == 2)
        }
    }

    @Test func connectionIdleBeyondTheTimeoutIsNotReused() async throws {
        let elapsed = Mutex(Duration.zero)
        var configuration = RemoteHTTPConnectionPoolConfiguration()
        configuration.idleTimeout = .seconds(20)
        configuration.now = { ContinuousClock.now.advanced(by: elapsed.withLock { $0 }) }

        try await withFixture(configuration) { server, transport in
            _ = try await transport.sendRequest(server.request("/length"))
            // Well inside the timeout: the real time between the two requests
            // adds to these 10 seconds, and a loaded runner can stretch it far
            // beyond a margin of one.
            elapsed.withLock { $0 = .seconds(10) }
            _ = try await transport.sendRequest(server.request("/length"))
            #expect(server.acceptedConnectionCount == 1)

            // 21 seconds after the second response: real time only adds to it.
            elapsed.withLock { $0 = .seconds(31) }
            let third = try await transport.sendRequest(server.request("/length"))
            #expect(third.body == Data("hello".utf8))
            #expect(server.acceptedConnectionCount == 2)
            // The expired connection was closed, the new one is idle.
            #expect(await eventually { server.openConnectionCount == 1 })
            #expect(transport.idleHTTPConnectionCount == 1)
        }
    }

    @Test func expiredIdleConnectionIsClosed() async throws {
        var configuration = RemoteHTTPConnectionPoolConfiguration()
        configuration.idleTimeout = .milliseconds(50)

        try await withFixture(configuration) { server, transport in
            _ = try await transport.sendRequest(server.request("/length"))
            #expect(await eventually {
                transport.idleHTTPConnectionCount == 0 && server.openConnectionCount == 0
            })

            let next = try await transport.sendRequest(server.request("/length"))
            #expect(next.body == Data("hello".utf8))
            #expect(server.acceptedConnectionCount == 2)
        }
    }

    @Test func connectionClosedByServerWhileIdleIsNotReused() async throws {
        try await withFixture { server, transport in
            _ = try await transport.sendRequest(server.request("/length"))
            #expect(transport.idleHTTPConnectionCount == 1)

            server.closeConnections()
            // The transport notices the close without any request.
            #expect(await eventually { transport.idleHTTPConnectionCount == 0 })

            let next = try await transport.sendRequest(server.request("/length"))
            #expect(next.status == 200)
            #expect(next.body == Data("hello".utf8))
            // Exactly one new connection: the request was sent once.
            #expect(server.acceptedConnectionCount == 2)
            #expect(server.requestCount == 2)
        }
    }

    @Test func concurrentRequestsUseDistinctConnections() async throws {
        try await withFixture { server, transport in
            // One idle connection exists before the concurrent requests.
            _ = try await transport.sendRequest(server.request("/length"))
            #expect(server.acceptedConnectionCount == 1)

            try await withThrowingTaskGroup(of: Data.self) { group in
                for _ in 0..<3 {
                    group.addTask {
                        try await transport.sendRequest(server.request("/gate")).body
                    }
                }
                // All three requests are in flight at the same time.
                #expect(await eventually { server.gatedRequestCount == 3 })
                #expect(server.acceptedConnectionCount == 3)
                #expect(transport.idleHTTPConnectionCount == 0)
                server.releaseGate()
                for try await body in group {
                    #expect(body == Data("hello".utf8))
                }
            }
            #expect(transport.idleHTTPConnectionCount == 3)

            _ = try await transport.sendRequest(server.request("/length"))
            #expect(server.acceptedConnectionCount == 3)
        }
    }

    @Test func idleConnectionsPerEndpointAreLimited() async throws {
        var configuration = Self.neverExpiring
        configuration.maximumIdleConnectionsPerEndpoint = 2

        try await withFixture(configuration) { server, transport in
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0..<4 {
                    group.addTask {
                        _ = try await transport.sendRequest(server.request("/gate"))
                    }
                }
                #expect(await eventually { server.gatedRequestCount == 4 })
                server.releaseGate()
                try await group.waitForAll()
            }
            #expect(server.acceptedConnectionCount == 4)
            #expect(transport.idleHTTPConnectionCount == 2)
            #expect(await eventually { server.openConnectionCount == 2 })
        }
    }

    @Test func shutdownClosesIdleConnections() async throws {
        try await withFixture { server, transport in
            _ = try await transport.sendRequest(server.request("/length"))
            #expect(transport.idleHTTPConnectionCount == 1)
            #expect(server.openConnectionCount == 1)

            try await transport.shutdown()
            #expect(transport.idleHTTPConnectionCount == 0)
            #expect(await eventually { server.openConnectionCount == 0 })
            #expect(server.acceptedConnectionCount == 1)
        }
    }

    /// Bytes the server sends while the connection is parked: a whole
    /// response, a fragment the HTTP decoder would keep waiting for its rest,
    /// and a bare line break.
    @Test(arguments: ["HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nspuri", "HTTP/1.1 2", "\r\n"])
    func unsolicitedBytesWhileIdleCloseTheConnection(bytes: String) async throws {
        try await withFixture { server, transport in
            _ = try await transport.sendRequest(server.request("/length"))
            #expect(transport.idleHTTPConnectionCount == 1)

            server.send(bytes)
            // The transport closes the connection without any request.
            #expect(await eventually { transport.idleHTTPConnectionCount == 0 })
            #expect(await eventually { server.openConnectionCount == 0 })

            let next = try await transport.sendRequest(server.request("/length"))
            #expect(next.status == 200)
            #expect(next.body == Data("hello".utf8))
            #expect(server.acceptedConnectionCount == 2)
            #expect(server.requestCount == 2)
        }
    }

    /// Bytes that follow the end of the response in the same write: a second
    /// response, or a single byte.
    @Test(arguments: ["/trailing-response", "/trailing-byte"])
    func bytesAfterTheEndOfAResponsePreventReuse(path: String) async throws {
        try await withFixture { server, transport in
            let first = try await transport.sendRequest(server.request(path))
            #expect(first.status == 200)
            #expect(first.body == Data("hello".utf8))
            // Decided before the call returned: the connection never entered
            // the pool.
            #expect(transport.idleHTTPConnectionCount == 0)
            #expect(await eventually { server.openConnectionCount == 0 })

            // The next request gets its own response, not the spurious one.
            let next = try await transport.sendRequest(server.request("/length"))
            #expect(next.status == 200)
            #expect(next.body == Data("hello".utf8))
            #expect(server.acceptedConnectionCount == 2)
            #expect(server.requestCount == 2)
        }
    }

    @Test func connectionKeyTellsTLSConfigurationsApart() throws {
        typealias Key = RemoteHTTPConnectionPool.Key
        let secure = try RemoteTransportEndpoint(httpURL: URL(string: "https://api.example.com/v1/messages")!)
        let sameEndpoint = try RemoteTransportEndpoint(httpURL: URL(string: "https://API.example.com:443/v1/models")!)
        let root = Data("-----BEGIN CERTIFICATE-----\nA\n-----END CERTIFICATE-----\n".utf8)
        let otherRoot = Data("-----BEGIN CERTIFICATE-----\nB\n-----END CERTIFICATE-----\n".utf8)
        let base = Key(endpoint: secure, tls: .systemDefault)

        // Same scheme, host in any case, port, and TLS configuration.
        #expect(base == Key(endpoint: sameEndpoint, tls: RemoteTransportTLSConfiguration()))
        // Same host and port, another verification hostname or trust roots.
        let keys = [
            base,
            Key(endpoint: secure, tls: RemoteTransportTLSConfiguration(serverName: "gateway.example.com")),
            Key(endpoint: secure, tls: RemoteTransportTLSConfiguration(additionalTrustRootPEMs: [root])),
            Key(endpoint: secure, tls: RemoteTransportTLSConfiguration(additionalTrustRootPEMs: [otherRoot])),
            Key(
                endpoint: secure,
                tls: RemoteTransportTLSConfiguration(serverName: "gateway.example.com", additionalTrustRootPEMs: [root])
            )
        ]
        #expect(Set(keys).count == keys.count)

        // A cleartext connection has no TLS state, so the TLS settings do not
        // split it; the scheme does.
        let cleartext = try RemoteTransportEndpoint(httpURL: URL(string: "http://api.example.com:443/v1")!)
        let cleartextKey = Key(endpoint: cleartext, tls: .systemDefault)
        #expect(cleartextKey == Key(
            endpoint: cleartext,
            tls: RemoteTransportTLSConfiguration(serverName: "gateway.example.com", additionalTrustRootPEMs: [root])
        ))
        #expect(cleartextKey != base)
    }

    @Test func idleConnectionsOfAllEndpointsAreLimited() async throws {
        var configuration = Self.neverExpiring
        configuration.maximumIdleConnections = 2

        try await withFixture(configuration, serverCount: 3) { servers, transport in
            for server in servers {
                _ = try await transport.sendRequest(server.request("/length"))
            }
            // Three endpoints, two places: the least recently used went.
            #expect(transport.idleHTTPConnectionCount == 2)
            #expect(await eventually { servers[0].openConnectionCount == 0 })
            #expect(servers[1].openConnectionCount == 1)
            #expect(servers[2].openConnectionCount == 1)

            for server in [servers[1], servers[2], servers[0]] {
                let response = try await transport.sendRequest(server.request("/length"))
                #expect(response.body == Data("hello".utf8))
            }
            #expect(servers[0].acceptedConnectionCount == 2)
            #expect(servers[1].acceptedConnectionCount == 1)
            #expect(servers[2].acceptedConnectionCount == 1)
            #expect(transport.idleHTTPConnectionCount == 2)
        }
    }

    /// Bytes the server writes right after a response, in a write of their own:
    /// a second response, or a single byte. They may reach the client in the
    /// read of the response, or in a later one, before or after the connection
    /// is parked. In every case they are never delivered, and the connection is
    /// closed instead of being reused.
    @Test(arguments: ["/separate-trailing-response", "/separate-trailing-byte"])
    func bytesWrittenSeparatelyAfterAResponseAreNeverDelivered(path: String) async throws {
        try await withFixture { server, transport in
            let first = try await transport.sendRequest(server.request(path))
            #expect(first.status == 200)
            #expect(first.body == Data("hello".utf8))
            // The transport closes the connection wherever it caught the bytes.
            #expect(await eventually { server.openConnectionCount == 0 })
            #expect(await eventually { transport.idleHTTPConnectionCount == 0 })

            // The next request gets its own response, not the spurious one.
            let next = try await transport.sendRequest(server.request("/length"))
            #expect(next.status == 200)
            #expect(next.body == Data("hello".utf8))
            #expect(server.acceptedConnectionCount == 2)
            #expect(server.requestCount == 2)
        }
    }

    /// A `101 Switching Protocols` response hands the connection to another
    /// protocol, and the HTTP decoder stops parsing after it: the connection is
    /// never parked.
    @Test func switchingProtocolsPreventsReuse() async throws {
        try await withFixture { server, transport in
            let first = try await transport.openHTTPStream(server.request("/switching"))
            #expect(first.status == 101)
            for try await _ in first.body {}
            // Decided before the end of the body was reported: the connection
            // never entered the pool.
            #expect(transport.idleHTTPConnectionCount == 0)
            #expect(await eventually { server.openConnectionCount == 0 })

            let next = try await transport.sendRequest(server.request("/length"))
            #expect(next.status == 200)
            #expect(next.body == Data("hello".utf8))
            #expect(server.acceptedConnectionCount == 2)
            #expect(server.requestCount == 2)
        }
    }

    // MARK: - Components
    //
    // The tests below are tests of components: the pipeline is built here, with
    // the real guards and connection of the transport but without TLS and the
    // HTTP codec, and what `openHTTPConnection` and the pool install when is
    // done by hand. The wiring of `RemoteTransportCore` is not exercised.

    /// A failure of the channel before the first request, a TLS handshake that
    /// did not complete for one, is the outcome of the first exchange of a new
    /// connection: it is neither dropped nor turned into a closed connection.
    /// The connection is as `openHTTPConnection` returns it: no unusable
    /// handler, which the pool installs at the first parking.
    @Test func errorBeforeTheFirstRequestReachesTheFirstExchange() async throws {
        try await withServers(1) { servers in
            let components = try await makeComponentConnection(to: servers[0])
            let connection = components.connection
            // Its run-task, as the transport starts it, serving the exchange
            // the opener hands over.
            let run = Task {
                try await components.asyncChannel.executeThenClose { inbound, _ in
                    var iterator = inbound.makeAsyncIterator()
                    while let exchange = await connection.nextExchange() {
                        _ = try await exchange.bodyStorage.run(iterator: &iterator) { false }
                    }
                }
            }

            try await components.channel.eventLoop.submit {
                components.channel.pipeline.fireErrorCaught(HandshakeFailure())
            }.get()
            // Neither discarded nor closed.
            #expect(connection.isReusable)

            let exchange = components.makeExchange()
            #expect(connection.submit(exchange))
            await #expect(throws: HandshakeFailure.self) {
                _ = try await exchange.bodyStorage.receiveHead()
            }
            _ = try? await run.value
        }
    }

    /// Before the first request the bytes stay unsolicited, as between two
    /// exchanges: a server that speaks first gets the connection closed.
    @Test func bytesBeforeTheFirstRequestCloseTheConnection() async throws {
        try await withServers(1) { servers in
            let server = servers[0]
            let components = try await makeComponentConnection(to: server)
            let connection = components.connection
            let run = Task {
                try await components.asyncChannel.executeThenClose { _, _ in
                    _ = await connection.nextExchange()
                }
            }
            #expect(await eventually { server.openConnectionCount == 1 })
            #expect(connection.isReusable)

            server.send("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nspuri")
            #expect(await eventually { !connection.isReusable })
            #expect(await eventually { !components.channel.isActive })

            // Ends the run, which no handler ends: the connection is new.
            connection.closeIfUnused()
            _ = try? await run.value
        }
    }

    /// A connection the pool handed out again, reserved after it was idle,
    /// whose peer closes it before its opener submits the exchange. The pool
    /// installs the unusable handler at the first parking, which is done here
    /// by hand.
    @Test func peerCloseWhileReservedClosesTheConnection() async throws {
        try await withServers(1) { servers in
            let server = servers[0]
            let components = try await makeComponentConnection(to: server)
            let channel = components.channel
            let connection = components.connection
            let pool = RemoteHTTPConnectionPool()
            connection.closeWhenUnusable(removingFrom: pool)
            // Its run-task, waiting for the exchange.
            let runGotNoExchange = Mutex(false)
            let run = Task {
                try await components.asyncChannel.executeThenClose { _, _ in
                    let exchange = await connection.nextExchange()
                    runGotNoExchange.withLock { $0 = exchange == nil }
                }
            }
            #expect(await eventually { server.openConnectionCount == 1 })
            #expect(connection.isReusable)

            server.closeConnections()
            // The run-task ends and the channel is closed, without any request.
            #expect(await eventually { runGotNoExchange.withLock { $0 } })
            #expect(!connection.isReusable)
            #expect(await eventually { !channel.isActive })

            // The opener can no longer hand its exchange over: its request
            // fails instead of waiting on a closed connection.
            #expect(!connection.submit(components.makeExchange()))
            #expect(pool.idleConnectionCount == 0)

            // Ends the run even if the connection was left reserved.
            connection.closeIfUnused()
            _ = try? await run.value
        }
    }

    @Test func releasedTransportClosesItsIdleConnections() async throws {
        try await withServers(1) { servers in
            let server = servers[0]
            weak var released: RemoteTransportCore?
            do {
                let transport = RemoteTransportCore(httpPoolConfiguration: Self.neverExpiring)
                released = transport
                _ = try await transport.sendRequest(server.request("/length"))
                #expect(transport.idleHTTPConnectionCount == 1)
                #expect(server.openConnectionCount == 1)
            }
            // Nothing retains the transport, and its release, not the idle
            // timeout, closes the connection.
            #expect(await eventually { released == nil })
            #expect(await eventually { server.openConnectionCount == 0 })
            #expect(server.acceptedConnectionCount == 1)
        }
    }

    @Test func exchangeRunningWhenTheTransportIsReleasedDoesNotPark() async throws {
        try await withServers(1) { servers in
            let server = servers[0]
            weak var released: RemoteTransportCore?
            let response: RemoteHTTPStreamingResponse
            do {
                let transport = RemoteTransportCore(httpPoolConfiguration: Self.neverExpiring)
                released = transport
                response = try await transport.openHTTPStream(server.request("/partial"))
            }
            #expect(await eventually { released == nil })

            server.releaseGate()
            var body = Data()
            for try await chunk in response.body {
                body.append(chunk)
            }
            #expect(body == Data("hello".utf8))
            // The response ended cleanly, but the pool of the released
            // transport no longer takes connections.
            #expect(await eventually { server.openConnectionCount == 0 })
            #expect(server.acceptedConnectionCount == 1)
        }
    }

    // MARK: - Fixture

    /// Idle connections that only a release, a shutdown or the end of the test
    /// can close. The fixtures use it unless a test verifies the expiry: the 20
    /// seconds of the default pool would also run out while a stalled runner
    /// holds a test between the parking of a connection and its reuse.
    private static var neverExpiring: RemoteHTTPConnectionPoolConfiguration {
        var configuration = RemoteHTTPConnectionPoolConfiguration()
        configuration.idleTimeout = .seconds(3_600)
        return configuration
    }

    private func withFixture(
        _ configuration: RemoteHTTPConnectionPoolConfiguration = Self.neverExpiring,
        _ body: (LocalKeepAliveHTTPServer, RemoteTransportCore) async throws -> Void
    ) async throws {
        try await withFixture(configuration, serverCount: 1) { servers, transport in
            try await body(servers[0], transport)
        }
    }

    /// `serverCount` servers, one endpoint each, and a transport with its own
    /// event-loop thread.
    private func withFixture(
        _ configuration: RemoteHTTPConnectionPoolConfiguration = Self.neverExpiring,
        serverCount: Int,
        _ body: ([LocalKeepAliveHTTPServer], RemoteTransportCore) async throws -> Void
    ) async throws {
        try await withServers(serverCount) { servers in
            let transport = RemoteTransportCore(owningEventLoopThreads: 1, httpPoolConfiguration: configuration)
            do {
                try await body(servers, transport)
            } catch {
                try? await transport.shutdown()
                throw error
            }
            try await transport.shutdown()
        }
    }

    private func withServers(
        _ count: Int,
        _ body: ([LocalKeepAliveHTTPServer]) async throws -> Void
    ) async throws {
        var servers: [LocalKeepAliveHTTPServer] = []
        do {
            for _ in 0..<count {
                servers.append(try await LocalKeepAliveHTTPServer())
            }
            try await body(servers)
        } catch {
            for server in servers {
                await server.stop()
            }
            throw error
        }
        for server in servers {
            await server.stop()
        }
    }

    /// Polls `condition` until it holds, for at most 30 seconds.
    private func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while ContinuousClock.now < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    /// A new connection to `server`, as the transport builds it: the guards
    /// and the connection of the transport, minus TLS and the HTTP codec, which
    /// nothing here reaches. It starts reserved for its opener, with no unusable
    /// handler and no run-task.
    private func makeComponentConnection(to server: LocalKeepAliveHTTPServer) async throws -> ComponentConnection {
        let request = server.request("/length")
        let endpoint = try RemoteTransportEndpoint(httpURL: request.url)
        let connectionGuard = RemoteHTTPConnectionGuard()
        let channel = try await ClientBootstrap(group: NIOSingletons.posixEventLoopGroup)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(
                        RemoteHTTPInboundBytesGuard(connectionGuard: connectionGuard)
                    )
                    try channel.pipeline.syncOperations.addHandler(
                        RemoteHTTPResponsePartGuard(connectionGuard: connectionGuard)
                    )
                }
            }
            .connect(host: "127.0.0.1", port: server.port)
            .get()
        let asyncChannel = try await channel.eventLoop.submit {
            try RemoteHTTPConnection.AsyncChannel(wrappingChannelSynchronously: channel)
        }.get()
        let connection = RemoteHTTPConnection(
            key: RemoteHTTPConnectionPool.Key(endpoint: endpoint, tls: request.tls),
            asyncChannel: asyncChannel,
            connectionGuard: connectionGuard,
            closeGate: RemoteTransportCloseGate()
        )
        return ComponentConnection(
            channel: channel,
            asyncChannel: asyncChannel,
            connection: connection,
            request: request,
            endpoint: endpoint
        )
    }
}

/// The failure that stands for a TLS handshake that did not complete.
private struct HandshakeFailure: Error {}

/// A connection built by hand from the components of the transport.
private struct ComponentConnection: Sendable {
    let channel: any Channel
    let asyncChannel: RemoteHTTPConnection.AsyncChannel
    let connection: RemoteHTTPConnection
    let request: RemoteHTTPStreamingRequest
    let endpoint: RemoteTransportEndpoint

    /// An exchange for the connection, with a lease of its own on the channel.
    func makeExchange() -> RemoteHTTPExchange {
        let lease = RemoteChannelLease(channel: channel, lifecycle: RemoteTransportLifecycle())
        return RemoteHTTPExchange(
            request: request,
            endpoint: endpoint,
            bodyStorage: RemoteHTTPBodyStorage(lease: lease),
            lease: lease,
            runDidFinish: {}
        )
    }
}

/// A cleartext HTTP/1.1 server on an ephemeral loopback port. It answers by
/// request path and records every connection it accepts.
private final class LocalKeepAliveHTTPServer: Sendable {
    /// A request waiting for ``releaseGate()``, with what is written then.
    private struct Gated {
        let channel: any Channel
        let reply: String
    }

    private struct State {
        var accepted = 0
        var requests = 0
        var open: [ObjectIdentifier: any Channel] = [:]
        var gated: [Gated] = []
    }

    private final class Recorder: Sendable {
        let state = Mutex(State())

        func didAccept(_ channel: any Channel) {
            state.withLock { state in
                state.accepted += 1
                state.open[ObjectIdentifier(channel)] = channel
            }
        }

        func didClose(_ channel: any Channel) {
            state.withLock { state in
                state.open[ObjectIdentifier(channel)] = nil
                state.gated.removeAll { $0.channel === channel }
            }
        }

        func respond(to path: String, on channel: any Channel) {
            state.withLock { $0.requests += 1 }
            switch path {
            case "/length":
                Self.write("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello", to: channel)
            case "/sse":
                Self.write(
                    "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n",
                    to: channel
                )
                Self.write(Self.chunk("data: one\n\n"), to: channel)
                Self.write(Self.chunk("data: two\n\n"), to: channel)
                Self.write("0\r\n\r\n", to: channel)
            case "/close-header":
                Self.write("HTTP/1.1 200 OK\r\nContent-Length: 5\r\nConnection: close\r\n\r\nhello", to: channel)
            case "/http10":
                Self.write("HTTP/1.0 200 OK\r\nContent-Length: 5\r\n\r\nhello", to: channel)
            case "/stall":
                // Half of the announced body, then nothing.
                Self.write("HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nhello", to: channel)
            case "/trailing-response":
                // The response, then a second one nobody asked for, in the
                // same write.
                Self.write(
                    "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello"
                        + "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nspuri",
                    to: channel
                )
            case "/trailing-byte":
                // One byte after the end of the body, in the same write.
                Self.write("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhellox", to: channel)
            case "/separate-trailing-response":
                // The response, then a second one nobody asked for, in a
                // write of its own right after it.
                Self.write("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello", to: channel)
                Self.write("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nspuri", to: channel)
            case "/separate-trailing-byte":
                Self.write("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello", to: channel)
                Self.write("x", to: channel)
            case "/switching":
                Self.write(
                    "HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: test\r\n\r\n",
                    to: channel
                )
            case "/gate":
                state.withLock {
                    $0.gated.append(Gated(channel: channel, reply: "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello"))
                }
            case "/partial":
                // The head and the start of the body; the rest waits for
                // `releaseGate()`.
                state.withLock { $0.gated.append(Gated(channel: channel, reply: "lo")) }
                Self.write("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhel", to: channel)
            default:
                Self.write("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n", to: channel)
            }
        }

        static func write(_ text: String, to channel: any Channel) {
            channel.writeAndFlush(ByteBuffer(string: text), promise: nil)
        }

        private static func chunk(_ text: String) -> String {
            "\(String(text.utf8.count, radix: 16))\r\n\(text)\r\n"
        }
    }

    private final class Handler: ChannelInboundHandler {
        typealias InboundIn = ByteBuffer

        private let recorder: Recorder
        private var pending = ""

        init(recorder: Recorder) {
            self.recorder = recorder
        }

        func channelActive(context: ChannelHandlerContext) {
            recorder.didAccept(context.channel)
            context.fireChannelActive()
        }

        func channelInactive(context: ChannelHandlerContext) {
            recorder.didClose(context.channel)
            context.fireChannelInactive()
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            pending += String(buffer: Self.unwrapInboundIn(data))
            // The test requests carry no body: a head ends a request.
            while let end = pending.range(of: "\r\n\r\n") {
                let head = pending[..<end.lowerBound]
                let parts = head.split(separator: "\r\n").first?.split(separator: " ") ?? []
                pending.removeSubrange(..<end.upperBound)
                recorder.respond(to: parts.count > 1 ? String(parts[1]) : "", on: context.channel)
            }
        }

        func errorCaught(context: ChannelHandlerContext, error: any Error) {
            context.close(promise: nil)
        }
    }

    private let recorder: Recorder
    private let listener: any Channel
    let port: Int

    init() async throws {
        let recorder = Recorder()
        let listener = try await ServerBootstrap(group: NIOSingletons.posixEventLoopGroup)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(Handler(recorder: recorder))
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
        self.recorder = recorder
        self.listener = listener
        port = try #require(listener.localAddress?.port)
    }

    /// Connections accepted since the server started.
    var acceptedConnectionCount: Int {
        recorder.state.withLock { $0.accepted }
    }

    /// Connections that are still open.
    var openConnectionCount: Int {
        recorder.state.withLock { $0.open.count }
    }

    /// Requests received on all connections.
    var requestCount: Int {
        recorder.state.withLock { $0.requests }
    }

    /// Requests to `/gate` and `/partial` waiting for ``releaseGate()``.
    var gatedRequestCount: Int {
        recorder.state.withLock { $0.gated.count }
    }

    func request(_ path: String, headers: [RemoteHTTPHeader] = []) -> RemoteHTTPStreamingRequest {
        RemoteHTTPStreamingRequest(
            url: URL(string: "http://127.0.0.1:\(port)\(path)")!,
            headers: headers,
            timeout: .seconds(30)
        )
    }

    /// Completes every request waiting on `/gate` or `/partial`.
    func releaseGate() {
        let gated = recorder.state.withLock { state in
            defer { state.gated.removeAll() }
            return state.gated
        }
        for request in gated {
            Recorder.write(request.reply, to: request.channel)
        }
    }

    /// Writes `bytes` on every open connection, outside of any exchange.
    func send(_ bytes: String) {
        let channels = recorder.state.withLock { Array($0.open.values) }
        for channel in channels {
            Recorder.write(bytes, to: channel)
        }
    }

    /// Closes every open connection from the server side.
    func closeConnections() {
        let channels = recorder.state.withLock { Array($0.open.values) }
        for channel in channels {
            channel.close(promise: nil)
        }
    }

    func stop() async {
        closeConnections()
        _ = try? await listener.close().get()
    }
}
