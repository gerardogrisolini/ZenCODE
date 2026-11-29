//
//  ZenCODECommandLineRunnerTests+ZenExecutable.swift
//  ZenCODE
//
//  Tests that launch the built zen executable: setup gate, mode options, meta
//  commands and early JSONL errors, with the process helpers they use.
//

import Foundation
@testable import ZenCODECore
@testable import ZenCODERuntime
import Synchronization
import Testing
import ToolCore

extension ZenCODECommandLineRunnerTests {

    @Test
    func zenExecutableStopsEveryModeButACPAtTheSetupGate() throws {
        let supportURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-setup-gate-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: supportURL)
        }
        let invocations: [(arguments: [String], agentMode: String?)] = [
            (arguments: [], agentMode: nil),
            (arguments: ["--tui"], agentMode: nil),
            (arguments: ["-p", "hello"], agentMode: nil),
            (arguments: ["-f", "/tmp/zencode-setup-gate-prompt.md"], agentMode: nil),
            (arguments: ["--telegram"], agentMode: nil),
            // The removed variable selects no mode: ACP is only `--acp`, so the
            // gate stops these launches like the terminal chat.
            (arguments: [], agentMode: "acp"),
            (arguments: ["--tui"], agentMode: "acp"),
            (arguments: ["-p", "hello"], agentMode: "acp"),
        ]
        for invocation in invocations {
            var environment = makeEnvironment(agentMode: invocation.agentMode)
            environment[AppStorageDirectory.supportDirectoryEnvironmentKey] = supportURL.path

            // No terminal input: the gate stops each mode before it could wait for any.
            let result = try runZen(
                zenExecutableURL(),
                arguments: invocation.arguments,
                environment: environment,
                standardInput: FileHandle.nullDevice
            )

            #expect(result.exitCode == 1, "\(invocation)")
            #expect(result.stdout.isEmpty, "\(invocation)")
            #expect(
                String(decoding: result.stderr, as: UTF8.self)
                    == "ZenCODE is not configured. Run `zen --setup` to configure it, then start zen again.\n",
                "\(invocation)"
            )
        }
    }

    @Test
    func zenExecutableFramesTheSetupGateErrorWithJSONL() throws {
        let supportURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-setup-gate-jsonl-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: supportURL)
        }
        var environment = makeEnvironment(agentMode: nil)
        environment[AppStorageDirectory.supportDirectoryEnvironmentKey] = supportURL.path

        let result = try runZen(
            zenExecutableURL(),
            arguments: ["--jsonl", "-p", "hello"],
            environment: environment,
            standardInput: FileHandle.nullDevice
        )

        #expect(result.exitCode == 1)
        #expect(result.stderr.isEmpty)
        #expect(result.stdout.last == 0x0A)
        #expect(result.stdout.filter { $0 == 0x0A }.count == 1)
        let record = try JSONDecoder().decode(JSONValue.self, from: result.stdout)
        #expect(record.objectValue?["type"]?.stringValue == "error")
        #expect(record.objectValue?["category"]?.stringValue == "configuration")
        #expect(record.objectValue?["message"]?.stringValue == ZenCODESetupRequirement.notConfiguredMessage)
    }

    #if os(macOS)
    #else
    #endif

    private func zenExecutableURL() throws -> URL {
        let fileManager = FileManager.default
        let currentDirectory = URL(fileURLWithPath: fileManager.currentDirectoryPath)
        let arguments = CommandLine.arguments
        var executableURLs: [URL] = []

        func appendExecutableURL(from path: String) {
            guard !path.isEmpty else { return }
            executableURLs.append(
                URL(fileURLWithPath: path, relativeTo: currentDirectory).standardizedFileURL
            )
        }

        // SwiftPM's test runner supplies the test bundle path. Derive the
        // product directory from that current test invocation rather than
        // guessing a `.build` path or accepting an unrelated `zen` binary.
        for (index, argument) in arguments.enumerated() {
            if argument == "--test-bundle-path",
               arguments.indices.contains(index + 1) {
                appendExecutableURL(from: arguments[index + 1])
            } else if argument.hasPrefix("--test-bundle-path=") {
                appendExecutableURL(from: String(argument.dropFirst("--test-bundle-path=".count)))
            } else if argument.contains(".xctest") {
                appendExecutableURL(from: argument)
            }
        }
        if let executableURL = Bundle.main.executableURL {
            executableURLs.append(executableURL.standardizedFileURL)
        }

        var searchedDirectories: [URL] = []

        func appendSearchDirectory(_ directory: URL) {
            let standardized = directory.standardizedFileURL
            guard !searchedDirectories.contains(where: { $0.path == standardized.path }) else {
                return
            }
            searchedDirectories.append(standardized)
        }

        for executableURL in executableURLs {
            appendSearchDirectory(productDirectory(for: executableURL))
        }
        for bundle in Bundle.allBundles + Bundle.allFrameworks {
            appendSearchDirectory(productDirectory(for: bundle.bundleURL))
            if let executableURL = bundle.executableURL {
                appendSearchDirectory(productDirectory(for: executableURL))
            }
        }
        for key in ["BUILT_PRODUCTS_DIR", "TARGET_BUILD_DIR", "__XCODE_BUILT_PRODUCTS_DIR_PATHS"] {
            guard let value = ProcessInfo.processInfo.environment[key] else { continue }
            for path in value.split(separator: ":") where !path.isEmpty {
                appendSearchDirectory(URL(fileURLWithPath: String(path)))
            }
        }

        for productDirectory in searchedDirectories {
            let candidate = productDirectory.appendingPathComponent("zen")
            if fileManager.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }

        throw ZenExecutableTestError.notFound
    }

    private func productDirectory(for executableURL: URL) -> URL {
        let path = executableURL.standardizedFileURL.path
        let components = path.split(separator: "/")
        if let bundleIndex = components.firstIndex(where: { $0.hasSuffix(".xctest") }) {
            let bundlePath = "/" + components[...bundleIndex].joined(separator: "/")
            return URL(fileURLWithPath: bundlePath).deletingLastPathComponent()
        }
        return executableURL.deletingLastPathComponent()
    }

    private func runZen(
        _ executable: URL,
        arguments: [String],
        environment: [String: String]? = nil,
        standardInput: FileHandle? = nil
    ) throws -> (exitCode: Int32, stdout: Data, stderr: Data) {
        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        if let standardInput {
            process.standardInput = standardInput
        }
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        process.waitUntilExit()
        return (
            process.terminationStatus,
            stdout.fileHandleForReading.readDataToEndOfFile(),
            stderr.fileHandleForReading.readDataToEndOfFile()
        )
    }

    /// The environment of this process with `ZENCODE_AGENT_MODE` set to
    /// `agentMode`, or removed when it is `nil`. zen ignores that variable: it
    /// is set to prove that. The process itself is never modified: other suites
    /// run in parallel and read the same environment.
    private func makeEnvironment(agentMode: String?) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["ZENCODE_AGENT_MODE"] = agentMode
        return environment
    }
}

private enum ZenExecutableTestError: Error {
    case notFound
}
