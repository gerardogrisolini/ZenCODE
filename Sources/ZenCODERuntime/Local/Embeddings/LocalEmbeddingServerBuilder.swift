//
//  LocalEmbeddingServerBuilder.swift
//  ZenCODE
//
//  Builds `llama-server` for local memory embeddings on the user's machine,
//  only when setup asks for it: writes the embedded
//  `build-llama-embedding-server.sh` into the private scripts directory of
//  `LocalEmbeddingLayout`, runs it with `/bin/bash` for the pinned llama.cpp
//  release, streams its log line by line, and checks the binary it installed.
//  Processes are started through `DS4EngineProcessRunning`, so tests never
//  run the script.
//

import Foundation
import Synchronization
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// What to build and where: the layout gives the source checkout and the
/// install prefix of `release`.
package struct LocalEmbeddingServerBuildRequest: Sendable, Equatable {
    package let layout: LocalEmbeddingLayout
    package let release: LlamaCppRelease
    /// Parallel compile jobs (1...1024); `nil` uses the number of CPUs.
    package let jobs: Int?

    package init(
        layout: LocalEmbeddingLayout,
        release: LlamaCppRelease = LocalEmbeddingCatalog.llamaCpp,
        jobs: Int? = nil
    ) {
        self.layout = layout
        self.release = release
        self.jobs = jobs
    }
}

/// Seam used by setup to build `llama-server`; tests substitute a fake.
package protocol LocalEmbeddingServerBuilding: Sendable {
    /// Checks git, CMake (3.18 or newer) and the C/C++ compilers without
    /// building anything. `output` receives the log line by line. Throws
    /// `LocalEmbeddingServerBuildError.missingPrerequisites` with what is
    /// missing and the commands that install it.
    func checkPrerequisites(
        _ request: LocalEmbeddingServerBuildRequest,
        output: @escaping @Sendable (String) -> Void
    ) async throws

    /// Fetches the pinned sources (or reuses them), builds `llama-server` and
    /// installs it; returns `request.layout.serverBinaryURL(for: request.release)`.
    /// `output` receives the build log line by line. Throws
    /// `LocalEmbeddingServerBuildError`, or `CancellationError` when the
    /// calling task is cancelled (the build is stopped).
    func build(
        _ request: LocalEmbeddingServerBuildRequest,
        output: @escaping @Sendable (String) -> Void
    ) async throws -> URL
}

package enum LocalEmbeddingServerBuildError: LocalizedError, Equatable, Sendable {
    /// Only macOS (Metal) and Linux (CPU) are supported.
    case unsupportedPlatform
    case invalidJobCount(Int)
    /// A directory of the layout or the build script could not be written.
    case preparationFailed(path: String, reason: String)
    /// What is missing (`missing`) and the shell commands that install it.
    case missingPrerequisites(missing: [String], installCommands: [String])
    case launchFailed(reason: String, manualCommand: String)
    case buildFailed(exitCode: Int32, manualCommand: String)
    case binaryNotProduced(path: String)
    case binaryNotExecutable(path: String)
    /// Another process holds the build lock of the llama.cpp directory `path`.
    case buildInProgress(path: String)

    package var errorDescription: String? {
        switch self {
        case .unsupportedPlatform:
            return "The local embedding server can be built on macOS and Linux only."
        case let .invalidJobCount(jobs):
            return "Invalid number of build jobs (\(jobs)): use a value from 1 to 1024."
        case let .preparationFailed(path, reason):
            return "Could not prepare \(path) for the llama-server build: \(reason)"
        case let .missingPrerequisites(missing, installCommands):
            var lines = ["Building llama-server needs:"]
            lines += missing.map { "- \($0)" }
            if !installCommands.isEmpty {
                lines.append("Install them with:")
                lines += installCommands.map { "  \($0)" }
            }
            return lines.joined(separator: "\n")
        case let .launchFailed(reason, manualCommand):
            return "Could not start the llama-server build: \(reason)\nRun it manually with:\n\(manualCommand)"
        case let .buildFailed(exitCode, manualCommand):
            return "The llama-server build failed (exit status \(exitCode)). Run it manually to see the full log:\n\(manualCommand)"
        case let .binaryNotProduced(path):
            return "The llama-server build finished but did not produce \(path)."
        case let .binaryNotExecutable(path):
            return "The llama-server build produced \(path), but it is not an executable file."
        case let .buildInProgress(path):
            return "Another ZenCODE process is already building llama-server in \(path). Wait for it to finish, then try again."
        }
    }
}

package struct LocalEmbeddingServerBuilder: LocalEmbeddingServerBuilding {
    /// Exit status of the script when a prerequisite is missing.
    static let missingPrerequisitesExitCode: Int32 = 3
    /// Prefix of the script lines naming a missing prerequisite.
    static let missingLinePrefix = "missing: "
    /// Prefix of the script lines giving an install command.
    static let installLinePrefix = "install: "
    static let validJobCounts = 1...1_024

    private let processRunner: any DS4EngineProcessRunning

    package init(processRunner: any DS4EngineProcessRunning = DS4EngineProcessRunner()) {
        self.processRunner = processRunner
    }

    package func checkPrerequisites(
        _ request: LocalEmbeddingServerBuildRequest,
        output: @escaping @Sendable (String) -> Void
    ) async throws {
        try Self.validate(request)
        try Self.writeBuildScript(layout: request.layout)
        let arguments = ["--check-prerequisites"]
        try await runScript(
            request,
            arguments: arguments,
            manualCommand: Self.manualCommand(layout: request.layout, arguments: arguments),
            output: output
        )
    }

    package func build(
        _ request: LocalEmbeddingServerBuildRequest,
        output: @escaping @Sendable (String) -> Void
    ) async throws -> URL {
        try Self.validate(request)
        // Held until the binary is checked: two setups must not fetch into,
        // build in or delete the same checkout and build tree at once.
        let lock = try Self.acquireBuildLock(layout: request.layout)
        defer { Self.releaseBuildLock(lock) }
        output("==> Writing the llama-server build script to \(request.layout.buildScriptURL.path)")
        try Self.writeBuildScript(layout: request.layout)
        let binaryURL = request.layout.serverBinaryURL(for: request.release)
        // The install prefix is created here, one level at a time, so a
        // symbolic link in it is refused before the build instead of
        // producing a binary that does not count as installed.
        let binDirectory = binaryURL.deletingLastPathComponent()
        do {
            try request.layout.createPrivateDirectoryChain(to: binDirectory)
        } catch {
            throw LocalEmbeddingServerBuildError.preparationFailed(
                path: binDirectory.path,
                reason: error.localizedDescription
            )
        }
        let arguments = Self.scriptArguments(for: request)
        try await runScript(
            request,
            arguments: arguments,
            manualCommand: Self.manualCommand(layout: request.layout, arguments: arguments),
            output: output
        )

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: binaryURL.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            throw LocalEmbeddingServerBuildError.binaryNotProduced(path: binaryURL.path)
        }
        guard request.layout.isServerBinaryInstalled(for: request.release) else {
            throw LocalEmbeddingServerBuildError.binaryNotExecutable(path: binaryURL.path)
        }
        return binaryURL
    }

    /// A complete shell command that repeats the build by hand, for error
    /// messages. It needs the script written by a previous `build`, which has
    /// always happened by the time a build error is reported.
    package static func manualCommand(for request: LocalEmbeddingServerBuildRequest) -> String {
        manualCommand(layout: request.layout, arguments: scriptArguments(for: request))
    }

    /// Arguments of `build-llama-embedding-server.sh` for a build, without the
    /// script path.
    static func scriptArguments(for request: LocalEmbeddingServerBuildRequest) -> [String] {
        var arguments = [
            "--source", request.layout.sourceDirectory.path,
            "--prefix", request.layout.buildDirectory(for: request.release).path,
            "--repository", request.release.repositoryURL.absoluteString,
            "--tag", request.release.tag,
            "--commit", request.release.commit
        ]
        if let jobs = request.jobs {
            arguments += ["--jobs", String(jobs)]
        }
        return arguments
    }

    static func manualCommand(layout: LocalEmbeddingLayout, arguments: [String]) -> String {
        (["/bin/bash", layout.buildScriptURL.path] + arguments)
            .map(DS4EngineBuilder.shellQuoted)
            .joined(separator: " ")
    }

    /// Creates the embeddings directories and the scripts directory (0700)
    /// and writes the embedded script (0700), replacing an older copy
    /// atomically.
    static func writeBuildScript(layout: LocalEmbeddingLayout, fileManager: FileManager = .default) throws {
        do {
            try layout.createDirectories(fileManager: fileManager)
            try LocalEmbeddingLayout.createPrivateDirectory(at: layout.scriptsDirectory, fileManager: fileManager)
        } catch {
            throw LocalEmbeddingServerBuildError.preparationFailed(
                path: layout.scriptsDirectory.path,
                reason: error.localizedDescription
            )
        }
        let scriptURL = layout.buildScriptURL
        do {
            try Data(LocalEmbeddingBuildScript.contents.utf8).write(to: scriptURL, options: .atomic)
            try fileManager.setAttributes(
                [.posixPermissions: NSNumber(value: 0o700)],
                ofItemAtPath: scriptURL.path
            )
        } catch {
            throw LocalEmbeddingServerBuildError.preparationFailed(
                path: scriptURL.path,
                reason: error.localizedDescription
            )
        }
    }

    // MARK: Private

    /// Takes the exclusive `flock` on ``LocalEmbeddingLayout/buildLockFileURL``
    /// without waiting, after creating the embeddings directories. Throws
    /// ``LocalEmbeddingServerBuildError/buildInProgress(path:)`` when another
    /// process holds it. The descriptor is close-on-exec, so the build script
    /// does not inherit it: the lock ends with the process that took it.
    static func acquireBuildLock(layout: LocalEmbeddingLayout) throws -> Int32 {
        let path = layout.buildLockFileURL.path
        do {
            try layout.createDirectories()
        } catch {
            throw LocalEmbeddingServerBuildError.preparationFailed(
                path: layout.llamaCppDirectory.path,
                reason: error.localizedDescription
            )
        }
        let descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else {
            throw LocalEmbeddingServerBuildError.preparationFailed(path: path, reason: String(cString: strerror(errno)))
        }
        _ = fchmod(descriptor, 0o600)
        var status = flock(descriptor, LOCK_EX | LOCK_NB)
        while status != 0, errno == EINTR {
            status = flock(descriptor, LOCK_EX | LOCK_NB)
        }
        guard status == 0 else {
            let code = errno
            _ = close(descriptor)
            if code == EWOULDBLOCK {
                throw LocalEmbeddingServerBuildError.buildInProgress(path: layout.llamaCppDirectory.path)
            }
            throw LocalEmbeddingServerBuildError.preparationFailed(path: path, reason: String(cString: strerror(code)))
        }
        return descriptor
    }

    static func releaseBuildLock(_ descriptor: Int32) {
        _ = flock(descriptor, LOCK_UN)
        _ = close(descriptor)
    }

    private static func validate(_ request: LocalEmbeddingServerBuildRequest) throws {
        #if !os(macOS) && !os(Linux)
        throw LocalEmbeddingServerBuildError.unsupportedPlatform
        #else
        if let jobs = request.jobs, !validJobCounts.contains(jobs) {
            throw LocalEmbeddingServerBuildError.invalidJobCount(jobs)
        }
        #endif
    }

    /// Runs the script with `arguments`, forwarding every line to `output`.
    /// Maps the exit status to `LocalEmbeddingServerBuildError`; a cancelled
    /// task (whose cancellation stopped the script) throws `CancellationError`.
    private func runScript(
        _ request: LocalEmbeddingServerBuildRequest,
        arguments: [String],
        manualCommand: String,
        output: @escaping @Sendable (String) -> Void
    ) async throws {
        let report = PrerequisiteReport()
        let exitCode: Int32
        do {
            exitCode = try await processRunner.run(
                executable: URL(fileURLWithPath: "/bin/bash"),
                arguments: [request.layout.buildScriptURL.path] + arguments,
                output: { line in
                    report.record(line)
                    output(line)
                }
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw LocalEmbeddingServerBuildError.launchFailed(
                reason: error.localizedDescription,
                manualCommand: manualCommand
            )
        }
        try Task.checkCancellation()
        let (missing, installCommands) = report.lines
        switch exitCode {
        case 0:
            return
        case Self.missingPrerequisitesExitCode where !missing.isEmpty:
            throw LocalEmbeddingServerBuildError.missingPrerequisites(
                missing: missing,
                installCommands: installCommands
            )
        default:
            // Exit status 3 without any `missing: ` line is not the script's
            // prerequisite report: a command it ran (git, cmake, make) ended
            // with that status and `set -e` passed it on.
            throw LocalEmbeddingServerBuildError.buildFailed(exitCode: exitCode, manualCommand: manualCommand)
        }
    }
}

/// Collects the `missing: ` and `install: ` lines of the script, which the
/// process runner delivers from its own thread.
private final class PrerequisiteReport: Sendable {
    private struct State {
        var missing: [String] = []
        var installCommands: [String] = []
    }

    private let state = Mutex(State())

    func record(_ line: String) {
        if line.hasPrefix(LocalEmbeddingServerBuilder.missingLinePrefix) {
            let value = String(line.dropFirst(LocalEmbeddingServerBuilder.missingLinePrefix.count))
            state.withLock { $0.missing.append(value) }
        } else if line.hasPrefix(LocalEmbeddingServerBuilder.installLinePrefix) {
            let value = String(line.dropFirst(LocalEmbeddingServerBuilder.installLinePrefix.count))
            state.withLock { $0.installCommands.append(value) }
        }
    }

    var lines: (missing: [String], installCommands: [String]) {
        state.withLock { ($0.missing, $0.installCommands) }
    }
}
