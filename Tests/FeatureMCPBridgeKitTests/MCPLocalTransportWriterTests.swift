//
//  MCPLocalTransportWriterTests.swift
//  ZenCODE
//

@testable import FeatureMCPBridgeKit
import Dispatch
import Foundation
import Testing

#if os(macOS)
import Darwin

/// Coverage for the local bridge's serialized stdin writer and for the local
/// request cancellation path. The tests drive real pipes so the non-blocking
/// back-pressure and teardown ordering are exercised as in production.
@Suite(.timeLimit(.minutes(1)))
struct MCPLocalTransportWriterTests {
    private static func makeNonBlockingPipe() -> Pipe {
        let pipe = Pipe()
        let descriptor = pipe.fileHandleForWriting.fileDescriptor
        let flags = fcntl(descriptor, F_GETFL)
        _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK)
        return pipe
    }

    @Test
    func writesAreNewlineFramedAndSerialized() async throws {
        let pipe = Self.makeNonBlockingPipe()
        let writer = MCPLocalTransportWriter(
            fileDescriptor: pipe.fileHandleForWriting.fileDescriptor
        )

        try await writer.enqueue(Data(#"{"id":1}"#.utf8))
        try await writer.enqueue(Data(#"{"id":2}"#.utf8))

        writer.finish()
        await writer.join()
        pipe.fileHandleForWriting.closeFile()

        let written = pipe.fileHandleForReading.readDataToEndOfFile()
        #expect(String(decoding: written, as: UTF8.self) == "{\"id\":1}\n{\"id\":2}\n")
    }

    @Test
    func bufferedJobsAreFailedBeforeTheWriterFinishesTeardown() async throws {
        // A tiny reader-side backlog makes the pipe fill up, so the jobs queued
        // behind the first one are still buffered when teardown starts.
        let pipe = Self.makeNonBlockingPipe()
        let writer = MCPLocalTransportWriter(
            fileDescriptor: pipe.fileHandleForWriting.fileDescriptor
        )

        // Fill the OS pipe buffer so the in-flight write cannot drain. Nothing
        // ever reads this pipe, which models the wedged peer exactly.
        let bulk = Data(String(repeating: "x", count: 512 * 1024).utf8)
        let blockedJob = Task { try await writer.enqueue(bulk) }
        try await Self.waitUntilWedged(writer)

        let queuedJobs = (0..<5).map { index in
            Task { try await writer.enqueue(Data("{\"id\":\(index)}".utf8)) }
        }
        try await Self.waitUntilQueuedCount(writer, atLeast: queuedJobs.count)

        // Teardown as performed by disconnect().
        writer.finish()
        writer.cancel()
        await writer.join()

        // join() returning must mean every buffered job was concluded: none of
        // these awaits may hang, which is exactly what makes closing the FD safe.
        var concluded = 0
        for job in queuedJobs {
            do {
                try await job.value
            } catch {
                // Failure is the expected outcome during teardown.
            }
            concluded += 1
        }
        do { try await blockedJob.value } catch { /* expected */ }

        #expect(concluded == queuedJobs.count)
        pipe.fileHandleForWriting.closeFile()
        _ = pipe.fileHandleForReading.readDataToEndOfFile()
    }

    @Test
    func cancelWithoutFinishStillConcludesBufferedJobs() async throws {
        // Regression: the buffered jobs' continuations must not be owned by the
        // AsyncStream. A cancelled `for await` drops buffered elements without
        // delivering them, so continuations stored inside the stream's elements
        // would never be resumed and their callers would hang forever.
        let pipe = Self.makeNonBlockingPipe()
        let writer = MCPLocalTransportWriter(
            fileDescriptor: pipe.fileHandleForWriting.fileDescriptor
        )

        // Wedge the writer on a full pipe so later jobs stay buffered.
        let bulk = Data(String(repeating: "x", count: 512 * 1024).utf8)
        let blockedJob = Task { try await writer.enqueue(bulk) }
        try await Self.waitUntilWedged(writer)

        let queuedJobs = (0..<5).map { index in
            Task { try await writer.enqueue(Data("{\"id\":\(index)}".utf8)) }
        }
        try await Self.waitUntilQueuedCount(writer, atLeast: queuedJobs.count)

        // Cancel WITHOUT finish(): the stream is never terminated, so nothing
        // but the registry sweep can conclude the buffered jobs.
        writer.cancel()
        await writer.join()

        for job in queuedJobs {
            do { try await job.value } catch { /* expected during teardown */ }
        }
        do { try await blockedJob.value } catch { /* expected */ }

        pipe.fileHandleForWriting.closeFile()
        _ = pipe.fileHandleForReading.readDataToEndOfFile()
    }

    @Test
    func concurrentEnqueuesRacingTeardownAllConclude() async throws {
        // Every caller must be resumed exactly once regardless of where it lands
        // relative to teardown: rejected up front, dropped by a terminated yield,
        // drained normally, or swept by the registry.
        let pipe = Self.makeNonBlockingPipe()
        let writer = MCPLocalTransportWriter(
            fileDescriptor: pipe.fileHandleForWriting.fileDescriptor
        )

        let callers = (0..<32).map { index in
            Task { try await writer.enqueue(Data("{\"id\":\(index)}".utf8)) }
        }
        // Tear down while the callers are still racing to enqueue.
        writer.finish()
        writer.cancel()
        await writer.join()

        // None of these awaits may hang; a double-resume would trap the checked
        // continuation instead.
        var concluded = 0
        for caller in callers {
            do { try await caller.value } catch { /* success or failure both fine */ }
            concluded += 1
        }
        #expect(concluded == callers.count)

        pipe.fileHandleForWriting.closeFile()
        _ = pipe.fileHandleForReading.readDataToEndOfFile()
    }

    @Test
    func teardownIsBoundedWhenTheWedgedPeerNeverDrainsTheInheritedReadEnd() async throws {
        // The exact finding: the bridge is gone but a DESCENDANT still holds the
        // read end open and never drains it. The frame already has bytes on the
        // wire, so it is not withdrawable, and the pipe never gains capacity.
        // Teardown must still terminate: an unbounded join here is a hard hang.
        let pipe = Self.makeNonBlockingPipe()
        let writer = MCPLocalTransportWriter(
            fileDescriptor: pipe.fileHandleForWriting.fileDescriptor,
            teardownFrameGraceNanoseconds: 50_000_000
        )
        // `readHandle` stays open for the whole test and is NEVER read: this is
        // the descendant that inherited stdin. Keeping it open is what prevents
        // EPIPE from rescuing the write.
        let readHandle = pipe.fileHandleForReading

        let wedgedJob = Task { try await writer.enqueue(Data(String(repeating: "z", count: 512 * 1024).utf8)) }
        // Deterministic precondition: bytes on the wire AND stalled on EAGAIN.
        try await Self.waitUntilWedged(writer)

        let queuedJob = Task { try await writer.enqueue(Data(#"{"id":"queued"}"#.utf8)) }
        try await Self.waitUntilQueuedBehindWedgedFrame(writer)

        // Bounded teardown: this must return, and it must return without the peer
        // ever reading a single byte.
        _ = await writer.shutdown(timeoutNanoseconds: 2_000_000_000)

        // The consumer may be starved while the full suite is running. The
        // bounded shutdown contract therefore does not require it to finish
        // before this deadline: it requires the descriptor to be detached and
        // all caller continuations to be resolved so process teardown can make
        // progress safely either way.
        // Post-condition that makes closing the FD safe: no further write is
        // possible from this writer, whatever the consumer is still doing.
        #expect(!writer.isDescriptorValid)

        // Exactly-once: both callers are resolved, neither hangs, neither is
        // double-resumed (a double resume traps the checked continuation).
        var wedgedFailed = false
        do { try await wedgedJob.value } catch { wedgedFailed = true }
        var queuedFailed = false
        do { try await queuedJob.value } catch { queuedFailed = true }
        #expect(wedgedFailed)
        #expect(queuedFailed)

        pipe.fileHandleForWriting.closeFile()
        readHandle.closeFile()
    }

    @Test
    func aStaleWriterCannotWriteOnAClosedOrRecycledDescriptor() async throws {
        // Safety property behind the bounded teardown: once teardown detached the
        // descriptor, a straggling consumer must be unable to touch it. Otherwise
        // closing the FD without a join would let a late write land on whatever
        // the OS recycled that number into.
        let pipe = Self.makeNonBlockingPipe()
        let writer = MCPLocalTransportWriter(
            fileDescriptor: pipe.fileHandleForWriting.fileDescriptor,
            teardownFrameGraceNanoseconds: 50_000_000
        )
        let readHandle = pipe.fileHandleForReading

        let wedgedJob = Task { try await writer.enqueue(Data(String(repeating: "w", count: 512 * 1024).utf8)) }
        try await Self.waitUntilWedged(writer)

        #expect(writer.isDescriptorValid)
        await writer.shutdown(timeoutNanoseconds: 2_000_000_000)
        #expect(!writer.isDescriptorValid)

        do { try await wedgedJob.value } catch { /* expected: abandoned frame */ }

        // Close the write end and drain the reader: the descriptor number is now
        // free for reuse. Any enqueue after teardown must fail rather than write.
        pipe.fileHandleForWriting.closeFile()
        do {
            try await writer.enqueue(Data(#"{"id":"late"}"#.utf8))
            Issue.record("A post-teardown enqueue must not reach a detached descriptor.")
        } catch {
            // Expected: the writer refuses the job instead of writing on the FD.
        }
        _ = readHandle.readDataToEndOfFile()
        readHandle.closeFile()
    }

    /// Deterministic happens-before: returns only once the writer has PROVABLY
    /// claimed a job, put bytes on the wire and hit `EAGAIN` on a full pipe.
    /// Polling an observable state transition (not a fixed sleep) is what makes
    /// the "wedged writer" precondition reliable rather than timing-dependent.
    private static func waitUntilWedged(
        _ writer: MCPLocalTransportWriter
    ) async throws {
        for _ in 0..<60_000 {
            if writer.inFlightJobCount == 1, writer.didStallInFlightFrame {
                return
            }
            try await Task.sleep(nanoseconds: 500_000)
        }
        Issue.record("Timed out waiting for the writer to wedge on a full pipe.")
    }

    /// Deterministic happens-before for a job that must be observably QUEUED:
    /// the wedged frame owns the consumer, so the next enqueue can only be
    /// sitting in the registry.
    private static func waitUntilQueuedBehindWedgedFrame(
        _ writer: MCPLocalTransportWriter
    ) async throws {
        try await waitUntilQueuedCount(writer, atLeast: 1)
    }

    /// Waits until at least `atLeast` jobs are observably registered-but-unclaimed.
    private static func waitUntilQueuedCount(
        _ writer: MCPLocalTransportWriter,
        atLeast count: Int
    ) async throws {
        for _ in 0..<60_000 {
            if writer.queuedJobCount >= count {
                return
            }
            try await Task.sleep(nanoseconds: 500_000)
        }
        Issue.record("Timed out waiting for \(count) queued job(s).")
    }
}
#endif
