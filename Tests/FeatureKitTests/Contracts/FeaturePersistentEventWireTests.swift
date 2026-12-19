//
//  FeaturePersistentEventWireTests.swift
//  ZenCODE
//
//  Wire format of the event channel a persistent (`--serve`) feature process has
//  towards its host, and the single writer that serialises every stdout line.
//

import FeatureKit
import Foundation
import Synchronization
import Testing

@Suite
struct FeaturePersistentEventWireTests {
    private static let requestID = UUID(uuidString: "A40E5E3E-883C-439A-825E-BB87C6E3A34C")!

    private struct Boom: LocalizedError {
        var errorDescription: String? { "boom" }
    }

    /// Reads a pipe to EOF on its own thread, so writers that block on a full
    /// pipe never depend on the cooperative pool to make room.
    private final class PipeCollector: Sendable {
        private let storage = Mutex(Data())
        private let finished = DispatchSemaphore(value: 0)

        init(reading handle: FileHandle) {
            let thread = Thread { [self] in
                let data = handle.readDataToEndOfFile()
                storage.withLock { $0 = data }
                finished.signal()
            }
            thread.start()
        }

        func collect() async -> Data {
            await withCheckedContinuation { continuation in
                DispatchQueue.global().async {
                    self.finished.wait()
                    continuation.resume()
                }
            }
            return storage.withLock { $0 }
        }
    }

    private static func lines(of data: Data) -> [Data] {
        var parts = data.split(separator: 0x0A, omittingEmptySubsequences: false).map { Data($0) }
        if parts.last?.isEmpty == true {
            parts.removeLast()
        }
        return parts
    }

    // MARK: - Event model

    @Test
    func everyEventGetsAFreshID() {
        let first = FeaturePersistentEvent(event: "screen.frame")
        let second = FeaturePersistentEvent(event: "screen.frame")

        #expect(first.id != second.id)
        #expect(first.attributes.isEmpty)
        #expect(first.data == nil)
    }

    @Test
    func eventLineDecodesAsALegacyResponseWithAForeignID() throws {
        let event = FeaturePersistentEvent(
            event: "screen.frame",
            attributes: ["width": "1280", "height": "800"],
            data: Data([0x01, 0x02, 0x03])
        )
        let line = try FeatureProcessProtocol.renderJSON(event)

        // What a host that predates events does with the line: decode it as a
        // response and skip it because it matches no pending request.
        let legacy = try JSONDecoder().decode(FeaturePersistentResponse.self, from: line)
        #expect(legacy.id == event.id)
        #expect(legacy.responseData == nil)
        #expect(legacy.error == nil)
        #expect(legacy.id != Self.requestID)
        let pendingID: UUID? = Self.requestID
        #expect(legacy.id != pendingID)
        let noPendingRequest: UUID? = nil
        #expect(legacy.id != noPendingRequest)
    }

    @Test
    func eventRoundTripsAndCarriesDataAsBase64() throws {
        let event = FeaturePersistentEvent(
            event: "screen.frame",
            attributes: ["mime": "image/jpeg"],
            data: Data([0x01, 0x02, 0x03])
        )
        let line = try FeatureProcessProtocol.renderJSON(event)
        let object = try #require(JSONSerialization.jsonObject(with: line) as? [String: Any])

        #expect(object["data"] as? String == "AQID")
        #expect(object["event"] as? String == "screen.frame")
        #expect(object["id"] as? String == event.id.uuidString)
        #expect((object["attributes"] as? [String: String]) == ["mime": "image/jpeg"])
        #expect(try JSONDecoder().decode(FeaturePersistentEvent.self, from: line) == event)
    }

    @Test
    func eventWithoutDataOmitsTheField() throws {
        let event = FeaturePersistentEvent(event: "screen.stopped")
        let object = try #require(
            JSONSerialization.jsonObject(with: FeatureProcessProtocol.renderJSON(event)) as? [String: Any]
        )

        #expect(object["data"] == nil)
    }

    @Test
    func absentAttributesDecodeToAnEmptyDictionary() throws {
        let wire = #"{"id":"11111111-1111-1111-1111-111111111111","event":"screen.stopped"}"#
        let event = try JSONDecoder().decode(FeaturePersistentEvent.self, from: Data(wire.utf8))

        #expect(event.attributes == [:])
        #expect(event.data == nil)
        #expect(event.event == "screen.stopped")
    }

    @Test
    func aResponseIsNotAnEvent() {
        let wire = #"{"id":"11111111-1111-1111-1111-111111111111","responseData":"b2s="}"#

        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(FeaturePersistentEvent.self, from: Data(wire.utf8))
        }
    }

    // MARK: - Emitting

    @Test
    func emitOutsideServeReturnsFalseAndWritesNothing() {
        // No test in this process runs `FeaturePersistentService.run`, so the
        // process-wide writer is closed here.
        #expect(FeaturePersistentService.emit(FeaturePersistentEvent(event: "screen.frame")) == false)
    }

    @Test
    func closedWriterRefusesEventsAndLines() async throws {
        let pipe = Pipe()
        let output = FeaturePersistentOutput(descriptor: pipe.fileHandleForWriting.fileDescriptor)
        let collector = PipeCollector(reading: pipe.fileHandleForReading)

        #expect(!output.isOpen)
        #expect(FeaturePersistentService.emit(FeaturePersistentEvent(event: "before.open"), to: output) == false)
        output.open()
        #expect(FeaturePersistentService.emit(FeaturePersistentEvent(event: "while.open"), to: output))
        output.close()
        #expect(output.writeLine(Data("{}".utf8)) == false)
        #expect(FeaturePersistentService.emit(FeaturePersistentEvent(event: "after.close"), to: output) == false)

        try pipe.fileHandleForWriting.close()
        let lines = Self.lines(of: await collector.collect())
        #expect(lines.count == 1)
        let only = try JSONDecoder().decode(FeaturePersistentEvent.self, from: try #require(lines.first))
        #expect(only.event == "while.open")
    }

    @Test
    func emitRefusesALineLargerThanTheHostFrameLimit() async throws {
        let pipe = Pipe()
        let output = FeaturePersistentOutput(descriptor: pipe.fileHandleForWriting.fileDescriptor, isOpen: true)
        let collector = PipeCollector(reading: pipe.fileHandleForReading)

        // 25 MiB of payload is ~33 MiB once base64-encoded, above the 32 MiB limit.
        let oversized = FeaturePersistentEvent(event: "screen.frame", data: Data(count: 25 * 1024 * 1024))
        #expect(FeaturePersistentService.emit(oversized, to: output) == false)
        #expect(output.isOpen)

        try pipe.fileHandleForWriting.close()
        #expect(await collector.collect().isEmpty)
    }

    // MARK: - Single writer

    @Test
    func concurrentWritersProduceOnlyWholeLines() async throws {
        let writers = 8
        let linesPerWriter = 6
        // Far above PIPE_BUF and the pipe capacity: without the lock these writes
        // would be split and interleaved.
        let payloadBytes = 128 * 1024

        let pipe = Pipe()
        let output = FeaturePersistentOutput(descriptor: pipe.fileHandleForWriting.fileDescriptor, isOpen: true)
        let collector = PipeCollector(reading: pipe.fileHandleForReading)

        let sent = Mutex([UUID: Int]())
        let failures = Mutex(0)
        let group = DispatchGroup()
        for writer in 0 ..< writers {
            group.enter()
            let thread = Thread {
                defer { group.leave() }
                for sequence in 0 ..< linesPerWriter {
                    let event = FeaturePersistentEvent(
                        event: "writer.\(writer)",
                        attributes: ["sequence": "\(sequence)"],
                        data: Data(repeating: UInt8(writer + 1), count: payloadBytes)
                    )
                    sent.withLock { $0[event.id] = writer }
                    if !FeaturePersistentService.emit(event, to: output) {
                        failures.withLock { $0 += 1 }
                    }
                }
            }
            thread.start()
        }
        await withCheckedContinuation { continuation in
            group.notify(queue: .global()) { continuation.resume() }
        }
        try pipe.fileHandleForWriting.close()

        let lines = Self.lines(of: await collector.collect())
        #expect(failures.withLock { $0 } == 0)
        #expect(lines.count == writers * linesPerWriter)

        let expected = sent.withLock { $0 }
        var seen = Set<UUID>()
        var lastSequence = [Int: Int]()
        for line in lines {
            let event = try JSONDecoder().decode(FeaturePersistentEvent.self, from: line)
            let writer = try #require(expected[event.id])
            let data = try #require(event.data)
            #expect(event.event == "writer.\(writer)")
            #expect(data.count == payloadBytes)
            #expect(data.allSatisfy { $0 == UInt8(writer + 1) })
            #expect(seen.insert(event.id).inserted)
            // One writer's own lines keep their order.
            let sequence = try #require(Int(event.attributes["sequence"] ?? ""))
            #expect(sequence == (lastSequence[writer].map { $0 + 1 } ?? 0))
            lastSequence[writer] = sequence
        }
        #expect(seen.count == writers * linesPerWriter)
    }

    // MARK: - Responses go through the same writer

    @Test
    func responsesAndShutdownAcknowledgementKeepTheirLineFormat() async throws {
        let pipe = Pipe()
        let output = FeaturePersistentOutput(descriptor: pipe.fileHandleForWriting.fileDescriptor, isOpen: true)
        let collector = PipeCollector(reading: pipe.fileHandleForReading)
        let shutdownRan = Mutex(false)

        let invoke = try FeatureProcessProtocol.renderJSON(
            FeaturePersistentRequest(id: Self.requestID, operation: .invoke, toolName: "sample.run")
        )
        let failing = try FeatureProcessProtocol.renderJSON(
            FeaturePersistentRequest(id: Self.requestID, operation: .invoke, toolName: "sample.fail")
        )
        let shutdownFrame = try FeatureProcessProtocol.renderJSON(
            FeaturePersistentRequest(id: Self.requestID, operation: .shutdown)
        )
        let handler: @Sendable (FeaturePersistentRequest) async throws -> Data = { request in
            if request.toolName == "sample.fail" {
                throw Boom()
            }
            return Data("ok".utf8)
        }
        let shutdown: @Sendable () async -> Void = {
            shutdownRan.withLock { $0 = true }
        }

        await FeaturePersistentService.handle(frame: invoke, output: output, handler: handler, shutdown: shutdown)
        await FeaturePersistentService.handle(frame: failing, output: output, handler: handler, shutdown: shutdown)
        #expect(!shutdownRan.withLock { $0 })
        await FeaturePersistentService.handle(frame: shutdownFrame, output: output, handler: handler, shutdown: shutdown)
        #expect(shutdownRan.withLock { $0 })
        // Garbage is ignored without writing anything.
        await FeaturePersistentService.handle(frame: Data("not json".utf8), output: output, handler: handler, shutdown: shutdown)

        try pipe.fileHandleForWriting.close()
        let text = String(decoding: await collector.collect(), as: UTF8.self)
        #expect(
            text == """
            {"id":"A40E5E3E-883C-439A-825E-BB87C6E3A34C","responseData":"b2s="}
            {"error":"boom","id":"A40E5E3E-883C-439A-825E-BB87C6E3A34C"}
            {"id":"A40E5E3E-883C-439A-825E-BB87C6E3A34C","responseData":""}

            """
        )
    }

    @Test
    func eventsEmittedWhileARequestRunsStayWholeLinesBeforeItsResponse() async throws {
        let pipe = Pipe()
        let output = FeaturePersistentOutput(descriptor: pipe.fileHandleForWriting.fileDescriptor, isOpen: true)
        let collector = PipeCollector(reading: pipe.fileHandleForReading)
        let event = FeaturePersistentEvent(event: "screen.frame", data: Data([0x09]))

        let invoke = try FeatureProcessProtocol.renderJSON(
            FeaturePersistentRequest(id: Self.requestID, operation: .invoke, toolName: "sample.run")
        )
        await FeaturePersistentService.handle(
            frame: invoke,
            output: output,
            handler: { _ in
                _ = FeaturePersistentService.emit(event, to: output)
                return Data("ok".utf8)
            },
            shutdown: {}
        )

        try pipe.fileHandleForWriting.close()
        let lines = Self.lines(of: await collector.collect())
        #expect(lines.count == 2)
        #expect(try JSONDecoder().decode(FeaturePersistentEvent.self, from: lines[0]) == event)
        let response = try JSONDecoder().decode(FeaturePersistentResponse.self, from: lines[1])
        #expect(response.id == Self.requestID)
        #expect(response.responseData == Data("ok".utf8))
    }
}
