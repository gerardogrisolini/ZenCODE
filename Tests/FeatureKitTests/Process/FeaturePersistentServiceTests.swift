//
//  FeaturePersistentServiceTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  How the service of a persistent feature process schedules the requests it
//  reads: one at a time, while it keeps reading for cancellations and EOF.
//

import FeatureKit
import Foundation
import Synchronization
import Testing

@Suite(.timeLimit(.minutes(1)))
struct FeaturePersistentServiceTests {
    @Test
    func aCancelFrameCancelsTheRunningRequestWhichStillAnswers() async throws {
        let service = ServedPipe { request, log in
            log.append("start \(request.toolName ?? "")")
            if request.toolName == "endless" {
                try await Task.sleep(for: .seconds(3_600))
            }
            return Data("ok".utf8)
        }
        let endless = FeaturePersistentRequest(operation: .invoke, toolName: "endless")
        let next = FeaturePersistentRequest(operation: .invoke, toolName: "next")

        try service.send(endless)
        #expect(try await service.waitUntil { service.log.entries == ["start endless"] })
        try service.cancel(endless.id)
        try service.send(next)
        #expect(try await service.waitUntil { service.responses.count == 2 })

        let responses = service.responses
        #expect(responses.map(\.id) == [endless.id, next.id])
        #expect(responses.first?.responseData == nil)
        #expect(responses.first?.error?.isEmpty == false)
        #expect(responses.last?.responseData == Data("ok".utf8))
        await service.finish()
        #expect(service.log.entries == ["start endless", "start next", "shutdown"])
    }

    @Test
    func aCancelFrameForAQueuedRequestAnswersItWithoutRunningIt() async throws {
        let gate = Gate()
        let service = ServedPipe { request, log in
            log.append("start \(request.toolName ?? "")")
            if request.toolName == "first" {
                await gate.wait()
            }
            log.append("end \(request.toolName ?? "")")
            return Data("ok".utf8)
        }
        let first = FeaturePersistentRequest(operation: .invoke, toolName: "first")
        let second = FeaturePersistentRequest(operation: .invoke, toolName: "second")
        let third = FeaturePersistentRequest(operation: .invoke, toolName: "third")

        for request in [first, second, third] {
            try service.send(request)
        }
        try service.cancel(second.id)
        // It is answered while the first one still runs.
        #expect(try await service.waitUntil { service.responses.count == 1 })
        #expect(service.responses.first?.id == second.id)
        #expect(service.responses.first?.error?.isEmpty == false)

        gate.open()
        #expect(try await service.waitUntil { service.responses.count == 3 })
        #expect(service.responses.map(\.id) == [second.id, first.id, third.id])
        await service.finish()
        #expect(service.log.entries == ["start first", "end first", "start third", "end third", "shutdown"])
    }

    /// Neither a cancellation without a request to cancel, nor an operation this
    /// service does not know, changes or writes anything: a feature that predates
    /// `cancel` skips it in the same way.
    @Test
    func framesWithNothingToDoAreSkippedInSilence() async throws {
        let service = ServedPipe { _, _ in Data("ok".utf8) }
        let first = FeaturePersistentRequest(operation: .listTools)
        let second = FeaturePersistentRequest(operation: .listTools)

        try service.cancel(UUID())
        try service.send(first)
        #expect(try await service.waitUntil { service.responses.count == 1 })
        try service.cancel(first.id)
        try service.send(line: #"{"id":"\#(UUID().uuidString)","operation":"unknownOperation"}"#)
        try service.send(second)
        #expect(try await service.waitUntil { service.responses.count == 2 })

        await service.finish()
        #expect(service.responses.map(\.id) == [first.id, second.id])
        #expect(service.responses.allSatisfy { $0.responseData == Data("ok".utf8) })
    }

    @Test
    func endOfInputCancelsTheRunningRequestBeforeTheShutdown() async throws {
        let service = ServedPipe { _, log in
            log.append("start")
            do {
                try await Task.sleep(for: .seconds(3_600))
            } catch {
                log.append("cancelled")
                throw error
            }
            return Data()
        }
        try service.send(FeaturePersistentRequest(operation: .listTools))
        #expect(try await service.waitUntil { service.log.entries == ["start"] })

        await service.finish()
        #expect(service.log.entries == ["start", "cancelled", "shutdown"])
    }

    /// The host died while the feature waits for something that ignores the
    /// cancellation: the service must end anyway.
    @Test
    func endOfInputDoesNotWaitForARequestThatIgnoresTheCancellation() async throws {
        let gate = Gate()
        let service = ServedPipe { _, log in
            log.append("start")
            await gate.wait()
            log.append("end")
            return Data()
        }
        try service.send(FeaturePersistentRequest(operation: .listTools))
        try service.send(FeaturePersistentRequest(operation: .listTools))
        #expect(try await service.waitUntil { service.log.entries == ["start"] })

        await service.finish()
        // The queued request never starts.
        #expect(service.log.entries == ["start", "shutdown"])
        gate.open()
    }

    @Test
    func aShutdownFrameIsAcknowledgedAfterTheRequestsBeforeIt() async throws {
        let gate = Gate()
        let service = ServedPipe { _, log in
            log.append("start")
            await gate.wait()
            return Data("ok".utf8)
        }
        let request = FeaturePersistentRequest(operation: .listTools)
        let shutdown = FeaturePersistentRequest(operation: .shutdown)
        try service.send(request)
        try service.send(shutdown)
        #expect(try await service.waitUntil { service.log.entries == ["start"] })
        gate.open()

        // It ends by itself: the input is still open.
        await service.ended()
        #expect(try await service.waitUntil { service.responses.count == 2 })
        #expect(service.responses.map(\.id) == [request.id, shutdown.id])
        #expect(service.log.entries == ["start", "shutdown"])
    }
}

/// A `FeaturePersistentService` that serves a pipe, with what it did and wrote.
private final class ServedPipe: Sendable {
    typealias Handler = @Sendable (FeaturePersistentRequest, Log) async throws -> Data

    let log = Log()
    private let input = Pipe()
    private let outputPipe = Pipe()
    private let written = Mutex(Data())
    private let service: Task<Void, Never>

    init(handler: @escaping Handler) {
        let descriptor = input.fileHandleForReading.fileDescriptor
        let output = FeaturePersistentOutput(
            descriptor: outputPipe.fileHandleForWriting.fileDescriptor,
            isOpen: true
        )
        service = Task { [log] in
            await FeaturePersistentService.serve(
                input: descriptor,
                output: output,
                handler: { try await handler($0, log) },
                shutdown: { log.append("shutdown") }
            )
            // As `run` does: a handler left behind writes nothing.
            output.close()
        }
        Thread { [weak self, handle = outputPipe.fileHandleForReading] in
            while true {
                let chunk = handle.availableData
                guard !chunk.isEmpty, let self else {
                    return
                }
                self.written.withLock { $0.append(chunk) }
            }
        }.start()
    }

    deinit {
        try? outputPipe.fileHandleForWriting.close()
    }

    func send(_ request: FeaturePersistentRequest) throws {
        try send(line: String(decoding: FeatureProcessProtocol.renderJSON(request), as: UTF8.self))
    }

    func send(line: String) throws {
        try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
    }

    func cancel(_ id: UUID) throws {
        try send(FeaturePersistentRequest(id: id, operation: .cancel))
    }

    /// Closes the input, as a host that is gone, and waits for the service.
    func finish() async {
        try? input.fileHandleForWriting.close()
        await ended()
    }

    func ended() async {
        await service.value
    }

    var responses: [FeaturePersistentResponse] {
        written.withLock { $0 }.split(separator: 0x0A).compactMap {
            try? JSONDecoder().decode(FeaturePersistentResponse.self, from: Data($0))
        }
    }

    /// Polls until `condition` holds; a timeout only bounds a failure.
    func waitUntil(_ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while !condition() {
            guard ContinuousClock.now < deadline else {
                return false
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        return true
    }
}

/// What the handler and the shutdown closure did, in order.
private final class Log: Sendable {
    private let storage = Mutex([String]())

    var entries: [String] {
        storage.withLock { $0 }
    }

    func append(_ entry: String) {
        storage.withLock { $0.append(entry) }
    }
}

/// Holds a handler, deaf to its cancellation, until the test opens it.
private final class Gate: Sendable {
    private struct State {
        var isOpen = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    func wait() async {
        await withCheckedContinuation { continuation in
            let isOpen = state.withLock { state in
                if !state.isOpen {
                    state.waiters.append(continuation)
                }
                return state.isOpen
            }
            if isOpen {
                continuation.resume()
            }
        }
    }

    func open() {
        let waiters = state.withLock { state in
            state.isOpen = true
            defer { state.waiters.removeAll() }
            return state.waiters
        }
        for waiter in waiters {
            waiter.resume()
        }
    }
}
