//
//  RemoteTransportRunsTests.swift
//  ZenCODE
//
//  Characterization of the run tracking that keeps a transport's scoped NIO
//  tasks off an event loop that a shutdown is about to close.
//

import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import Synchronization
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite("Remote transport run tracking")
struct RemoteTransportRunsTests {
    @Test("waiting for runs returns at once when none is active")
    func waitsForNothing() async {
        let runs = RemoteTransportRuns()
        await runs.waitForAllEnded()
    }

    @Test("a run that ended before the teardown was installed is not resumed")
    func endBeforeInstallIsHarmless() async {
        let runs = RemoteTransportRuns()
        let run = runs.begin()
        runs.end(run)

        let resumed = Mutex(false)
        runs.install({ resumed.withLock { $0 = true } }, into: run)
        await runs.waitForAllEnded()

        #expect(!resumed.withLock { $0 })
    }

    @Test("abandoning resumes a run parked in its driver and the wait completes")
    func abandonmentEndsParkedRun() async {
        let runs = RemoteTransportRuns()
        let run = runs.begin()
        let abandoned = Mutex(false)
        runs.install({
            abandoned.withLock { $0 = true }
            runs.end(run)
        }, into: run)

        await runs.abandonAll()
        await runs.waitForAllEnded()

        #expect(abandoned.withLock { $0 })
    }

    @Test("a run whose teardown arrives during the abandonment is resumed at once")
    func installDuringAbandonmentResumesImmediately() async {
        let runs = RemoteTransportRuns()
        let run = runs.begin()
        await runs.abandonAll()

        let resumed = Mutex(false)
        await withCheckedContinuation { continuation in
            runs.install({
                resumed.withLock { $0 = true }
                continuation.resume()
            }, into: run)
        }

        #expect(resumed.withLock { $0 })
    }

    @Test("the wait stays open while another run is still active")
    func waitsForEveryRun() async {
        let runs = RemoteTransportRuns()
        let first = runs.begin()
        let second = runs.begin()

        runs.end(first)
        await runs.abandonAll()
        runs.end(second)
        await runs.waitForAllEnded()
    }
}

@Suite("Remote transport owned-group shutdown")
struct RemoteTransportOwnedGroupShutdownTests {
    @Test("a rejected upgrade does not keep the owned group's shutdown waiting")
    func shutdownAfterRejectedUpgradeReturns() async throws {
        let server = try await RejectedUpgradeServer.start()
        let transport = RemoteTransportCore(owningEventLoopThreads: 1)
        do {
            await #expect(throws: RemoteTransportError.self) {
                _ = try await transport.connectWebSocket(
                    .init(url: server.upgradeURL, timeout: .seconds(30))
                )
            }
            // The upgrade never started a run-task: the shutdown must neither
            // wait for one nor leave the group alive.
            try await transport.shutdown()
        } catch {
            try? await transport.shutdown()
            await server.shutdown()
            throw error
        }
        await server.shutdown()
    }

    @Test("shutdown ends a stream nobody drains and releases its event loop")
    func shutdownEndsUndrainedStream() async throws {
        let server = try await StalledResponseServer.start()
        let transport = RemoteTransportCore(owningEventLoopThreads: 1)
        do {
            let response = try await transport.openHTTPStream(
                .init(url: server.streamURL, timeout: .seconds(30))
            )
            // Nothing consumes `response.body`: the run-task waits in its
            // driver, which only the shutdown may resume.
            try await transport.shutdown()

            var deliveredChunks = 0
            do {
                for try await _ in response.body {
                    deliveredChunks += 1
                }
            } catch {
                // A consumer that arrives after the abandonment can observe the
                // terminal error instead of a clean end; either way the stream
                // ends instead of leaving the caller parked.
            }
            #expect(deliveredChunks == 0)
        } catch {
            try? await transport.shutdown()
            await server.shutdown()
            throw error
        }
        await server.shutdown()
    }
}

/// Loopback HTTP server that answers a request with headers only: the response
/// body never arrives, so the client's channel task stays parked.
private final class StalledResponseServer: Sendable {
    private let group: MultiThreadedEventLoopGroup
    private let channel: any Channel

    private init(group: MultiThreadedEventLoopGroup, channel: any Channel) {
        self.group = group
        self.channel = channel
    }

    static func start() async throws -> StalledResponseServer {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        do {
            let channel = try await ServerBootstrap(group: group)
                .serverChannelOption(ChannelOptions.backlog, value: 16)
                .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
                .childChannelInitializer { channel in
                    channel.eventLoop.makeCompletedFuture {
                        try channel.pipeline.syncOperations.configureHTTPServerPipeline(
                            withPipeliningAssistance: false
                        )
                        try channel.pipeline.syncOperations.addHandler(StalledResponseHandler())
                    }
                }
                .bind(host: "127.0.0.1", port: 0)
                .get()
            return StalledResponseServer(group: group, channel: channel)
        } catch {
            try? await group.shutdownGracefully()
            throw error
        }
    }

    var streamURL: URL {
        URL(string: "http://127.0.0.1:\(channel.localAddress!.port!)/stream")!
    }

    func shutdown() async {
        _ = try? await channel.close().get()
        try? await group.shutdownGracefully()
    }
}

private final class StalledResponseHandler: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private let answered = Mutex(false)

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard case .end = Self.unwrapInboundIn(data) else { return }
        let shouldAnswer = answered.withLock { answered in
            guard !answered else { return false }
            answered = true
            return true
        }
        guard shouldAnswer else { return }

        var headers = HTTPHeaders()
        headers.add(name: "content-type", value: "text/event-stream")
        headers.add(name: "content-length", value: "1024")
        context.write(
            Self.wrapOutboundOut(
                .head(HTTPResponseHead(version: .http1_1, status: .ok, headers: headers))
            ),
            promise: nil
        )
        context.flush()
    }
}

/// Loopback HTTP server that declines every WebSocket upgrade with `200 OK`, so
/// the client fails while waiting for the upgrade.
private final class RejectedUpgradeServer: Sendable {
    private let group: MultiThreadedEventLoopGroup
    private let channel: any Channel

    private init(group: MultiThreadedEventLoopGroup, channel: any Channel) {
        self.group = group
        self.channel = channel
    }

    static func start() async throws -> RejectedUpgradeServer {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        do {
            let channel = try await ServerBootstrap(group: group)
                .serverChannelOption(ChannelOptions.backlog, value: 16)
                .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
                .childChannelInitializer { channel in
                    channel.eventLoop.makeCompletedFuture {
                        try channel.pipeline.syncOperations.configureHTTPServerPipeline(
                            withPipeliningAssistance: false
                        )
                        try channel.pipeline.syncOperations.addHandler(RejectedUpgradeHandler())
                    }
                }
                .bind(host: "127.0.0.1", port: 0)
                .get()
            return RejectedUpgradeServer(group: group, channel: channel)
        } catch {
            try? await group.shutdownGracefully()
            throw error
        }
    }

    var upgradeURL: URL {
        URL(string: "ws://127.0.0.1:\(channel.localAddress!.port!)/socket")!
    }

    func shutdown() async {
        _ = try? await channel.close().get()
        try? await group.shutdownGracefully()
    }
}

private final class RejectedUpgradeHandler: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private let answered = Mutex(false)

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard case .end = Self.unwrapInboundIn(data) else { return }
        let shouldAnswer = answered.withLock { answered in
            guard !answered else { return false }
            answered = true
            return true
        }
        guard shouldAnswer else { return }

        var headers = HTTPHeaders()
        headers.add(name: "content-length", value: "0")
        context.write(
            Self.wrapOutboundOut(
                .head(HTTPResponseHead(version: .http1_1, status: .ok, headers: headers))
            ),
            promise: nil
        )
        context.writeAndFlush(Self.wrapOutboundOut(.end(nil)), promise: nil)
    }
}
