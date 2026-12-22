//
//  LocalKeepAliveHTTPServer.swift
//  ZenCODE
//

import Foundation
import NIOCore
import NIOPosix
import Synchronization
import Testing
@testable import ZenCODERuntime

/// This server answers by request path.
final class LocalKeepAliveHTTPServer: Sendable {
    /// A request waiting for ``releaseGate()``, with what is written then.
    private struct Gated {
        let channel: any Channel
        let reply: String
    }

    private final class Gate: Sendable {
        let requests = Mutex<[Gated]>([])
    }

    private let server: LocalHTTPServer
    private let gated: Gate

    init() async throws {
        let gated = Gate()
        self.gated = gated
        server = try await LocalHTTPServer { request, channel in
            Self.respond(to: request.path, on: channel, gated: gated)
        }
    }

    private static func respond(to path: String, on channel: any Channel, gated: Gate) {
        switch path {
        case "/length":
            LocalHTTPServer.write("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello", to: channel)
        case "/sse":
            LocalHTTPServer.write(
                "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n",
                to: channel
            )
            LocalHTTPServer.write(LocalHTTPServer.chunk("data: one\n\n"), to: channel)
            LocalHTTPServer.write(LocalHTTPServer.chunk("data: two\n\n"), to: channel)
            LocalHTTPServer.write("0\r\n\r\n", to: channel)
        case "/close-header":
            LocalHTTPServer.write("HTTP/1.1 200 OK\r\nContent-Length: 5\r\nConnection: close\r\n\r\nhello", to: channel)
        case "/http10":
            LocalHTTPServer.write("HTTP/1.0 200 OK\r\nContent-Length: 5\r\n\r\nhello", to: channel)
        case "/stall":
            // Half of the announced body, then nothing.
            LocalHTTPServer.write("HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nhello", to: channel)
        case "/trailing-response":
            // The response, then a second one nobody asked for, in the
            // same write.
            LocalHTTPServer.write(
                "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello"
                    + "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nspuri",
                to: channel
            )
        case "/trailing-byte":
            // One byte after the end of the body, in the same write.
            LocalHTTPServer.write("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhellox", to: channel)
        case "/separate-trailing-response":
            // The response, then a second one nobody asked for, in a
            // write of its own right after it.
            LocalHTTPServer.write("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello", to: channel)
            LocalHTTPServer.write("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nspuri", to: channel)
        case "/separate-trailing-byte":
            LocalHTTPServer.write("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello", to: channel)
            LocalHTTPServer.write("x", to: channel)
        case "/switching":
            LocalHTTPServer.write(
                "HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: test\r\n\r\n",
                to: channel
            )
        case "/gate":
            gated.requests.withLock { $0.append(Gated(channel: channel, reply: "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello")) }
        case "/partial":
            // The head and the start of the body; the rest waits for
            // `releaseGate()`.
            gated.requests.withLock { $0.append(Gated(channel: channel, reply: "lo")) }
            LocalHTTPServer.write("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhel", to: channel)
        default:
            LocalHTTPServer.write("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n", to: channel)
        }
    }

    var port: Int { server.port }
    var acceptedConnectionCount: Int { server.acceptedConnectionCount }
    var openConnectionCount: Int { server.openConnections.count }
    var requestCount: Int { server.requests.count }

    /// Requests to `/gate` and `/partial` waiting for ``releaseGate()`` on a
    /// connection still open.
    var gatedRequestCount: Int {
        gated.requests.withLock { $0.count { $0.channel.isActive } }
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
        let waiting = gated.requests.withLock { requests in
            defer { requests.removeAll() }
            return requests
        }
        for request in waiting {
            LocalHTTPServer.write(request.reply, to: request.channel)
        }
    }

    /// Writes `bytes` on every open connection, outside of any exchange.
    func send(_ bytes: String) {
        for channel in server.openConnections {
            LocalHTTPServer.write(bytes, to: channel)
        }
    }

    func closeConnections() {
        server.closeConnections()
    }

    func stop() async {
        await server.stop()
    }
}
