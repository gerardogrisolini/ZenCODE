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
            #expect(await eventuallyHolds { server.openConnectionCount == 0 })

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
            #expect(await eventuallyHolds { server.openConnectionCount == 0 })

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
            #expect(await eventuallyHolds { server.openConnectionCount == 0 })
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
            #expect(await eventuallyHolds { server.openConnectionCount == 0 })
            #expect(transport.idleHTTPConnectionCount == 0)

            do {
                // A complete response whose body is never read.
                _ = try await transport.openHTTPStream(server.request("/length"))
            }
            #expect(await eventuallyHolds { server.openConnectionCount == 0 })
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
            #expect(await eventuallyHolds { receivedFirstChunk.withLock { $0 } })
            reader.cancel()
            await #expect(throws: (any Error).self) {
                try await reader.value
            }
            #expect(await eventuallyHolds { server.openConnectionCount == 0 })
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
            #expect(await eventuallyHolds { server.openConnectionCount == 1 })
            #expect(transport.idleHTTPConnectionCount == 1)
        }
    }

    @Test func expiredIdleConnectionIsClosed() async throws {
        var configuration = RemoteHTTPConnectionPoolConfiguration()
        configuration.idleTimeout = .milliseconds(50)

        try await withFixture(configuration) { server, transport in
            _ = try await transport.sendRequest(server.request("/length"))
            #expect(await eventuallyHolds {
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
            #expect(await eventuallyHolds { transport.idleHTTPConnectionCount == 0 })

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
                #expect(await eventuallyHolds { server.gatedRequestCount == 3 })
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
                #expect(await eventuallyHolds { server.gatedRequestCount == 4 })
                server.releaseGate()
                try await group.waitForAll()
            }
            #expect(server.acceptedConnectionCount == 4)
            #expect(transport.idleHTTPConnectionCount == 2)
            #expect(await eventuallyHolds { server.openConnectionCount == 2 })
        }
    }

    @Test func shutdownClosesIdleConnections() async throws {
        try await withFixture { server, transport in
            _ = try await transport.sendRequest(server.request("/length"))
            #expect(transport.idleHTTPConnectionCount == 1)
            #expect(server.openConnectionCount == 1)

            try await transport.shutdown()
            #expect(transport.idleHTTPConnectionCount == 0)
            #expect(await eventuallyHolds { server.openConnectionCount == 0 })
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
            #expect(await eventuallyHolds { transport.idleHTTPConnectionCount == 0 })
            #expect(await eventuallyHolds { server.openConnectionCount == 0 })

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
            #expect(await eventuallyHolds { server.openConnectionCount == 0 })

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
            #expect(await eventuallyHolds { servers[0].openConnectionCount == 0 })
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
            #expect(await eventuallyHolds { server.openConnectionCount == 0 })
            #expect(await eventuallyHolds { transport.idleHTTPConnectionCount == 0 })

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
            #expect(await eventuallyHolds { server.openConnectionCount == 0 })

            let next = try await transport.sendRequest(server.request("/length"))
            #expect(next.status == 200)
            #expect(next.body == Data("hello".utf8))
            #expect(server.acceptedConnectionCount == 2)
            #expect(server.requestCount == 2)
        }
    }

    //
    // The tests below are tests of components: the pipeline is built here, with
    // the real guards and connection of the transport but without TLS and the
    // HTTP codec, and what `openHTTPConnection` and the pool install when is
    // done by hand. The wiring of `RemoteTransportCore` is not exercised.

    // MARK: - Fixture

    /// Idle connections that only a release, a shutdown or the end of the test
    /// can close. The fixtures use it unless a test verifies the expiry: the 20
    /// seconds of the default pool would also run out while a stalled runner
    /// holds a test between the parking of a connection and its reuse.
    static var neverExpiring: RemoteHTTPConnectionPoolConfiguration {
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

    func withServers(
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

    /// A new connection to `server`, as the transport builds it: the guards
    /// and the connection of the transport, minus TLS and the HTTP codec, which
    /// nothing here reaches. It starts reserved for its opener, with no unusable
    /// handler and no run-task.
    func makeComponentConnection(to server: LocalKeepAliveHTTPServer) async throws -> ComponentConnection {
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
struct HandshakeFailure: Error {}

/// A connection built by hand from the components of the transport.
struct ComponentConnection: Sendable {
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
