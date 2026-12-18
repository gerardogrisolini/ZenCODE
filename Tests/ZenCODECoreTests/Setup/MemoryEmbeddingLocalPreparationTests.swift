//
//  MemoryEmbeddingLocalPreparationTests.swift
//  ZenCODE
//
//  What the local choice does after the model is chosen: the one confirmation,
//  what is shown when the build fails, and the selection that carries over to
//  the manifest. The builder and the installer are fakes, so nothing is
//  compiled, downloaded or started.
//

import Foundation
import Synchronization
import Testing
import ZenCODERuntime
@testable import ZenCODECore

@Suite
struct MemoryEmbeddingLocalPreparationTests {
    private typealias Runner = ZenCODESetupRunner

    private static let defaultModel = LocalEmbeddingCatalog.defaultModel

    /// What the confirmation was asked: question and help of every call.
    private final class Questions {
        var asked: [(question: String, help: String?)] = []
    }

    // MARK: - Confirmation

    @Test
    func oneConfirmationCoversTheBuildAndTheDownload() async throws {
        let fixture = try LocalEmbeddingSetupFixture()
        defer { fixture.cleanUp() }
        let questions = Questions()
        let options = fixture.options { question, help in
            questions.asked.append((question, help))
            return true
        }

        let ready = try await Runner.prepareLocalEmbedding(Self.defaultModel, options: options)

        #expect(ready)
        #expect(questions.asked.count == 1)
        #expect(questions.asked.first?.question == "Build llama.cpp and download 2.5 GB for local embeddings?")
        let help = try #require(questions.asked.first?.help)
        #expect(help.contains("Build: ZenCODE fetches llama.cpp v1.2.0 (7b923e60af99)"))
        #expect(help.contains("git, CMake and a C/C++ compiler"))
        #expect(help.contains("Download: Qwen3-Embedding-4B (Q4_K_M), 2.5 GB, from huggingface.co/Qwen/Qwen3-Embedding-4B-GGUF"))
        #expect(help.contains("resumes the next time"))
        #expect(fixture.builder.builds == 1)
        #expect(fixture.installer.installs == ["qwen3-embedding-4b"])
        #expect(fixture.layout.isInstalled(model: Self.defaultModel))
    }

    // MARK: - Build

    @Test
    func aFailedBuildShowsTheErrorAndSavesNothing() async throws {
        let fixture = try LocalEmbeddingSetupFixture()
        defer { fixture.cleanUp() }
        let manualCommand = LocalEmbeddingServerBuilder.manualCommand(
            for: LocalEmbeddingServerBuildRequest(layout: fixture.layout)
        )
        fixture.builder.state.withLock { state in
            state.buildError = LocalEmbeddingServerBuildError.buildFailed(exitCode: 2, manualCommand: manualCommand)
        }

        let ready = try await Runner.prepareLocalEmbedding(Self.defaultModel, options: fixture.options())

        #expect(!ready)
        // The download is not attempted after a failed build.
        #expect(fixture.installer.installs.isEmpty)
        let text = fixture.recorder.text
        #expect(text.contains("llama.cpp build failed: The llama-server build failed (exit status 2)."))
        // The error carries the manual command: it is shown once.
        #expect(text.components(separatedBy: manualCommand).count == 2)
        #expect(text.contains("Nothing was saved. Fix the problem, then choose \"Use local embeddings\" again."))
    }

    // MARK: - Selection

    @Test
    func theSelectionSavedByTheMenuCarriesOverToTheManifest() async throws {
        let fixture = try LocalEmbeddingSetupFixture()
        defer { fixture.cleanUp() }
        let selection = try await Runner.localEmbeddingSelection(
            existingSettings: nil,
            options: fixture.options(modelID: "qwen3-embedding-0.6b")
        )

        let manifest = try Runner.manifestByUpdatingMemoryEmbedding(
            nil,
            endpoint: selection.endpoint,
            model: selection.model,
            providerID: selection.providerID,
            localModelID: selection.localModelID
        )

        #expect(manifest.memoryEmbedding?.localModelID == "qwen3-embedding-0.6b")
    }
}
