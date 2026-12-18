//
//  LocalEmbeddingServerBuilderTests.swift
//  ZenCODE
//
//  `LocalEmbeddingServerBuilder` with a fake process runner: the script is
//  written to the layout but never executed, and nothing is built.
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODERuntime

@Suite
struct LocalEmbeddingServerBuilderTests {
    @Test
    func buildWritesTheEmbeddedScriptAndRunsItWithTheCatalogPins() async throws {
        let support = try makeLocalEmbeddingSupportDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        let layout = LocalEmbeddingLayout(supportDirectory: support)
        // A stale copy is replaced.
        try FileManager.default.createDirectory(at: layout.scriptsDirectory, withIntermediateDirectories: true)
        try Data("stale\n".utf8).write(to: layout.buildScriptURL)

        let runner = FakeBuildScriptRunner(lines: ["==> Building llama-server", "done"])
        let lines = LockedLines()
        let request = LocalEmbeddingServerBuildRequest(layout: layout)

        let binary = try await LocalEmbeddingServerBuilder(processRunner: runner).build(request) { lines.append($0) }

        #expect(binary == layout.serverBinaryURL())
        #expect(layout.isServerBinaryInstalled())
        let release = LocalEmbeddingCatalog.llamaCpp
        #expect(runner.calls == [
            FakeBuildScriptRunner.Call(
                executable: "/bin/bash",
                arguments: [
                    layout.buildScriptURL.path,
                    "--source", layout.sourceDirectory.path,
                    "--prefix", layout.buildDirectory(for: release).path,
                    "--repository", "https://github.com/ggml-org/llama.cpp.git",
                    "--tag", "v1.2.0",
                    "--commit", "7b923e60af99239b876f33c192b736623ab573cf"
                ]
            )
        ])
        #expect(try Data(contentsOf: layout.buildScriptURL) == Data(LocalEmbeddingBuildScript.contents.utf8))
        #expect(try localEmbeddingPOSIXMode(layout.buildScriptURL) == 0o700)
        #expect(try localEmbeddingPOSIXMode(layout.scriptsDirectory) == 0o700)
        #expect(try localEmbeddingPOSIXMode(layout.rootDirectory) == 0o700)
        #expect(lines.values == [
            "==> Writing the llama-server build script to \(layout.buildScriptURL.path)",
            "==> Building llama-server",
            "done"
        ])
    }

    @Test
    func missingPrerequisitesAreReportedWithTheirInstallCommands() async throws {
        let support = try makeLocalEmbeddingSupportDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        let layout = LocalEmbeddingLayout(supportDirectory: support)
        let runner = FakeBuildScriptRunner(
            lines: [
                "==> Checking the build prerequisites",
                "missing: CMake 3.18 or newer (found 3.16)",
                "missing: a working C++17 compiler (c++)",
                "install: sudo apt install build-essential cmake git",
                "install: pip3 install --user --upgrade cmake"
            ],
            exitCode: 3,
            installsBinary: false
        )
        let lines = LockedLines()
        let expected = LocalEmbeddingServerBuildError.missingPrerequisites(
            missing: ["CMake 3.18 or newer (found 3.16)", "a working C++17 compiler (c++)"],
            installCommands: ["sudo apt install build-essential cmake git", "pip3 install --user --upgrade cmake"]
        )
        let builder = LocalEmbeddingServerBuilder(processRunner: runner)
        let request = LocalEmbeddingServerBuildRequest(layout: layout)

        await #expect(throws: expected) {
            try await builder.checkPrerequisites(request) { lines.append($0) }
        }
        await #expect(throws: expected) {
            try await builder.build(request) { _ in }
        }
        // The lines still reach the log.
        #expect(lines.values.count == 5)
        let description = try #require(expected.errorDescription)
        #expect(description.contains("- CMake 3.18 or newer (found 3.16)"))
        #expect(description.contains("  sudo apt install build-essential cmake git"))
    }

    // MARK: - Build lock

    @Test
    func aBuildInProgressElsewhereIsRefusedWithoutRunningTheScript() async throws {
        let support = try makeLocalEmbeddingSupportDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        let layout = LocalEmbeddingLayout(supportDirectory: support)
        let runner = FakeBuildScriptRunner()
        let builder = LocalEmbeddingServerBuilder(processRunner: runner)
        // Another setup holds the lock: a separate open file description, as
        // another process would have.
        let held = try LocalEmbeddingServerBuilder.acquireBuildLock(layout: layout)

        let expected = LocalEmbeddingServerBuildError.buildInProgress(path: layout.llamaCppDirectory.path)
        await #expect(throws: expected) {
            try await builder.build(LocalEmbeddingServerBuildRequest(layout: layout)) { _ in }
        }
        #expect(runner.calls.isEmpty)
        #expect(!layout.isServerBinaryInstalled())
        let description = try #require(expected.errorDescription)
        #expect(description.contains("already building llama-server in \(layout.llamaCppDirectory.path)"))

        // Once the other build is over, the build runs.
        LocalEmbeddingServerBuilder.releaseBuildLock(held)
        _ = try await builder.build(LocalEmbeddingServerBuildRequest(layout: layout)) { _ in }
        #expect(runner.calls.count == 1)
        #expect(try localEmbeddingPOSIXMode(layout.buildLockFileURL) == 0o600)
    }
}

/// Lines collected from the builder's `output`, which may run on any thread.
final class LockedLines: Sendable {
    private let lines = Mutex<[String]>([])

    func append(_ line: String) {
        lines.withLock { $0.append(line) }
    }

    var values: [String] {
        lines.withLock { $0 }
    }
}

/// Stands in for `/bin/bash build-llama-embedding-server.sh`: records the
/// call, prints scripted lines and, like a successful build, writes a
/// placeholder (never executed) at `<prefix>/bin/llama-server`.
final class FakeBuildScriptRunner: DS4EngineProcessRunning, Sendable {
    struct Call: Equatable, Sendable {
        let executable: String
        let arguments: [String]
    }

    private let recorded = Mutex<[Call]>([])
    private let lines: [String]
    private let exitCode: Int32
    private let installsBinary: Bool

    init(lines: [String] = [], exitCode: Int32 = 0, installsBinary: Bool = true) {
        self.lines = lines
        self.exitCode = exitCode
        self.installsBinary = installsBinary
    }

    var calls: [Call] {
        recorded.withLock { $0 }
    }

    func run(
        executable: URL,
        arguments: [String],
        output: @escaping @Sendable (String) -> Void
    ) async throws -> Int32 {
        recorded.withLock { $0.append(Call(executable: executable.path, arguments: arguments)) }
        lines.forEach(output)
        if installsBinary, let index = arguments.firstIndex(of: "--prefix"), index + 1 < arguments.count {
            let binaryURL = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
                .appendingPathComponent("bin", isDirectory: true)
                .appendingPathComponent("llama-server", isDirectory: false)
            try FileManager.default.createDirectory(
                at: binaryURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data("placeholder, never executed\n".utf8).write(to: binaryURL)
            try FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: 0o755)],
                ofItemAtPath: binaryURL.path
            )
        }
        return exitCode
    }
}
