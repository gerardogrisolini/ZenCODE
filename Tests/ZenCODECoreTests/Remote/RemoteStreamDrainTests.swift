//
//  RemoteStreamDrainTests.swift
//  ZenCODE
//
//  The bounded read of what follows the `[DONE]` marker of an OpenAI-compatible
//  stream, so that the connection can return to the keep-alive pool. Runs the
//  real `RemoteGenerationClient` and `RemoteTransportCore` against a local
//  cleartext server that scripts the end of each response.
//

import Foundation
import NIOCore
import NIOPosix
import Synchronization
import Testing
@testable import ZenCODERuntime

struct RemoteStreamDrainTests {
    // MARK: - OpenAI-compatible client

    @Test func doneFollowedByTheTerminatorKeepsTheConnection() async throws {
        try await withFixture { server, transport, client in
            let first = try await stream(client, "/done-end")
            #expect(first.text == "Hello world")
            #expect(first.stopReason == "stop")
            // The connection was parked before the call returned.
            #expect(transport.idleHTTPConnectionCount == 1)

            let second = try await stream(client, "/done-end")
            #expect(second.text == "Hello world")
            #expect(server.acceptedConnectionCount == 1)
            #expect(server.requestCount == 2)
        }
    }

    @Test func doneWithTheStreamHeldOpenClosesTheConnectionAfterTheBudget() async throws {
        try await withFixture(drainBudget: .milliseconds(100)) { server, transport, client in
            let first = try await stream(client, "/done-open")
            #expect(first.text == "Hello world")
            #expect(first.stopReason == "stop")
            #expect(transport.idleHTTPConnectionCount == 0)
            await expectEventually { server.openConnectionCount == 0 }

            let second = try await stream(client, "/done-open")
            #expect(second.text == "Hello world")
            #expect(server.acceptedConnectionCount == 2)
            // One request per call: nothing was sent again.
            #expect(server.requestCount == 2)
            await expectEventually { server.openConnectionCount == 0 }
        }
    }

    @Test func eventsAndCommentsAfterDoneAreDiscardedAndTheConnectionIsReused() async throws {
        try await withFixture { server, transport, client in
            let first = try await stream(client, "/done-extra")
            // The late event after [DONE] never reaches the result.
            #expect(first.text == "Hello world")
            #expect(first.stopReason == "stop")
            #expect(transport.idleHTTPConnectionCount == 1)

            let second = try await stream(client, "/done-extra")
            #expect(second.text == "Hello world")
            #expect(server.acceptedConnectionCount == 1)
            #expect(server.requestCount == 2)
        }
    }

    @Test func trickleAfterDoneIsStoppedByTheTotalDeadline() async throws {
        // The cap is far above what the trickle sends, and each chunk arrives
        // well within the budget: only a total deadline can end the drain.
        try await withFixture(
            drainBudget: .milliseconds(150),
            drainMaximumBytes: 64 * 1_024 * 1_024
        ) { server, transport, client in
            let first = try await stream(client, "/done-trickle")
            #expect(first.text == "Hello world")
            #expect(server.trickledChunkCount >= 1)
            #expect(transport.idleHTTPConnectionCount == 0)
            await expectEventually { server.openConnectionCount == 0 }

            let second = try await stream(client, "/done-trickle")
            #expect(second.text == "Hello world")
            #expect(server.acceptedConnectionCount == 2)
            #expect(server.requestCount == 2)
        }
    }

    @Test func cancellationDuringTheDrainClosesTheConnection() async throws {
        // A budget no test can wait out: only the cancellation ends the drain.
        try await withFixture(
            drainBudget: .seconds(600),
            drainMaximumBytes: Int.max
        ) { server, transport, client in
            let finished = Signal()
            let call = Task {
                defer { finished.raise() }
                return try await client.streamRequest(
                    path: "/done-trickle",
                    body: ["stream": true],
                    onEvent: { _ in },
                    eventParser: ChatCompletionsStreamParser.parse
                )
            }
            await expectEventually { server.trickledChunkCount >= 5 }
            call.cancel()

            guard await eventually({ finished.isRaised() }) else {
                Issue.record("The stream call ignored its cancellation.")
                return
            }
            switch await call.result {
            case let .success(result):
                // Cancelled after [DONE]: the result is complete and does not
                // depend on how the drain ended.
                #expect(result.text == "Hello world")
            case let .failure(error):
                // Cancelled before [DONE] was handled.
                #expect(error is CancellationError)
            }
            #expect(transport.idleHTTPConnectionCount == 0)
            await expectEventually { server.openConnectionCount == 0 }

            let next = try await stream(client, "/done-end")
            #expect(next.text == "Hello world")
            #expect(server.acceptedConnectionCount == 2)
        }
    }

    @Test func streamEndingWithoutDoneBehavesAsBefore() async throws {
        try await withFixture { server, transport, client in
            let first = try await stream(client, "/no-done")
            #expect(first.text == "Hello world")
            #expect(first.stopReason == "stop")
            // The body was read to its end by the loop itself.
            #expect(transport.idleHTTPConnectionCount == 1)

            let second = try await stream(client, "/no-done")
            #expect(second.text == "Hello world")
            #expect(server.acceptedConnectionCount == 1)
            #expect(server.requestCount == 2)
        }
    }

    @Test func kimiStreamEndingWithoutDoneStillFails() async throws {
        try await withFixture(kimi: true) { server, transport, client in
            let error = await #expect(throws: RemoteGenerationClientError.self) {
                try await stream(client, "/no-done")
            }
            guard case let .remoteFailure(message) = error else {
                Issue.record("Unexpected error: \(String(describing: error)).")
                return
            }
            #expect(message == "Kimi streaming response ended before the [DONE] marker.")

            // With the marker the same client succeeds and reuses the connection.
            let result = try await stream(client, "/done-end")
            #expect(result.text == "Hello world")
            #expect(transport.idleHTTPConnectionCount == 1)
            #expect(server.acceptedConnectionCount == 1)
            #expect(server.requestCount == 2)
        }
    }

    @Test func aTrailingBurstBeyondTheByteCapClosesTheConnection() async throws {
        try await withFixture(drainMaximumBytes: 2_048) { server, transport, client in
            let first = try await stream(client, "/done-burst")
            #expect(first.text == "Hello world")
            #expect(transport.idleHTTPConnectionCount == 0)
            await expectEventually { server.openConnectionCount == 0 }

            let second = try await stream(client, "/done-end")
            #expect(second.text == "Hello world")
            #expect(server.acceptedConnectionCount == 2)
        }
    }

    // MARK: - drainToEnd

    @Test func drainReportsWhetherTheBodyEnded() async throws {
        try await withFixture { server, transport, _ in
            var ending = try await openEvents(server, transport, "/done-end")
            try await readThroughDone(&ending)
            #expect(
                await ending.drainToEnd(budget: Self.unexhaustibleDrainBudget, maximumBytes: 1_024)
            )
            #expect(transport.idleHTTPConnectionCount == 1)

            var open = try await openEvents(server, transport, "/done-open")
            try await readThroughDone(&open)
            #expect(await open.drainToEnd(budget: .milliseconds(100), maximumBytes: 1_024) == false)
            // The request reused the connection parked by the first one, and the
            // expired drain closed it.
            #expect(transport.idleHTTPConnectionCount == 0)
            #expect(server.acceptedConnectionCount == 1)
            await expectEventually { server.openConnectionCount == 0 }
        }
    }

    @Test func drainWithoutBudgetClosesTheConnection() async throws {
        try await withFixture { server, transport, _ in
            var iterator = try await openEvents(server, transport, "/done-end")
            try await readThroughDone(&iterator)
            // A zero timeout would disable the read watchdog: no read happens.
            #expect(await iterator.drainToEnd(budget: .zero, maximumBytes: 1_024) == false)
            #expect(transport.idleHTTPConnectionCount == 0)
            await expectEventually { server.openConnectionCount == 0 }
        }
    }

    @Test func drainOfAnEndedStreamChangesNothing() async throws {
        try await withFixture { server, transport, _ in
            var iterator = try await openEvents(server, transport, "/done-end")
            while try await iterator.next() != nil {}
            #expect(transport.idleHTTPConnectionCount == 1)

            #expect(await iterator.drainToEnd(budget: .zero, maximumBytes: 0))
            #expect(await iterator.drainToEnd())
            #expect(transport.idleHTTPConnectionCount == 1)
            #expect(server.openConnectionCount == 1)
        }
    }

    @Test func cancellationOfTheDrainReturnsFalseAndClosesTheConnection() async throws {
        try await withFixture { server, transport, _ in
            let reachedDone = Signal()
            let finished = Signal()
            let drain = Task {
                defer { finished.raise() }
                var iterator = try await openEvents(server, transport, "/done-trickle")
                try await readThroughDone(&iterator)
                reachedDone.raise()
                return await iterator.drainToEnd(budget: .seconds(600), maximumBytes: Int.max)
            }
            await expectEventually { reachedDone.isRaised() && server.trickledChunkCount >= 5 }
            drain.cancel()

            guard await eventually({ finished.isRaised() }) else {
                Issue.record("The drain ignored its cancellation.")
                return
            }
            let drained = try await drain.value
            #expect(drained == false)
            #expect(transport.idleHTTPConnectionCount == 0)
            await expectEventually { server.openConnectionCount == 0 }
        }
    }

    // MARK: - Fixture

    /// The default budget of the drains that must end with the connection back
    /// in the pool. A budget is read against the wall clock, which keeps running
    /// while a loaded runner leaves the test, its event loops and the server
    /// without a thread (in CI every test of a parallel run lasted about 27
    /// seconds): the bytes the drain waits for are already there, but the budget
    /// expires first and the connection is closed instead of parked. This one no
    /// stall can exhaust, and costs nothing on a healthy run, because the drain
    /// ends when the body does (the chunked terminator, or the byte cap). Only
    /// the tests that verify the expiry pass a small budget of their own.
    private static let unexhaustibleDrainBudget: Duration = .seconds(600)

    /// Idle connections that only the end of the test closes: the 20 seconds of
    /// the default pool would also run out while a stalled runner holds the test
    /// between the parking of a connection and its reuse.
    private static var neverExpiring: RemoteHTTPConnectionPoolConfiguration {
        var configuration = RemoteHTTPConnectionPoolConfiguration()
        configuration.idleTimeout = .seconds(3_600)
        return configuration
    }

    private func withFixture(
        drainBudget: Duration = Self.unexhaustibleDrainBudget,
        drainMaximumBytes: Int = 64 * 1_024,
        kimi: Bool = false,
        _ body: (LocalSSEServer, RemoteTransportCore, RemoteGenerationClient) async throws -> Void
    ) async throws {
        let server = try await LocalSSEServer()
        let transport = RemoteTransportCore(
            owningEventLoopThreads: 1,
            httpPoolConfiguration: Self.neverExpiring
        )
        let client = makeClient(
            server: server,
            transport: transport,
            drainBudget: drainBudget,
            drainMaximumBytes: drainMaximumBytes,
            kimi: kimi
        )
        do {
            try await body(server, transport, client)
        } catch {
            try? await transport.shutdown()
            await server.stop()
            throw error
        }
        try await transport.shutdown()
        await server.stop()
    }

    private func makeClient(
        server: LocalSSEServer,
        transport: RemoteTransportCore,
        drainBudget: Duration,
        drainMaximumBytes: Int,
        kimi: Bool
    ) -> RemoteGenerationClient {
        let provider = kimi
            ? AgentRemoteProvider(
                name: "Kimi",
                baseURL: server.baseURL,
                modelID: "kimi-drain-test",
                providerProfileID: .moonshot,
                protocolProfileID: .openAIChatCompletions
            )
            : AgentRemoteProvider(
                name: "Loopback",
                baseURL: server.baseURL,
                modelID: "loopback-drain-test"
            )
        return RemoteGenerationClient(
            configuration: AgentRuntimeConfiguration(
                modelID: nil,
                workingDirectory: FileManager.default.temporaryDirectory,
                maxToolRounds: 1,
                toolAuthorizationHandler: nil
            ),
            provider: provider,
            apiKey: "drain-test-key",
            transport: transport,
            ds4Generation: nil,
            streamDrainBudget: drainBudget,
            streamDrainMaximumBytes: drainMaximumBytes
        )
    }
}

// MARK: - Helpers

/// Runs one chat-completions stream request, failing instead of hanging when
/// it does not finish within 30 seconds.
private func stream(
    _ client: RemoteGenerationClient,
    _ path: String
) async throws -> RemoteStreamResult {
    try await withDeadline {
        try await client.streamRequest(
            path: path,
            body: ["stream": true],
            onEvent: { _ in },
            eventParser: ChatCompletionsStreamParser.parse
        )
    }
}

private struct DeadlineExceeded: Error {}

private func withDeadline<T: Sendable>(
    _ operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask {
            try await operation()
        }
        group.addTask {
            try await Task.sleep(for: .seconds(30))
            throw DeadlineExceeded()
        }
        defer { group.cancelAll() }
        guard let value = try await group.next() else {
            throw DeadlineExceeded()
        }
        return value
    }
}

private func openEvents(
    _ server: LocalSSEServer,
    _ transport: RemoteTransportCore,
    _ path: String
) async throws -> RemoteSSEEventStream.AsyncIterator {
    let response = try await transport.openHTTPStream(server.request(path))
    return response.body.sseEvents().makeAsyncIterator()
}

private func readThroughDone(
    _ iterator: inout RemoteSSEEventStream.AsyncIterator
) async throws {
    while let event = try await iterator.next() {
        if event.data == "[DONE]" {
            return
        }
    }
    Issue.record("The stream ended without the [DONE] marker.")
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

/// Expects `condition` to hold within 30 seconds. A helper instead of a closure
/// inside `#expect`: the closures of macro expansions collide in name with
/// their siblings in the same function and crash the compiler.
private func expectEventually(
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: () -> Bool
) async {
    let held = await eventually(condition)
    #expect(held, sourceLocation: sourceLocation)
}

/// A flag a task raises when it reaches a point the test polls for.
private final class Signal: Sendable {
    private let flag = Mutex(false)

    func raise() {
        flag.withLock { $0 = true }
    }

    func isRaised() -> Bool {
        flag.withLock { $0 }
    }
}

/// A cleartext HTTP/1.1 server on an ephemeral loopback port. Every route
/// answers a chat-completions stream (`Hello`, ` world`, then `[DONE]`) and
/// differs in how the response ends. It records the connections it accepts and
/// the requests it receives; a request with a body is consumed whole, so that
/// the bytes of one never leak into the next on a reused connection.
private final class LocalSSEServer: Sendable {
    private struct State {
        var accepted = 0
        var requests = 0
        var trickledChunks = 0
        var open: [ObjectIdentifier: any Channel] = [:]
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
            state.withLock { $0.open[ObjectIdentifier(channel)] = nil }
        }

        /// `target` is the request target; its first path component picks the
        /// script.
        func respond(to target: String, on channel: any Channel) {
            state.withLock { $0.requests += 1 }
            let route = target.split(separator: "/").first.map(String.init) ?? ""
            switch route {
            case "done-end":
                // [DONE], then the chunked terminator right away.
                writeStream(to: channel)
                Self.send(Self.chunk(Self.done), to: channel)
                Self.send("0\r\n\r\n", to: channel)
            case "done-open":
                // [DONE], then silence on an open stream.
                writeStream(to: channel)
                Self.send(Self.chunk(Self.done), to: channel)
            case "done-extra":
                // A comment and a late event after [DONE], then the terminator.
                writeStream(to: channel)
                Self.send(Self.chunk(Self.done), to: channel)
                Self.send(Self.chunk(": keep-alive\n\n"), to: channel)
                Self.send(Self.chunk(Self.late), to: channel)
                Self.send("0\r\n\r\n", to: channel)
            case "done-trickle":
                // [DONE], then a few bytes every 10 ms, never ending.
                writeStream(to: channel)
                Self.send(Self.chunk(Self.done), to: channel)
                trickle(on: channel)
                channel.eventLoop.scheduleRepeatedTask(
                    initialDelay: .milliseconds(10),
                    delay: .milliseconds(10)
                ) { task in
                    guard channel.isActive else {
                        task.cancel()
                        return
                    }
                    self.trickle(on: channel)
                }
            case "done-burst":
                // [DONE], then 8 KiB of comments, then the terminator.
                writeStream(to: channel)
                Self.send(Self.chunk(Self.done), to: channel)
                let filler = ": " + String(repeating: "x", count: 1_020) + "\n"
                for _ in 0..<8 {
                    Self.send(Self.chunk(filler), to: channel)
                }
                Self.send("0\r\n\r\n", to: channel)
            case "no-done":
                // The stream ends without the marker.
                writeStream(to: channel)
                Self.send("0\r\n\r\n", to: channel)
            default:
                Self.send("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n", to: channel)
            }
        }

        private func trickle(on channel: any Channel) {
            Self.send(Self.chunk(": \n"), to: channel)
            state.withLock { $0.trickledChunks += 1 }
        }

        /// The head and the two content events every route starts with.
        private func writeStream(to channel: any Channel) {
            Self.send(
                "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n",
                to: channel
            )
            Self.send(Self.chunk(Self.first), to: channel)
            Self.send(Self.chunk(Self.second), to: channel)
        }

        private static let first = "data: {\"choices\":[{\"delta\":{\"content\":\"Hello\"}}]}\n\n"
        private static let second =
            "data: {\"choices\":[{\"delta\":{\"content\":\" world\"},\"finish_reason\":\"stop\"}]}\n\n"
        private static let done = "data: [DONE]\n\n"
        private static let late = "data: {\"choices\":[{\"delta\":{\"content\":\" LATE\"}}]}\n\n"

        static func send(_ text: String, to channel: any Channel) {
            channel.writeAndFlush(ByteBuffer(string: text), promise: nil)
        }

        private static func chunk(_ text: String) -> String {
            "\(String(text.utf8.count, radix: 16))\r\n\(text)\r\n"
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
            recorder.didAccept(context.channel)
            context.fireChannelActive()
        }

        func channelInactive(context: ChannelHandlerContext) {
            recorder.didClose(context.channel)
            context.fireChannelInactive()
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            var buffer = Self.unwrapInboundIn(data)
            pending.append(contentsOf: buffer.readBytes(length: buffer.readableBytes) ?? [])
            while let target = takeRequest() {
                recorder.respond(to: target, on: context.channel)
            }
        }

        func errorCaught(context: ChannelHandlerContext, error: any Error) {
            context.close(promise: nil)
        }

        /// Removes one complete request, head and `Content-Length` body, from
        /// the bytes received and returns its target.
        private func takeRequest() -> String? {
            guard let headEnd = Self.endOfHead(in: pending) else {
                return nil
            }
            var lines = String(decoding: pending[..<headEnd], as: UTF8.self)
                .split(separator: "\r\n")
            guard !lines.isEmpty else {
                return nil
            }
            let requestLine = lines.removeFirst()
            var contentLength = 0
            for line in lines where line.lowercased().hasPrefix("content-length:") {
                let value = line.dropFirst("content-length:".count)
                contentLength = Int(value.trimmingCharacters(in: .whitespaces)) ?? 0
            }
            let total = headEnd + 4 + contentLength
            guard pending.count >= total else {
                return nil
            }
            pending.removeFirst(total)
            let parts = requestLine.split(separator: " ")
            return parts.count > 1 ? String(parts[1]) : ""
        }

        /// The index of the first `\r\n\r\n`.
        private static func endOfHead(in bytes: [UInt8]) -> Int? {
            guard bytes.count >= 4 else {
                return nil
            }
            for index in 0...(bytes.count - 4)
            where bytes[index] == 13 && bytes[index + 1] == 10
                && bytes[index + 2] == 13 && bytes[index + 3] == 10 {
                return index
            }
            return nil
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

    var baseURL: String {
        "http://127.0.0.1:\(port)"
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

    /// Chunks written to the `done-trickle` streams after `[DONE]`.
    var trickledChunkCount: Int {
        recorder.state.withLock { $0.trickledChunks }
    }

    func request(_ path: String) -> RemoteHTTPStreamingRequest {
        RemoteHTTPStreamingRequest(
            url: URL(string: "\(baseURL)\(path)")!,
            headers: [],
            timeout: .seconds(30)
        )
    }

    func stop() async {
        let channels = recorder.state.withLock { Array($0.open.values) }
        for channel in channels {
            channel.close(promise: nil)
        }
        _ = try? await listener.close().get()
    }
}
