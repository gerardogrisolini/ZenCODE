//
//  ZenCronRunnerTests.swift
//  ZenCODE
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite("Cron immediate runner")
struct ZenCronRunnerTests {

    // MARK: - SystemCronJobRunner

    private let runner = SystemCronJobRunner()

    /// Runs `cronCommand` the way `/cron run` will, from a scratch home.
    private func run(
        _ cronCommand: String,
        environment: [String: String]? = nil
    ) async throws -> ZenCronRunOutcome {
        let home = try Self.makeScratchHome()
        defer { try? FileManager.default.removeItem(at: home) }
        return try await runner.run(
            cronCommand: cronCommand,
            environment: environment ?? ZenCronEnvironment.minimal(home: home),
            homeDirectory: home
        )
    }

    private static func makeScratchHome() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ZenCronRunnerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Shell command that creates `markerURL`, so a test knows the command
    /// has started (and passed any preceding `trap`) instead of guessing.
    private static func createMarkerCommand(_ markerURL: URL) -> String {
        ": > '\(markerURL.path)'"
    }

    /// Waits until the shell created `markerURL`; `false` once `timeout`
    /// elapsed without it.
    private static func waitForMarker(
        _ markerURL: URL,
        timeout: Duration = .seconds(30)
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !FileManager.default.fileExists(atPath: markerURL.path) {
            guard clock.now < deadline else {
                return false
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }

    @Test("feeds the part after the first percent to stdin")
    func runCatWithStdin() async throws {
        let outcome = try await run("cat%hello%second line")
        #expect(outcome.exitStatus == 0)
        #expect(outcome.stdout == "hello\nsecond line")
        #expect(outcome.wasTerminated == false)
    }

    @Test("runs from the home directory with exactly the given environment")
    func runEnvironmentAndDirectory() async throws {
        let home = try Self.makeScratchHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let outcome = try await runner.run(
            cronCommand: "printf '\\%s|\\%s' \"${USER-unset}\" \"${ZEN_CRON_TEST-unset}\"; pwd -P >&2",
            environment: ["PATH": "/usr/bin:/bin", "ZEN_CRON_TEST": "bar"],
            homeDirectory: home
        )
        #expect(outcome.exitStatus == 0)
        // USER is not forwarded from the test process, only what was passed.
        #expect(outcome.stdout == "unset|bar")
        let reportedDirectory = URL(
            fileURLWithPath: outcome.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        #expect(reportedDirectory.resolvingSymlinksInPath().path
            == home.resolvingSymlinksInPath().path)
    }

    @Test("a child that ignores SIGTERM is killed and its survivors are not awaited")
    func cancelStubbornChild() async throws {
        let home = try Self.makeScratchHome()
        defer { try? FileManager.default.removeItem(at: home) }
        // Short graces keep the SIGKILL fallback and the bounded drain fast;
        // the production defaults are covered by the cancellation test above.
        let runner = SystemCronJobRunner(
            killGrace: .milliseconds(150),
            drainGrace: .milliseconds(150)
        )
        let clock = ContinuousClock()
        let started = clock.now
        let markerURL = home.appendingPathComponent("trapped")

        // Both the shell and the sleep ignore SIGTERM: the runner must fall
        // back to SIGKILL for the shell, then stop waiting for the orphaned
        // sleep that still holds the output pipes. The marker is created only
        // once the trap is in place, so SIGTERM is always ignored.
        let task = Task {
            try await runner.run(
                cronCommand: "trap '' TERM; \(Self.createMarkerCommand(markerURL)); sleep 40",
                environment: ZenCronEnvironment.minimal(home: home),
                homeDirectory: home
            )
        }
        let markerAppeared = await Self.waitForMarker(markerURL)
        task.cancel()
        let outcome = try await task.value

        #expect(markerAppeared)
        #expect(outcome.wasTerminated)
        #expect(outcome.exitStatus == 128 + SIGKILL)
        // The orphaned sleep holds the pipes for 40 s: finishing well before it shows it was not awaited.
        #expect(clock.now - started < .seconds(30))
    }
}
