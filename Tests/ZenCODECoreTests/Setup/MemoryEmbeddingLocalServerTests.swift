//
//  MemoryEmbeddingLocalServerTests.swift
//  ZenCODE
//
//  The shared llama-server and the local provider around the setup: stopping
//  the server when a saved configuration replaces the local model, before an
//  imported backup replaces the support directory, and after a reset removed
//  the configuration; and the re-embedding offer with the local provider. The
//  launcher runs over the fake operating system, so no process is started and
//  no signal is sent.
//

import Foundation
import Testing
@testable import ZenCODERuntime
@testable import ZenCODECore

@Suite
struct MemoryEmbeddingLocalServerTests {
    private typealias Runner = ZenCODESetupRunner

    static func local(_ id: String) -> AgentMemoryEmbeddingSettingsManifest {
        AgentMemoryEmbeddingSettingsManifest(local: AgentMemoryEmbeddingLocalSettingsManifest(model: id))
    }

    /// Starts the fake server of the test model in the fixture's layout and
    /// returns its pid.
    private static func startServer(in fixture: LocalEmbeddingSetupFixture) async throws -> Int32 {
        try installLocalEmbedding(localEmbeddingTestModel, in: fixture.layout)
        let launcher = fixture.options().makeLauncher(fixture.layout)
        _ = try await launcher.ensureRunning(LocalEmbeddingServerConfiguration(model: localEmbeddingTestModel))
        return try #require(launcher.recordedState()?.pid)
    }

    // MARK: - Stop after saving

    @Test
    func changingTheLocalModelStopsTheRunningServer() async throws {
        let fixture = try LocalEmbeddingSetupFixture()
        defer { fixture.cleanUp() }
        let pid = try await Self.startServer(in: fixture)

        let stopped = await Runner.stopLocalEmbeddingServerIfReplaced(
            originalSettings: Self.local("qwen3-embedding-4b"),
            finalSettings: Self.local("qwen3-embedding-0.6b"),
            options: fixture.options()
        )

        #expect(stopped)
        #expect(fixture.system.signals.map(\.signal) == [.terminate])
        #expect(!fixture.system.isAlive(pid))
        #expect(fixture.options().makeLauncher(fixture.layout).recordedState() == nil)
        #expect(fixture.recorder.text == "Stopping the local embedding server…\nStopped the local embedding server.\n")
    }

    // MARK: - Backup import

    @Test
    func theServerIsStoppedBeforeTheImportReplacesTheSupportDirectory() async throws {
        let fixture = try LocalEmbeddingSetupFixture()
        defer { fixture.cleanUp() }
        let pid = try await Self.startServer(in: fixture)
        var steps: [String] = []
        var aliveAtImport: Bool?
        var stateAtImport: LocalEmbeddingServerState?
        var lockHeldAtImport: Bool?
        let archive = fixture.support.appendingPathComponent("backup.tar.gz")

        let result = try await Runner.importBackupStoppingLocalEmbeddingServer(
            from: archive,
            into: fixture.support,
            localEmbeddings: fixture.options(),
            performImport: { archiveURL, supportURL, _ in
                steps.append("import")
                aliveAtImport = fixture.system.isAlive(pid)
                stateAtImport = fixture.options().makeLauncher(fixture.layout).recordedState()
                // No other process can start a server during the import.
                lockHeldAtImport = localEmbeddingServerLockIsHeld(fixture.layout)
                #expect(archiveURL == archive)
                #expect(supportURL == fixture.support)
                return SupportDirectoryArchive.ImportResult(fileCount: 3, totalBytes: 42)
            }
        )

        #expect(steps == ["import"])
        #expect(aliveAtImport == false)
        #expect(stateAtImport == nil)
        #expect(lockHeldAtImport == true)
        #expect(!localEmbeddingServerLockIsHeld(fixture.layout))
        #expect(fixture.system.signals.map(\.signal) == [.terminate])
        #expect(result == SupportDirectoryArchive.ImportResult(fileCount: 3, totalBytes: 42))
        #expect(fixture.recorder.text == "Stopping the local embedding server…\nStopped the local embedding server.\n")
    }

    // MARK: - Reset

    @Test
    func theServerIsStoppedAfterTheResetRemovedTheConfiguration() async throws {
        let fixture = try LocalEmbeddingSetupFixture()
        defer { fixture.cleanUp() }
        let pid = try await Self.startServer(in: fixture)
        var steps: [String] = []
        var aliveAtReset: Bool?
        var stateAtReset: LocalEmbeddingServerState?

        try await Runner.resetRemoteConfigurationStoppingLocalEmbeddingServer(
            localEmbeddings: fixture.options(),
            resetConfiguration: {
                steps.append("reset")
                aliveAtReset = fixture.system.isAlive(pid)
                stateAtReset = fixture.options().makeLauncher(fixture.layout).recordedState()
            }
        )

        // Reset first, then stop: with the settings gone no process can start
        // the server again in between, and the stop still finds its state file.
        #expect(steps == ["reset"])
        #expect(aliveAtReset == true)
        #expect(stateAtReset?.pid == pid)
        #expect(!fixture.system.isAlive(pid))
        #expect(fixture.options().makeLauncher(fixture.layout).recordedState() == nil)
        #expect(fixture.system.signals.map(\.signal) == [.terminate])
        #expect(fixture.recorder.text == "Stopping the local embedding server…\nStopped the local embedding server.\n")
    }

    // MARK: - Re-embedding with the local provider

    @Test
    func theReembeddingOfferFindsTheLocalProviderJustInstalled() async throws {
        let fixture = try LocalEmbeddingSetupFixture()
        defer { fixture.cleanUp() }
        let model = LocalEmbeddingCatalog.qwen3Embedding0_6B
        // What the local choice leaves on disk once it is ready.
        let ready = try await Runner.prepareLocalEmbedding(model, options: fixture.options())
        #expect(ready)
        let manifest = try Runner.manifestByUpdatingMemoryEmbedding(
            nil,
            endpoint: nil,
            localModelID: model.id
        )

        let provider = Runner.memoryReembeddingProvider(
            setupOutcome: .configured,
            originalSettings: nil,
            finalManifest: manifest,
            environment: [:],
            localLayout: fixture.layout
        )

        let local = try #require(provider as? LocalLlamaEmbeddingProvider)
        #expect(local.model == model)
        #expect(local.modelID == model.vectorModelID)
        #expect(Runner.memoryReembeddingModelDescription(local) == "Qwen3-Embedding-0.6B (Q8_0)")
    }
}
