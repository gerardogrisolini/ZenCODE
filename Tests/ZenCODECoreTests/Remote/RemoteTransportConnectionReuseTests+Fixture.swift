//
//  RemoteTransportConnectionReuseTests+Fixture.swift
//  ZenCODE
//

import Foundation
import NIOCore
import NIOPosix
import Testing
@testable import ZenCODERuntime

extension RemoteTransportConnectionReuseTests {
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

    /// The next request is sent once, on a second connection, and gets its own response.
    func expectNextRequestOnASecondConnection(
        _ server: LocalKeepAliveHTTPServer,
        _ transport: RemoteTransportCore
    ) async throws {
        let next = try await transport.sendRequest(server.request("/length"))
        #expect(next.status == 200)
        #expect(next.body == Data("hello".utf8))
        #expect(server.acceptedConnectionCount == 2)
        #expect(server.requestCount == 2)
    }

    func withFixture(
        _ configuration: RemoteHTTPConnectionPoolConfiguration = Self.neverExpiring,
        _ body: (LocalKeepAliveHTTPServer, RemoteTransportCore) async throws -> Void
    ) async throws {
        try await withFixture(configuration, serverCount: 1) { servers, transport in
            try await body(servers[0], transport)
        }
    }

    /// `serverCount` servers, one endpoint each, and a transport with its own
    /// event-loop thread.
    func withFixture(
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
