//
//  FeatureProcessRunnerLifecycleTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import FeatureKit
#if os(Linux)
import Glibc
#endif
import Testing

/// Lifecycle coverage for `FeatureProcessRunner`: timeout escalation against a
/// SIGTERM-ignoring child, cancellation, large stdin/stdout payloads, and the
/// line-limit truncation path. Each test bounds itself with a deadline so a
/// regression fails instead of hanging the suite.
// Serialized: each case spawns real children through Foundation.Process, whose exit servicing is process-global.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct FeatureProcessRunnerLifecycleTests {
    private static let shell = URL(fileURLWithPath: "/bin/sh")

    /// On Linux `Process.run()` hands the child the signal mask of the calling
    /// thread, a libdispatch worker that blocks SIGTERM.
    @Test
    func aChildReceivesSIGTERM() async throws {
        // perl, not the shell: it restores the default action even if the child
        // inherited SIGTERM ignored, as another test of this process may leave it.
        let result = try await FeatureProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/perl"),
            arguments: ["-e", #"$SIG{TERM} = "DEFAULT"; kill "TERM", $$; print "survived""#],
            timeout: 30
        )

        #expect(result.stdoutData.isEmpty)
        #expect(result.exitCode == SIGTERM)
    }

    @Test
    func timeoutEscalatesToKillWhenTheChildIgnoresSIGTERM() async throws {
        let result = try await FeatureProcessRunner.run(
            executableURL: Self.shell,
            arguments: ["-c", "trap '' TERM; sleep 30"],
            timeout: 0.3,
            terminationGrace: .milliseconds(200)
        )

        #expect(result.timedOut)
        // The escalation must reap the child; a poisoned waiter used to return
        // here with the process still alive.
        #expect(result.exitCode != 0)
    }

    @Test
    func cancellationStopsAChildThatIgnoresSIGTERM() async throws {
        // The child announces readiness through a marker file once its SIGTERM
        // trap is installed, so cancellation happens deterministically after the
        // trap is in place instead of racing on a fixed sleep.
        let marker = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode_feature_process_cancel_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: marker) }
        let markerPath = marker.path

        let task = Task {
            try await FeatureProcessRunner.run(
                executableURL: Self.shell,
                arguments: ["-c", "trap '' TERM; touch \"\(markerPath)\"; sleep 30"],
                terminationGrace: .milliseconds(200)
            )
        }

        // Deterministic readiness: poll the marker until it appears, bounded so
        // a failure still terminates instead of hanging.
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while ContinuousClock.now < deadline,
              !FileManager.default.fileExists(atPath: markerPath) {
            try await Task.sleep(nanoseconds: 5_000_000)
        }

        task.cancel()

        do {
            _ = try await task.value
            Issue.record("Expected the cancelled process run to throw.")
        } catch is CancellationError {
            // Expected: cancellation escalates to SIGKILL and returns promptly.
        } catch {
            Issue.record("Unexpected error for a cancelled process run: \(error)")
        }
    }

    @Test
    func largeStdinIsWrittenWhileStdoutIsDrained() async throws {
        // Far larger than a 64 KiB pipe buffer in both directions, so a
        // blocking writer or a serialized reader would deadlock.
        let line = String(repeating: "z", count: 512) + "\n"
        let payload = String(repeating: line, count: 2_000)

        let result = try await FeatureProcessRunner.run(
            executableURL: Self.shell,
            arguments: ["-c", "cat"],
            stdinData: Data(payload.utf8),
            timeout: 30
        )

        #expect(result.exitCode == 0)
        #expect(!result.timedOut)
        #expect(result.stdoutData.count == payload.utf8.count)
    }






    /// Number of open descriptors of this process that are pipes.
    private static func openPipeCount() -> Int {
        (0 ..< 4_096).count { descriptor in
            var status = stat()
            return fstat(Int32(descriptor), &status) == 0
                && (status.st_mode & S_IFMT) == S_IFIFO
        }
    }

    #if os(Linux)

    private static func killAndReapLinuxChild(_ processID: Int32) -> Bool {
        if Glibc.kill(processID, SIGKILL) != 0, errno != ESRCH {
            return false
        }

        var status: Int32 = 0
        while true {
            let result = Glibc.waitpid(processID, &status, 0)
            if result == processID {
                return true
            }
            if result == -1, errno == EINTR {
                continue
            }
            return result == -1 && errno == ECHILD
        }
    }
    #endif
}
