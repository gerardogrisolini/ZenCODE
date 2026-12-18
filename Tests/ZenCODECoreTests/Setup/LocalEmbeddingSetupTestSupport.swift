//
//  LocalEmbeddingSetupTestSupport.swift
//  ZenCODE
//
//  Fakes for the local-embeddings setup tests: a builder that never compiles,
//  an installer that never downloads, a recorder of everything the setup
//  prints, and a launcher over the fake operating system of the local
//  embedding suites. No test of this area starts a process, opens a socket or
//  touches the real support directory.
//

import Foundation
import Synchronization
import ZenCODERuntime
@testable import ZenCODECore

/// Collects the raw text the setup writes.
final class LocalEmbeddingSetupRecorder: Sendable {
    private let chunks = Mutex<[String]>([])

    var write: @Sendable (String) -> Void {
        { [self] text in chunks.withLock { $0.append(text) } }
    }

    var chunksWritten: [String] {
        chunks.withLock { $0 }
    }

    var text: String {
        chunksWritten.joined()
    }
}

/// A `LocalEmbeddingServerBuilding` that counts its builds and, when a build
/// succeeds, installs a placeholder `llama-server` like the real script would.
final class FakeLocalEmbeddingBuilder: LocalEmbeddingServerBuilding {
    struct State {
        var builds = 0
        var buildError: (any Error)?
    }

    let state = Mutex(State())

    var builds: Int { state.withLock { $0.builds } }

    func checkPrerequisites(
        _ request: LocalEmbeddingServerBuildRequest,
        output: @escaping @Sendable (String) -> Void
    ) async throws {}

    func build(
        _ request: LocalEmbeddingServerBuildRequest,
        output: @escaping @Sendable (String) -> Void
    ) async throws -> URL {
        let error = state.withLock { state -> (any Error)? in
            state.builds += 1
            return state.buildError
        }
        for line in ["fetching llama.cpp sources", "compiling llama-server"] {
            output(line)
        }
        if let error {
            throw error
        }
        try installLocalEmbedding(LocalEmbeddingCatalog.defaultModel, in: request.layout, modelFile: false)
        return request.layout.serverBinaryURL(for: request.release)
    }
}

/// Counts the downloads of the fake installer and writes the model file the
/// real installer would leave.
final class FakeLocalEmbeddingInstaller: Sendable {
    private let recorded = Mutex<[String]>([])

    var installs: [String] { recorded.withLock { $0 } }

    var installModel: LocalEmbeddingSetupOptions.ModelInstaller {
        { [self] model, layout, progress in
            recorded.withLock { $0.append(model.id) }
            try installLocalEmbedding(model, in: layout, binary: false)
            progress(.installed(layout.modelFileURL(for: model)))
        }
    }
}

/// A UUID-named support directory with the setup options wired to the fakes.
struct LocalEmbeddingSetupFixture {
    let support: URL
    let layout: LocalEmbeddingLayout
    let builder = FakeLocalEmbeddingBuilder()
    let installer = FakeLocalEmbeddingInstaller()
    let recorder = LocalEmbeddingSetupRecorder()
    let system = FakeLocalEmbeddingSystem()

    init() throws {
        self.support = try makeLocalEmbeddingSupportDirectory()
        self.layout = LocalEmbeddingLayout(supportDirectory: support)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: support)
    }

    /// The setup options over the fakes. `confirm` answers every question;
    /// `selectModel` picks `modelID`.
    func options(
        modelID: String = LocalEmbeddingCatalog.defaultModelID,
        confirm: ((String, String?) throws -> Bool)? = { _, _ in true }
    ) -> LocalEmbeddingSetupOptions {
        let fake = system
        return LocalEmbeddingSetupOptions(
            builder: builder,
            installModel: installer.installModel,
            makeLauncher: { layout in
                LocalEmbeddingServerLauncher(
                    layout: layout,
                    system: fake.system,
                    startupTimeout: .seconds(30),
                    stopTimeout: .seconds(5),
                    pollInterval: .milliseconds(250),
                    lockTimeout: .seconds(30)
                )
            },
            supportDirectory: support,
            selectModel: { _, _, _ in modelID },
            confirm: confirm,
            write: recorder.write
        )
    }
}
