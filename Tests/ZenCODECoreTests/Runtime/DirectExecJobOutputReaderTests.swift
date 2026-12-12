//
//  DirectExecJobOutputReaderTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Regression tests for the background job output reader: a pipe that reached
//  EOF must stop invoking the readability handler (it used to spin at 100% CPU
//  for the whole life of a job that redirects or closes stdout and stderr).
//  They never measure CPU time, which is meaningless while suites run in
//  parallel: they count the callbacks the reader receives instead.
//

#if os(macOS) || os(Linux)
import Foundation
import Testing
@testable import ZenCODERuntime

@Suite
struct DirectExecJobOutputReaderTests {
    /// Extra callbacks tolerated after the reader settled. A busy loop delivers
    /// thousands per second, a correct reader none.
    private static let allowedExtraCallbacks = 2
    private static let jobID = "job-1"

    // MARK: - Reader on a raw pipe

    @Test
    func stopsWakingUpOnceThePipeReachesEndOfFile() async throws {
        let pipe = Pipe()
        let transcript = DirectExecJobTranscript(maxRetainedBytes: 1_000_000)
        let reader = DirectExecJobOutputReader(
            handle: pipe.fileHandleForReading,
            transcript: transcript
        )
        reader.start()
        defer {
            reader.finish()
            reader.close()
        }

        try pipe.fileHandleForWriting.write(contentsOf: Data("hello\n".utf8))
        try pipe.fileHandleForWriting.close()

        #expect(await Self.waitFor { reader.diagnostics.hasReachedEndOfFile })
        #expect(transcript.read(from: 0).text == "hello\n")

        let settled = reader.diagnostics.callbackCount
        try await Task.sleep(for: .milliseconds(300))
        let later = reader.diagnostics.callbackCount
        #expect(
            later - settled <= Self.allowedExtraCallbacks,
            "the reader kept being called after EOF: \(settled) -> \(later) callbacks"
        )

        // An early EOF must not make finish() lose, duplicate, or trap.
        reader.finish()
        reader.finish()
        #expect(transcript.read(from: 0).text == "hello\n")
        #expect(reader.diagnostics.hasReachedEndOfFile)
    }

    @Test
    func keepsListeningWhileTheWriteEndIsOpenAndIdle() async throws {
        let pipe = Pipe()
        let transcript = DirectExecJobTranscript(maxRetainedBytes: 1_000_000)
        let reader = DirectExecJobOutputReader(
            handle: pipe.fileHandleForReading,
            transcript: transcript
        )
        reader.start()
        defer {
            reader.finish()
            reader.close()
        }

        try pipe.fileHandleForWriting.write(contentsOf: Data("a".utf8))
        #expect(await Self.waitFor { transcript.read(from: 0).text == "a" })
        // read() answered EAGAIN: the handler must stay installed, with no EOF.
        #expect(!reader.diagnostics.hasReachedEndOfFile)

        // An idle pipe with a live writer must not wake the reader either.
        let settled = reader.diagnostics.callbackCount
        try await Task.sleep(for: .milliseconds(200))
        let later = reader.diagnostics.callbackCount
        #expect(later - settled <= Self.allowedExtraCallbacks)

        // Data written after the pause is still delivered.
        try pipe.fileHandleForWriting.write(contentsOf: Data("b".utf8))
        #expect(await Self.waitFor { transcript.read(from: 0).text == "ab" })
        #expect(!reader.diagnostics.hasReachedEndOfFile)

        try pipe.fileHandleForWriting.close()
        #expect(await Self.waitFor { reader.diagnostics.hasReachedEndOfFile })
        #expect(transcript.read(from: 0).text == "ab")
    }

    @Test
    func finishDrainsWithoutWaitingWhenADescendantKeepsThePipeOpen() throws {
        let pipe = Pipe()
        let transcript = DirectExecJobTranscript(maxRetainedBytes: 1_000_000)
        let reader = DirectExecJobOutputReader(
            handle: pipe.fileHandleForReading,
            transcript: transcript
        )
        reader.start()
        defer { reader.close() }

        // The write end stays open, like a daemon that outlived the shell.
        try pipe.fileHandleForWriting.write(contentsOf: Data("tail\n".utf8))
        reader.finish()

        #expect(transcript.read(from: 0).text == "tail\n")
        #expect(!reader.diagnostics.hasReachedEndOfFile)
        try pipe.fileHandleForWriting.close()
    }

    @Test
    func transcriptReceivesExactlyTheBytesWrittenAcrossManyChunks() async throws {
        let pipe = Pipe()
        let transcript = DirectExecJobTranscript(maxRetainedBytes: 1_000_000)
        let reader = DirectExecJobOutputReader(
            handle: pipe.fileHandleForReading,
            transcript: transcript
        )
        reader.start()
        defer {
            reader.finish()
            reader.close()
        }

        // Well over three 64 KiB read chunks, split at arbitrary byte offsets.
        let expected = (0 ..< 20_000).map { "line-\($0)\n" }.joined()
        try pipe.fileHandleForWriting.write(contentsOf: Data(expected.utf8))
        try pipe.fileHandleForWriting.close()

        #expect(await Self.waitFor { reader.diagnostics.hasReachedEndOfFile })
        let snapshot = transcript.read(from: 0)
        #expect(snapshot.text == expected)
        #expect(snapshot.nextOffset == expected.utf8.count)
        #expect(!snapshot.outputWasDropped)
    }

    // MARK: - Background jobs through the runtime

    @Test
    func jobThatClosesItsOutputStaysRunningWithoutWakingTheReaders() async throws {
        let workspace = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let runtime = DirectExecJobRuntime(terminationGracePeriod: .seconds(1))
        // The long sleep is stopped by kill; the timeout is only a safety net.
        _ = try await runtime.startBackgroundJob(
            command: "printf 'before\\n'; exec >/dev/null 2>&1; sleep 30",
            shellPath: "/bin/sh",
            workingDirectory: workspace,
            environment: Self.environment(home: workspace),
            timeout: 30
        )

        #expect(await Self.waitFor { await Self.pollText(runtime).contains("before") })
        let running = await Self.pollText(runtime)
        #expect(running.contains("job \(Self.jobID): running"))

        // Both pipes lost their last writer at the exec: the readers must see
        // the EOF and go quiet while the job is still alive.
        #expect(await Self.waitFor { await Self.allReadersReachedEndOfFile(runtime) })
        let settled = try #require(await runtime.outputReaderDiagnostics(jobID: Self.jobID))
        try await Task.sleep(for: .milliseconds(300))
        let later = try #require(await runtime.outputReaderDiagnostics(jobID: Self.jobID))
        #expect(settled.count == 2)
        #expect(later.count == settled.count)
        for (before, after) in zip(settled, later) {
            #expect(
                after.callbackCount - before.callbackCount <= Self.allowedExtraCallbacks,
                "a reader kept being called after EOF: \(before.callbackCount) -> \(after.callbackCount)"
            )
        }
        let stillRunning = await Self.pollText(runtime)
        #expect(stillRunning.contains("job \(Self.jobID): running"))
        #expect(stillRunning.contains("before"))

        _ = try await runtime.kill(jobID: Self.jobID)
        #expect(await Self.waitFor { await Self.pollText(runtime).contains("job \(Self.jobID): killed") })
        let killed = await Self.pollText(runtime)
        #expect(killed.contains("requested by user"))
        #expect(killed.contains("before"))
        await runtime.shutdown()
    }

    @Test
    func jobThatClosesItsOutputReportsExitedWhenItFinishesOnItsOwn() async throws {
        let workspace = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let runtime = DirectExecJobRuntime(terminationGracePeriod: .seconds(1))
        _ = try await runtime.startBackgroundJob(
            command: "printf 'before\\n'; exec >/dev/null 2>&1; sleep 1",
            shellPath: "/bin/sh",
            workingDirectory: workspace,
            environment: Self.environment(home: workspace),
            timeout: 30
        )

        #expect(await Self.waitFor { await Self.pollText(runtime).contains("job \(Self.jobID): exited") })
        let finished = await Self.pollText(runtime)
        #expect(finished.contains("job \(Self.jobID): exited (code 0)"))
        #expect(finished.contains("before"))
        #expect(!finished.contains("Job is still running"))
        await runtime.shutdown()
    }

    @Test
    func stderrKeepsStreamingAfterStdoutReachedEndOfFile() async throws {
        let workspace = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let runtime = DirectExecJobRuntime(terminationGracePeriod: .seconds(1))
        // stdout closes right away while stderr stays open and speaks later,
        // when the job is still running and no final drain can have delivered it.
        _ = try await runtime.startBackgroundJob(
            command: "printf 'stdout-marker\\n'; exec >&-; sleep 1; printf 'stderr-marker\\n' >&2; sleep 30",
            shellPath: "/bin/sh",
            workingDirectory: workspace,
            environment: Self.environment(home: workspace),
            timeout: 30
        )

        #expect(await Self.waitFor { await Self.pollText(runtime).contains("stdout-marker") })
        #expect(await Self.waitFor {
            await runtime.outputReaderDiagnostics(jobID: Self.jobID)?.first?.hasReachedEndOfFile == true
        })

        #expect(await Self.waitFor { await Self.pollText(runtime).contains("stderr-marker") })
        let streamed = await Self.pollText(runtime)
        #expect(streamed.contains("job \(Self.jobID): running"))
        #expect(streamed.contains("stdout-marker"))

        _ = try await runtime.kill(jobID: Self.jobID)
        #expect(await Self.waitFor { await Self.pollText(runtime).contains("job \(Self.jobID): killed") })
        await runtime.shutdown()
    }

    @Test
    func jobWithRegularOutputStreamsBothPipesAcrossIdlePeriods() async throws {
        let workspace = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let runtime = DirectExecJobRuntime(terminationGracePeriod: .seconds(1))
        // The job idles until the test creates `go`, and again after its second
        // burst until the test creates `stop`, in its working directory: the
        // `running` checks and the streaming of the second burst never race the
        // job's own timing.
        _ = try await runtime.startBackgroundJob(
            command: "printf 'out-1\\n'; printf 'err-1\\n' >&2; while [ ! -e go ]; do sleep 0.05; done; printf 'out-2\\n'; printf 'err-2\\n' >&2; while [ ! -e stop ]; do sleep 0.05; done",
            shellPath: "/bin/sh",
            workingDirectory: workspace,
            environment: Self.environment(home: workspace),
            timeout: 30
        )

        // First burst arrives while the job is idle waiting for `go`.
        #expect(await Self.waitFor {
            let text = await Self.pollText(runtime)
            return text.contains("out-1") && text.contains("err-1")
        })
        let midway = await Self.pollText(runtime)
        #expect(midway.contains("job \(Self.jobID): running"))
        try Data().write(to: workspace.appendingPathComponent("go"))

        // The idle gap did not detach the readers: the second burst reaches the
        // transcript while the job is still alive (waiting for `stop`), so only
        // the readability callbacks can have delivered it, not the final drain.
        #expect(await Self.waitFor {
            let text = await Self.pollText(runtime)
            return text.contains("out-2") && text.contains("err-2")
        })
        let streaming = await Self.pollText(runtime)
        #expect(streaming.contains("job \(Self.jobID): running"))
        #expect(!streaming.contains("exited"))
        try Data().write(to: workspace.appendingPathComponent("stop"))

        #expect(await Self.waitFor { await Self.pollText(runtime).contains("job \(Self.jobID): exited (code 0)") })
        let finished = await Self.pollText(runtime)
        for fragment in ["out-1", "err-1", "out-2", "err-2"] {
            #expect(finished.contains(fragment), "missing \(fragment) in: \(finished)")
        }
        await runtime.shutdown()
    }

    // MARK: - Helpers

    /// Polls `condition` until it holds or `timeout` expires. The generous
    /// default (30 seconds, as CONTRIBUTING.md asks) only bounds a failure:
    /// passing tests return as soon as the condition holds.
    private static func waitFor(
        timeout: Duration = .seconds(30),
        _ condition: () async -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if await condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return await condition()
    }

    private static func pollText(_ runtime: DirectExecJobRuntime) async -> String {
        (try? await runtime.poll(jobID: jobID, offset: 0)) ?? ""
    }

    private static func allReadersReachedEndOfFile(_ runtime: DirectExecJobRuntime) async -> Bool {
        guard let readers = await runtime.outputReaderDiagnostics(jobID: jobID), !readers.isEmpty else {
            return false
        }
        return readers.allSatisfy(\.hasReachedEndOfFile)
    }

    /// A unique scratch directory under the system temporary directory, never
    /// the real `~/.zencode`.
    private static func makeWorkspace() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-exec-job-reader-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A minimal environment so the login shell never reads the real home
    /// directory profile.
    private static func environment(home: URL) -> [String: String] {
        ["PATH": "/usr/bin:/bin", "HOME": home.path]
    }
}
#endif
