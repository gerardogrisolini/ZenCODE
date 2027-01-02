import Foundation
import ToolCore

/// Runs a short-lived helper process synchronously and captures its standard
/// output; for small lookups such as `git remote get-url`.
public enum FeatureProcessCapture {
    public struct Output: Sendable {
        public let status: Int32
        public let stdout: String
    }

    /// Runs `arguments` through `/usr/bin/env`. Nil when it cannot start.
    public static func run(
        _ arguments: [String],
        workingDirectory: URL? = nil,
        environment: [String: String],
        stdin: String? = nil,
        timeout: TimeInterval = 5
    ) -> Output? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = arguments
        process.environment = environment
        if let workingDirectory { process.currentDirectoryURL = workingDirectory }
        let outputPipe = Pipe()
        let inputPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = inputPipe
        guard (try? FeatureProcessLauncher.run(process)) != nil else { return nil }
        if let stdin {
            try? inputPipe.fileHandleForWriting.write(contentsOf: Data(stdin.utf8))
        }
        try? inputPipe.fileHandleForWriting.close()
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            if process.isRunning { process.terminate() }
        }
        let data = outputPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Output(status: process.terminationStatus, stdout: String(decoding: data, as: UTF8.self))
    }

    /// URL of the `origin` remote of `workingDirectory`, when it has one.
    public static func gitOriginURL(workingDirectory: URL, environment: [String: String]) -> String? {
        var environment = environment
        environment["GIT_TERMINAL_PROMPT"] = "0"
        for arguments in [["git", "remote", "get-url", "origin"], ["git", "config", "--get", "remote.origin.url"]] {
            if let output = run(arguments, workingDirectory: workingDirectory, environment: environment),
               output.status == 0, let url = output.stdout.nilIfBlank {
                return url
            }
        }
        return nil
    }
}

/// Text written to the standard streams of a feature run from a terminal.
public enum FeatureConsole {
    public static func writeError(_ line: String) {
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }

    /// Runs a `--setup` entry point: its message or its error goes to standard
    /// error, and the exit code tells them apart.
    public static func runSetup(_ setup: () async throws -> String) async -> Int32 {
        do {
            writeError(try await setup())
            return 0
        } catch {
            writeError("")
            writeError("ZenCODE: \(error.localizedDescription)")
            return 1
        }
    }
}
