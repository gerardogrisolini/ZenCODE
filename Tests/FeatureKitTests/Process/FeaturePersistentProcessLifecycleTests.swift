//
//  FeaturePersistentProcessLifecycleTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import FeatureKit
import Foundation
import Synchronization
import Testing

// Serialized: each case spawns a real child through Foundation.Process, whose exit servicing is process-global.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct FeaturePersistentProcessLifecycleTests {
    /// Execute a link to the checked-in script, never a file just written by
    /// this test: a sibling fork can otherwise keep it open for writing on Linux.
    private static func makeEventFixture() throws -> (root: URL, executable: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let executable = root.appendingPathComponent("fixture-feature")
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/persistent-events.sh")
        try FileManager.default.createSymbolicLink(at: executable, withDestinationURL: script)
        return (root, executable)
    }

    private static let tick = FeaturePersistentEvent(
        id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
        event: "fixture.tick",
        attributes: ["n": "1"],
        data: Data([0x01, 0x02, 0x03])
    )
    private static let tock = FeaturePersistentEvent(
        id: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!,
        event: "fixture.tock"
    )
    private static let late = FeaturePersistentEvent(
        id: UUID(uuidString: "33333333-3333-3333-3333-333333333333")!,
        event: "fixture.late",
        attributes: ["after": "response"]
    )

    /// A process of the event fixture that appends its events to `log`.
    private static func loggedProcess(_ fixture: (root: URL, executable: URL), _ log: EventLog) -> FeaturePersistentProcess {
        FeaturePersistentProcess(
            executableURL: fixture.executable,
            workingDirectory: fixture.root,
            eventHandler: { log.append($0) }
        )
    }

    private static func invokeRequest(
        _ toolName: String = "sample.run",
        inputData: Data = Data("{}".utf8)
    ) -> FeaturePersistentRequest {
        FeaturePersistentRequest(
            operation: .invoke,
            toolName: toolName,
            inputData: inputData,
            hostGatedToolName: nil,
            hostAcceptsEvents: true
        )
    }

    /// Polls until `condition` holds; a timeout only bounds a failure.
    private static func waitUntil(_ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while !condition() {
            guard ContinuousClock.now < deadline else {
                return false
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    /// Expects `body` to fail with a transport error of kind `.closed`.
    private static func expectClosed(
        _ body: () async throws -> Void,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        do {
            try await body()
            Issue.record("The request was answered.", sourceLocation: sourceLocation)
        } catch let error as FeaturePersistentProcessError {
            #expect(error.kind == .closed, sourceLocation: sourceLocation)
        } catch {
            Issue.record("Unexpected error: \(error)", sourceLocation: sourceLocation)
        }
    }

    @Test
    func eventsReachTheHandlerInOrderWithoutTouchingThePendingRequest() async throws {
        let fixture = try Self.makeEventFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let log = EventLog()
        let process = Self.loggedProcess(fixture, log)

        let first = try await process.response(to: Self.invokeRequest(), timeout: 30)
        #expect(first == Data("ok".utf8))
        // The two events precede the response on the wire, so the handler has them
        // by the time the request completes.
        #expect(Array(log.events.prefix(2)) == [.event(Self.tick), .event(Self.tock)])

        // The third arrives while no request is pending and must not disturb the
        // next one.
        #expect(try await Self.waitUntil { log.events.count >= 3 })
        #expect(log.events[2] == .event(Self.late))
        let second = try await process.response(to: Self.invokeRequest(), timeout: 30)
        #expect(second == Data("ok".utf8))
        #expect(try await Self.waitUntil { log.events.count >= 6 })
        #expect(Array(log.events[3 ... 5]) == [.event(Self.tick), .event(Self.tock), .event(Self.late)])
        #expect(log.endedCount == 0)

        await process.shutdown()
    }

    @Test
    func hostWithoutHandlerSkipsEventLinesAndStillGetsResponses() async throws {
        let fixture = try Self.makeEventFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let process = FeaturePersistentProcess(executableURL: fixture.executable, workingDirectory: fixture.root)

        for _ in 0 ..< 3 {
            let response = try await process.response(to: Self.invokeRequest(), timeout: 30)
            #expect(response == Data("ok".utf8))
        }
        await process.shutdown()
    }

    @Test
    func closingTheSessionReportsProcessEndedOnceAndLast() async throws {
        let fixture = try Self.makeEventFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let log = EventLog()
        let process = Self.loggedProcess(fixture, log)
        _ = try await process.response(to: Self.invokeRequest(), timeout: 30)

        await process.shutdown()
        await process.shutdown()

        #expect(log.endedCount == 1)
        #expect(log.events.last == .processEnded)
    }

    @Test
    func aChildThatExitsReportsProcessEndedOncePerChild() async throws {
        let fixture = try Self.makeEventFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let log = EventLog()
        let process = Self.loggedProcess(fixture, log)
        _ = try await process.response(to: Self.invokeRequest(), timeout: 30)
        let firstChild = try #require(await process.processIdentifier)

        // The child exits without answering: the request fails, the handler hears
        // that the child is gone, and the events it had sent are all before that.
        await #expect(throws: (any Error).self) {
            _ = try await process.response(to: Self.invokeRequest("exit"), timeout: 30)
        }
        #expect(try await Self.waitUntil { log.endedCount >= 1 })
        #expect(log.endedCount == 1)
        let endedIndex = try #require(log.events.firstIndex(of: .processEnded))
        #expect(endedIndex == log.events.count - 1)
        #expect(log.events[..<endedIndex].allSatisfy { $0 != .processEnded })

        // The next request starts a new child; its events are delivered and its
        // own end is reported once more, not before.
        let response = try await process.response(to: Self.invokeRequest(), timeout: 30)
        #expect(response == Data("ok".utf8))
        #expect(await process.processIdentifier != firstChild)
        #expect(log.events.last != .processEnded)
        #expect(log.events.filter { $0 == .event(Self.tick) }.count == 2)
        #expect(log.endedCount == 1)

        await process.shutdown()
        #expect(log.endedCount == 2)
        #expect(log.events.last == .processEnded)
    }

    @Test
    func releasingTheClientReportsProcessEnded() async throws {
        let fixture = try Self.makeEventFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let log = EventLog()
        var process: FeaturePersistentProcess? = FeaturePersistentProcess(
            executableURL: fixture.executable,
            workingDirectory: fixture.root,
            eventHandler: { log.append($0) }
        )
        _ = try await process?.response(to: Self.invokeRequest(), timeout: 30)

        process = nil

        #expect(try await Self.waitUntil { log.endedCount >= 1 })
        #expect(log.endedCount == 1)
    }

    @Test
    func aRequestThatMayNotStartTheChildNeverStartsOne() async throws {
        let fixture = try Self.makeEventFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let log = EventLog()
        let process = Self.loggedProcess(fixture, log)

        // Never started: the request fails and nothing is spawned.
        await Self.expectClosed {
            _ = try await process.response(to: Self.invokeRequest(), timeout: 30, startingProcess: false)
        }
        #expect(await process.processIdentifier == nil)
        #expect(log.events.isEmpty)

        // Running: the same request is answered by the child that is there.
        _ = try await process.response(to: Self.invokeRequest(), timeout: 30)
        let child = try #require(await process.processIdentifier)
        let answered = try await process.response(to: Self.invokeRequest(), timeout: 30, startingProcess: false)
        #expect(answered == Data("ok".utf8))
        #expect(await process.processIdentifier == child)

        // Exited: the request fails, and neither a new child nor a new event
        // appears; a request that may start one still does.
        await #expect(throws: (any Error).self) {
            _ = try await process.response(to: Self.invokeRequest("exit"), timeout: 30)
        }
        #expect(try await Self.waitUntil { log.endedCount >= 1 })
        let eventsBefore = log.events
        await Self.expectClosed {
            _ = try await process.response(to: Self.invokeRequest(), timeout: 30, startingProcess: false)
        }
        #expect(await process.processIdentifier == nil)
        #expect(log.events == eventsBefore)

        let restarted = try await process.response(to: Self.invokeRequest(), timeout: 30)
        #expect(restarted == Data("ok".utf8))
        #expect(await process.processIdentifier != child)

        await process.shutdown()
        // A closed session has nothing to answer either.
        await Self.expectClosed {
            _ = try await process.response(to: Self.invokeRequest(), timeout: 30, startingProcess: false)
        }
    }

    /// Runs `body` with a session whose child is busy with a request that it never
    /// answers, sent with `timeout`.
    private static func withBusyProcess(
        timeout: TimeInterval?,
        _ body: (FeaturePersistentProcess) async throws -> Void
    ) async throws {
        let fixture = try makeEventFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let log = EventLog()
        let process = loggedProcess(fixture, log)
        _ = try await process.response(to: invokeRequest(), timeout: 30)
        #expect(try await waitUntil { log.events.count == 3 })

        let unanswered = Task { try await process.response(to: invokeRequest("silent"), timeout: timeout) }
        #expect(try await waitUntil { log.events.count == 4 })
        try await body(process)

        await process.shutdown()
        await #expect(throws: FeaturePersistentProcessError.self) { try await unanswered.value }
    }

    /// A request without a timeout may never end, so one with a timeout does not
    /// wait longer than that behind it, and leaves its child alone.
    @Test
    func aRequestWithATimeoutDoesNotWaitForeverBehindOneWithout() async throws {
        try await Self.withBusyProcess(timeout: nil) { process in
            let child = await process.processIdentifier
            for _ in 0 ..< 2 {
                await #expect {
                    try await process.response(to: Self.invokeRequest(), timeout: 0.2)
                } throws: { error in
                    guard let error = error as? FeaturePersistentProcessError else { return false }
                    return error.kind == .timedOut && error.message.contains("busy with another request")
                }
            }
            #expect(child != nil)
            #expect(await process.processIdentifier == child)
        }
    }

    /// Behind a request that ends by itself the wait has no limit: calls of one
    /// feature made together run one after the other, however long that takes.
    @Test
    func aRequestWaitsForTheOneBeforeItLongerThanItsOwnTimeout() async throws {
        try await Self.withBusyProcess(timeout: 2) { process in
            do {
                _ = try await process.response(to: Self.invokeRequest(), timeout: 0.5)
            } catch let error as FeaturePersistentProcessError {
                // Sent at last, it can still take too long on a busy machine.
                #expect(!error.message.contains("busy with another request"))
            }
        }
    }

    // MARK: - Cancellation

    /// Expects `request` to end with the error of a cancelled caller.
    private static func expectCancelled(
        _ request: Task<Data, any Error>,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        await #expect(sourceLocation: sourceLocation) {
            try await request.value
        } throws: { error in
            guard let error = error as? FeaturePersistentProcessError else { return false }
            return error.kind == .closed && error.message == "Feature persistent request was cancelled."
        }
    }

    /// The child answers the cancelled request, with an error here: the answer is
    /// discarded and the same child serves the next request.
    @Test(arguments: [nil, 30] as [TimeInterval?])
    func cancellingARequestKeepsAChildThatAnswersIt(timeout: TimeInterval?) async throws {
        let fixture = try Self.makeEventFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let log = EventLog()
        let process = Self.loggedProcess(fixture, log)

        let request = Task { try await process.response(to: Self.invokeRequest("cancellable"), timeout: timeout) }
        #expect(try await Self.waitUntil { log.events.count == 1 })
        let child = try #require(await process.processIdentifier)
        request.cancel()
        await Self.expectCancelled(request)

        #expect(await process.processIdentifier == child)
        let next = try await process.response(to: Self.invokeRequest(), timeout: 30)
        #expect(next == Data("ok".utf8))
        #expect(await process.processIdentifier == child)
        #expect(log.endedCount == 0)
        await process.shutdown()
    }

    /// The child reads the cancellation and does not answer: it gets the whole
    /// grace, then it is closed and the next request starts another one.
    @Test(arguments: [nil, 30] as [TimeInterval?])
    func cancellingARequestClosesAChildThatIgnoresIt(timeout: TimeInterval?) async throws {
        let fixture = try Self.makeEventFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let log = EventLog()
        let process = Self.loggedProcess(fixture, log)

        let request = Task { try await process.response(to: Self.invokeRequest("silent"), timeout: timeout) }
        #expect(try await Self.waitUntil { log.events.count == 1 })
        let child = try #require(await process.processIdentifier)
        let cancelled = ContinuousClock.now
        request.cancel()
        await Self.expectCancelled(request)

        #expect(ContinuousClock.now - cancelled >= .seconds(2))
        #expect(log.events == [.event(Self.tick), .event(Self.tock), .processEnded])
        let next = try await process.response(to: Self.invokeRequest(), timeout: 30)
        #expect(next == Data("ok".utf8))
        #expect(await process.processIdentifier != child)
        await process.shutdown()
    }

    /// Closing the session does not wait for the grace of a cancelled request:
    /// the error is the one of the closed session.
    @Test
    func shutdownInterruptsTheWaitForACancelledRequest() async throws {
        let fixture = try Self.makeEventFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let log = EventLog()
        let process = Self.loggedProcess(fixture, log)

        let request = Task { try await process.response(to: Self.invokeRequest("silent")) }
        #expect(try await Self.waitUntil { log.events.count == 1 })
        request.cancel()
        // The child has read the cancellation, so the wait has begun.
        #expect(try await Self.waitUntil { log.events.count == 2 })
        await process.shutdown()

        await #expect {
            try await request.value
        } throws: { error in
            (error as? FeaturePersistentProcessError)?.message == "Feature persistent session closed."
        }
        #expect(log.endedCount == 1)
    }

    /// Cancelled before, during, or after its write, and with an input larger
    /// than a pipe holds, a request never costs the child that would answer it.
    @Test
    func aRequestCancelledAtAnyMomentKeepsTheChild() async throws {
        let fixture = try Self.makeEventFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let process = FeaturePersistentProcess(executableURL: fixture.executable, workingDirectory: fixture.root)
        _ = try await process.response(to: Self.invokeRequest(), timeout: 30)
        let child = try #require(await process.processIdentifier)

        let largeInput = Data(repeating: 0x20, count: 100_000)
        for round in 0 ..< 40 {
            let inputData = round.isMultiple(of: 8) ? largeInput : Data("{}".utf8)
            let request = Task {
                try await process.response(to: Self.invokeRequest(inputData: inputData), timeout: 30)
            }
            for _ in 0 ..< round {
                await Task.yield()
            }
            request.cancel()
            _ = await request.result
        }

        let next = try await process.response(to: Self.invokeRequest(), timeout: 30)
        #expect(next == Data("ok".utf8))
        #expect(await process.processIdentifier == child)
        await process.shutdown()
    }

    @Test
    func startupFailureIsReportedAsATransportError() async throws {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-feature-\(UUID().uuidString)")
        let session = FeaturePersistentProcess(executableURL: missing)

        await #expect(throws: (any Error).self) {
            _ = try await session.response(
                to: FeaturePersistentRequest(operation: .listTools),
                timeout: 5
            )
        }
        // Teardown after a failed start must still be idempotent.
        await session.shutdown()
        #expect(await session.processIdentifier == nil)
    }

    @Test
    func releasingClientClosesPersistentProcessWithoutExplicitShutdown() async throws {
        let fixture = try Self.makeEventFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        var process: FeaturePersistentProcess? = FeaturePersistentProcess(
            executableURL: fixture.executable,
            workingDirectory: fixture.root
        )
        let response = try await process?.response(
            to: FeaturePersistentRequest(operation: .listTools),
            timeout: 30
        )
        #expect(response == Data("ok".utf8))

        let weakProcess = WeakPersistentProcess(process)
        process = nil
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while weakProcess.value != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }

        let released = weakProcess.value == nil
        if let leakedProcess = weakProcess.value {
            await leakedProcess.shutdown()
        }
        #expect(released)
    }
}

private final class WeakPersistentProcess: @unchecked Sendable {
    weak var value: FeaturePersistentProcess?

    init(_ value: FeaturePersistentProcess?) {
        self.value = value
    }
}

/// What a `FeaturePersistentProcess` event handler saw, in order.
private final class EventLog: Sendable {
    private let storage = Mutex([FeaturePersistentProcessEvent]())

    func append(_ event: FeaturePersistentProcessEvent) {
        storage.withLock { $0.append(event) }
    }

    var events: [FeaturePersistentProcessEvent] {
        storage.withLock { $0 }
    }

    var endedCount: Int {
        events.filter { $0 == .processEnded }.count
    }
}
