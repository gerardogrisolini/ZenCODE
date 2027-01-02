//
//  LocalHTTPServer.swift
//  ZenCODECoreTests
//

import Foundation
import NIOCore
import NIOPosix
import Synchronization
import Testing

/// A cleartext HTTP/1.1 server on an ephemeral loopback port. It records every
/// connection it accepts and every request it receives, in order, and hands
/// each request to `respond`, which writes on the connection whatever the test
/// needs. A request is consumed whole, so that the bytes of one never leak into
/// the next on a reused connection.
final class LocalHTTPServer: Sendable {
    struct Request: Sendable {
        /// The request target.
        let path: String
        /// The header values, by lowercase name.
        let headers: [String: String]
        let body: Data
        /// Its position among the requests the server received.
        let index: Int
    }

    private struct State {
        var accepted = 0
        var requests: [Request] = []
        var open: [ObjectIdentifier: any Channel] = [:]
    }

    private final class Recorder: Sendable {
        let state = Mutex(State())
        let respond: @Sendable (Request, any Channel) -> Void

        init(respond: @escaping @Sendable (Request, any Channel) -> Void) {
            self.respond = respond
        }
    }

    private final class Handler: ChannelInboundHandler {
        typealias InboundIn = ByteBuffer

        private let recorder: Recorder
        private var pending: [UInt8] = []

        init(recorder: Recorder) {
            self.recorder = recorder
        }

        func channelActive(context: ChannelHandlerContext) {
            let channel = context.channel
            recorder.state.withLock { state in
                state.accepted += 1
                state.open[ObjectIdentifier(channel)] = channel
            }
            context.fireChannelActive()
        }

        func channelInactive(context: ChannelHandlerContext) {
            let id = ObjectIdentifier(context.channel)
            recorder.state.withLock { $0.open[id] = nil }
            context.fireChannelInactive()
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            var buffer = Self.unwrapInboundIn(data)
            pending.append(contentsOf: buffer.readBytes(length: buffer.readableBytes) ?? [])
            while let (path, headers, body) = takeRequest() {
                let request = recorder.state.withLock { state in
                    let request = Request(path: path, headers: headers, body: body, index: state.requests.count)
                    state.requests.append(request)
                    return request
                }
                recorder.respond(request, context.channel)
            }
        }

        func errorCaught(context: ChannelHandlerContext, error: any Error) {
            context.close(promise: nil)
        }

        /// Removes one complete request, head and `Content-Length` body, from
        /// the bytes received.
        private func takeRequest() -> (path: String, headers: [String: String], body: Data)? {
            guard let headEnd = pending.firstRange(of: Array("\r\n\r\n".utf8)) else {
                return nil
            }
            let lines = String(decoding: pending[..<headEnd.lowerBound], as: UTF8.self).split(separator: "\r\n")
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                headers[parts[0].lowercased()] = parts.last?.trimmingCharacters(in: .whitespaces)
            }
            let contentLength = headers["content-length"].flatMap { Int($0) } ?? 0
            let total = headEnd.upperBound + contentLength
            guard pending.count >= total else {
                return nil
            }
            let body = Data(pending[headEnd.upperBound..<total])
            pending.removeFirst(total)
            let parts = lines.first?.split(separator: " ") ?? []
            return (parts.count > 1 ? String(parts[1]) : "", headers, body)
        }
    }

    private let recorder: Recorder
    private let listener: any Channel
    let port: Int

    init(respond: @escaping @Sendable (Request, any Channel) -> Void) async throws {
        let recorder = Recorder(respond: respond)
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

    var baseURL: String { "http://127.0.0.1:\(port)" }

    /// Connections accepted since the server started.
    var acceptedConnectionCount: Int { recorder.state.withLock { $0.accepted } }

    /// The connections that are still open.
    var openConnections: [any Channel] { recorder.state.withLock { Array($0.open.values) } }

    /// The requests received so far on all connections, in order.
    var requests: [Request] { recorder.state.withLock { $0.requests } }

    /// Closes every open connection from the server side.
    func closeConnections() {
        for channel in openConnections {
            channel.close(promise: nil)
        }
    }

    func stop() async {
        closeConnections()
        _ = try? await listener.close().get()
    }

    // MARK: - Writing

    static func write(_ text: String, to channel: any Channel) {
        channel.writeAndFlush(ByteBuffer(string: text), promise: nil)
    }

    /// `text` as one chunk of a `Transfer-Encoding: chunked` body.
    static func chunk(_ text: String) -> String {
        "\(String(text.utf8.count, radix: 16))\r\n\(text)\r\n"
    }
}
