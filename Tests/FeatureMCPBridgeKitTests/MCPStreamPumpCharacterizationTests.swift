//
//  MCPStreamPumpCharacterizationTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

@testable import FeatureMCPBridgeKit
import Foundation
import Synchronization
import Testing

#if os(macOS)
import Darwin

@Suite
struct MCPStreamPumpCharacterizationTests {



    /// Counts typed-handler invocations so routing tests can assert which
    /// handler fired without depending on timing.
    private final class HandlerRecorder: Sendable {
        private final class Counts: @unchecked Sendable {
            let lock = NSLock()
            var chunks = 0
            var endOfFile = 0
            var readFailures = 0
        }

        private let counts = Counts()

        func recordChunk() {
            counts.lock.lock(); defer { counts.lock.unlock() }
            counts.chunks += 1
        }

        func recordEndOfFile() {
            counts.lock.lock(); defer { counts.lock.unlock() }
            counts.endOfFile += 1
        }

        func recordReadFailure() {
            counts.lock.lock(); defer { counts.lock.unlock() }
            counts.readFailures += 1
        }

        var chunkCount: Int {
            counts.lock.lock(); defer { counts.lock.unlock() }
            return counts.chunks
        }

        var endOfFileCount: Int {
            counts.lock.lock(); defer { counts.lock.unlock() }
            return counts.endOfFile
        }

        var readFailureCount: Int {
            counts.lock.lock(); defer { counts.lock.unlock() }
            return counts.readFailures
        }
    }


    @Test
    func drainRoutesReadFailureToOnlyTheFailureHandlerOnce() async {
        let recorder = HandlerRecorder()

        let termination = await MCPStreamPump.drain(
            fileDescriptor: -1,
            handlers: MCPStreamPumpHandlers(
                onChunk: { _ in recorder.recordChunk() },
                onEndOfFile: { recorder.recordEndOfFile() },
                onReadFailure: { _ in recorder.recordReadFailure() }
            )
        )

        #expect(termination == .failure(.EBADF))
        #expect(recorder.chunkCount == 0)
        #expect(recorder.endOfFileCount == 0)
        #expect(recorder.readFailureCount == 1)
    }



}
#endif
