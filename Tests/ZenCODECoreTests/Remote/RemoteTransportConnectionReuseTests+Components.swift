//
//  RemoteTransportConnectionReuseTests+Components.swift
//  ZenCODE
//

import Foundation
import NIOCore
import NIOPosix
import Synchronization
import Testing
@testable import ZenCODERuntime

extension RemoteTransportConnectionReuseTests {
    // MARK: - Components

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
            #expect(await eventuallyHolds { server.openConnectionCount == 1 })
            #expect(connection.isReusable)

            server.send("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nspuri")
            #expect(await eventuallyHolds { !connection.isReusable })
            #expect(await eventuallyHolds { !components.channel.isActive })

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
            #expect(await eventuallyHolds { server.openConnectionCount == 1 })
            #expect(connection.isReusable)

            server.closeConnections()
            // The run-task ends and the channel is closed, without any request.
            #expect(await eventuallyHolds { runGotNoExchange.withLock { $0 } })
            #expect(!connection.isReusable)
            #expect(await eventuallyHolds { !channel.isActive })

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
            #expect(await eventuallyHolds { released == nil })
            #expect(await eventuallyHolds { server.openConnectionCount == 0 })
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
            #expect(await eventuallyHolds { released == nil })

            server.releaseGate()
            var body = Data()
            for try await chunk in response.body {
                body.append(chunk)
            }
            #expect(body == Data("hello".utf8))
            // The response ended cleanly, but the pool of the released
            // transport no longer takes connections.
            #expect(await eventuallyHolds { server.openConnectionCount == 0 })
            #expect(server.acceptedConnectionCount == 1)
        }
    }
}
