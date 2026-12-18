//
//  LocalEmbeddingServerLauncherTests.swift
//  ZenCODE
//
//  Start, reuse and replacement of the shared server through the fake
//  operating system: no process is started and no socket is opened.
//

import Foundation
import Synchronization
@testable import ZenCODERuntime
import Testing

@Suite
struct LocalEmbeddingServerLauncherTests {
    private struct Fixture {
        let support: URL
        let layout: LocalEmbeddingLayout
        let fake = FakeLocalEmbeddingSystem()
        let configuration = LocalEmbeddingServerConfiguration(model: localEmbeddingTestModel)

        init() throws {
            support = try makeLocalEmbeddingSupportDirectory()
            layout = LocalEmbeddingLayout(supportDirectory: support)
            try installLocalEmbedding(localEmbeddingTestModel, in: layout)
        }

        var launcher: LocalEmbeddingServerLauncher {
            LocalEmbeddingServerLauncher(
                layout: layout,
                system: fake.system,
                startupTimeout: .seconds(30),
                stopTimeout: .seconds(5),
                pollInterval: .milliseconds(250),
                lockTimeout: .seconds(60)
            )
        }

        var binaryPath: String {
            layout.serverBinaryURL().path
        }

        var modelPath: String {
            layout.modelFileURL(for: localEmbeddingTestModel).path
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: support)
        }
    }

    // MARK: - Start

    @Test
    func firstStartSpawnsADetachedServerAndWaitsUntilTheModelIsLoaded() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }

        let endpoint = try await fixture.launcher.ensureRunning(fixture.configuration)
        #expect(endpoint.port == 51_000)
        #expect(endpoint.apiKey == "test-key-1")
        #expect(endpoint.embeddingsURL.absoluteString == "http://127.0.0.1:51000/v1/embeddings")
        #expect(!endpoint.description.contains(endpoint.apiKey))

        let request = try #require(fixture.fake.state.withLock { $0.spawnRequests.first })
        #expect(request.executable.path == fixture.binaryPath)
        #expect(request.arguments == LocalEmbeddingServerConfiguration.serverArguments(
            modelPath: fixture.modelPath,
            port: 51_000,
            apiKeyFile: fixture.layout.apiKeyFileURL.path
        ))
        #expect(!request.arguments.contains(endpoint.apiKey))
        #expect(request.logFile == fixture.layout.logFileURL)
        #expect(request.workingDirectory == fixture.layout.runtimeDirectory)
        // Only the allowed variables reach the server, with a private
        // XDG_CONFIG_HOME: llama.cpp options, backend tuning and secrets of
        // the environment are cut off.
        #expect(request.environment == [
            "PATH": "/usr/bin:/bin",
            "HOME": "/home/test",
            "TMPDIR": "/tmp/test",
            "LANG": "it_IT.UTF-8",
            "LC_ALL": "it_IT.UTF-8",
            "LC_NUMERIC": "C",
            "USER": "tester",
            "LOGNAME": "tester",
            "XDG_CONFIG_HOME": fixture.layout.serverConfigDirectory.path
        ])

        let state = try #require(fixture.launcher.recordedState())
        #expect(state.pid == 40_000)
        #expect(state.port == 51_000)
        #expect(state.llamaCppTag == "v1.2.0")
        #expect(state.llamaCppCommit == LocalEmbeddingCatalog.llamaCpp.commit)
        #expect(state.serverBinaryPath == fixture.binaryPath)
        #expect(state.modelID == localEmbeddingTestModel.id)
        #expect(state.vectorModelID == localEmbeddingTestModel.vectorModelID)
        #expect(state.modelPath == fixture.modelPath)
        #expect(fixture.fake.state.withLock { $0.healthChecks } == 3)

        let key = try String(contentsOf: fixture.layout.apiKeyFileURL, encoding: .utf8)
        #expect(key == "test-key-1\n")
        let stateJSON = try String(contentsOf: fixture.layout.stateFileURL, encoding: .utf8)
        #expect(!stateJSON.contains("test-key-1"))
    }

    @Test
    func runtimeFilesArePrivate() async throws {
        #if canImport(Darwin) || canImport(Glibc)
        let fixture = try Fixture()
        defer { fixture.cleanUp() }

        _ = try await fixture.launcher.ensureRunning(fixture.configuration)
        #expect(try localEmbeddingPOSIXMode(fixture.layout.rootDirectory) == 0o700)
        #expect(try localEmbeddingPOSIXMode(fixture.layout.runtimeDirectory) == 0o700)
        #expect(try localEmbeddingPOSIXMode(fixture.layout.serverConfigDirectory) == 0o700)
        #expect(try localEmbeddingPOSIXMode(fixture.layout.stateFileURL) == 0o600)
        #expect(try localEmbeddingPOSIXMode(fixture.layout.apiKeyFileURL) == 0o600)
        #expect(try localEmbeddingPOSIXMode(fixture.layout.lockFileURL) == 0o600)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: fixture.layout.runtimeDirectory.path)
        #expect(!leftovers.contains { $0.hasSuffix(".tmp") })
        #else
        return
        #endif
    }

    // MARK: - Reuse and replacement

    @Test
    func aHealthyMatchingServerIsReusedAcrossLaunchers() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }

        let first = try await fixture.launcher.ensureRunning(fixture.configuration)
        // Another process: a new launcher over the same files.
        let second = try await fixture.launcher.ensureRunning(fixture.configuration)
        #expect(second == first)
        #expect(fixture.fake.spawnCount == 1)
        #expect(fixture.fake.signals.isEmpty)
    }

    @Test
    func aDifferentModelOrCommitStopsTheOldServerAndStartsANewOne() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        _ = try await fixture.launcher.ensureRunning(fixture.configuration)
        let oldPID = try #require(fixture.launcher.recordedState()?.pid)

        let otherModel = LocalEmbeddingModel(
            id: "test-embedding-other",
            displayName: "Other",
            repository: "Example/Other-GGUF",
            revision: "fedcba9876543210fedcba9876543210fedcba98",
            fileName: "other.gguf",
            sizeBytes: 8,
            sha256: String(repeating: "1", count: 64),
            dimensions: 4
        )
        try installLocalEmbedding(otherModel, in: fixture.layout, binary: false)
        let endpoint = try await fixture.launcher.ensureRunning(LocalEmbeddingServerConfiguration(model: otherModel))

        #expect(fixture.fake.signals.map(\.pid) == [oldPID])
        #expect(fixture.fake.signals.map(\.signal) == [.terminate])
        #expect(!fixture.fake.isAlive(oldPID))
        #expect(fixture.fake.spawnCount == 2)
        #expect(endpoint.port == 51_001)
        #expect(endpoint.apiKey == "test-key-2")
        #expect(fixture.launcher.recordedState()?.modelID == "test-embedding-other")
    }

    @Test
    func aRecycledPIDIsNeverSignalled() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        _ = try await fixture.launcher.ensureRunning(fixture.configuration)
        let pid = try #require(fixture.launcher.recordedState()?.pid)
        // The server died and its pid now runs something else.
        fixture.fake.state.withLock { $0.processes[pid] = .init(executablePath: "/usr/bin/vim", health: [.unreachable]) }

        _ = try await fixture.launcher.ensureRunning(fixture.configuration)
        #expect(fixture.fake.signals.isEmpty)
        #expect(fixture.fake.isAlive(pid))
        #expect(fixture.fake.spawnCount == 2)
    }

    // MARK: - Lock

    @Test
    func concurrentStartsSpawnOneServer() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let launcher = fixture.launcher
        let configuration = fixture.configuration
        fixture.fake.state.withLock { $0.sleepAdvancesClock = false }
        let endpoints = try await withThrowingTaskGroup(of: LocalEmbeddingServerEndpoint.self) { group in
            for _ in 0..<6 {
                group.addTask { try await launcher.ensureRunning(configuration) }
            }
            var endpoints: [LocalEmbeddingServerEndpoint] = []
            for try await endpoint in group {
                endpoints.append(endpoint)
            }
            return endpoints
        }
        #expect(Set(endpoints.map(\.port)) == [51_000])
        #expect(fixture.fake.spawnCount == 1)
    }
}
