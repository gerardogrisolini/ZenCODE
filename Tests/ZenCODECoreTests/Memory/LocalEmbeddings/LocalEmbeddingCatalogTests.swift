//
//  LocalEmbeddingCatalogTests.swift
//  ZenCODE
//
//  The pinned catalog, the file layout and the server arguments.
//

import Foundation
@testable import ZenCODERuntime
import Testing

@Suite
struct LocalEmbeddingCatalogTests {
    @Test
    func modelsArePinnedWithTheDefaultFirst() throws {
        #expect(LocalEmbeddingCatalog.defaultModelID == "qwen3-embedding-4b")
        #expect(LocalEmbeddingCatalog.defaultModel.id == LocalEmbeddingCatalog.defaultModelID)
        #expect(LocalEmbeddingCatalog.models.map(\.id) == ["qwen3-embedding-4b", "qwen3-embedding-0.6b"])

        let large = try #require(LocalEmbeddingCatalog.model(id: "qwen3-embedding-4b"))
        #expect(large.repository == "Qwen/Qwen3-Embedding-4B-GGUF")
        #expect(large.revision == "f4602530db1d980e16da9d7d3a70294cf5c190be")
        #expect(large.fileName == "Qwen3-Embedding-4B-Q4_K_M.gguf")
        #expect(large.sizeBytes == 2_496_703_776)
        #expect(large.sha256 == "2b0cf8f17b4c723c27303015383c27ec4bf2d8314bb677d05e920dd70bb0f16b")
        #expect(large.dimensions == 2_560)
        #expect(large.downloadURL.absoluteString
            == "https://huggingface.co/Qwen/Qwen3-Embedding-4B-GGUF/resolve/f4602530db1d980e16da9d7d3a70294cf5c190be/Qwen3-Embedding-4B-Q4_K_M.gguf")
        #expect(large.vectorModelID == "Qwen/Qwen3-Embedding-4B-GGUF@f4602530db1d/Qwen3-Embedding-4B-Q4_K_M.gguf")

        let small = try #require(LocalEmbeddingCatalog.model(id: " qwen3-embedding-0.6b "))
        #expect(small.repository == "Qwen/Qwen3-Embedding-0.6B-GGUF")
        #expect(small.revision == "370f27d7550e0def9b39c1f16d3fbaa13aa67728")
        #expect(small.fileName == "Qwen3-Embedding-0.6B-Q8_0.gguf")
        #expect(small.sizeBytes == 639_150_592)
        #expect(small.sha256 == "06507c7b42688469c4e7298b0a1e16deff06caf291cf0a5b278c308249c3e439")
        #expect(small.dimensions == 1_024)
        #expect(small.downloadURL.absoluteString
            == "https://huggingface.co/Qwen/Qwen3-Embedding-0.6B-GGUF/resolve/370f27d7550e0def9b39c1f16d3fbaa13aa67728/Qwen3-Embedding-0.6B-Q8_0.gguf")

        #expect(LocalEmbeddingCatalog.model(id: "Qwen3-Embedding-4B") == nil)
        #expect(LocalEmbeddingCatalog.model(id: "") == nil)
        #expect(LocalEmbeddingCatalog.model(id: nil) == nil)
    }

    @Test
    func vectorIdentitiesAreDistinctFromOpenRouter() {
        let identities = Set(LocalEmbeddingCatalog.models.map(\.vectorModelID))
        #expect(identities.count == LocalEmbeddingCatalog.models.count)
        #expect(!identities.contains(AgentMemoryEmbeddingSettingsManifest.openRouterEmbeddingsModel))
        #expect(!identities.contains("qwen/qwen3-embedding-0.6b"))
    }

    @Test
    func serverArgumentsMatchTheVerifiedFlagsAndKeepTheKeyOutOfArgv() {
        let arguments = LocalEmbeddingServerConfiguration.serverArguments(
            modelPath: "/s/embeddings/models/m.gguf",
            port: 51_234,
            apiKeyFile: "/s/embeddings/runtime/api-key"
        )
        #expect(arguments == [
            "-m", "/s/embeddings/models/m.gguf",
            "--embedding",
            "--pooling", "last",
            "--host", "127.0.0.1",
            "--port", "51234",
            "--api-key-file", "/s/embeddings/runtime/api-key",
            "--sleep-idle-seconds", "600",
            "-c", "8192",
            "-b", "8192",
            "-ub", "8192",
            "-np", "1",
            "--no-webui"
        ])
        #expect(!arguments.contains("--api-key"))
    }

    @Test
    func createdDirectoriesArePrivate() throws {
        #if canImport(Darwin) || canImport(Glibc)
        let support = try makeLocalEmbeddingSupportDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        let layout = LocalEmbeddingLayout(supportDirectory: support)

        try FileManager.default.createDirectory(
            at: layout.modelsDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: NSNumber(value: 0o755)]
        )
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: layout.rootDirectory.path)
        try layout.createDirectories()

        for directory in [layout.rootDirectory, layout.llamaCppDirectory, layout.modelsDirectory, layout.runtimeDirectory] {
            #expect(try localEmbeddingPOSIXMode(directory) == 0o700)
        }
        #else
        return
        #endif
    }

    @Test
    func installationNeedsAnExecutableServerAndAModelOfTheCatalogSize() throws {
        let support = try makeLocalEmbeddingSupportDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        let layout = LocalEmbeddingLayout(supportDirectory: support)
        let model = localEmbeddingTestModel

        #expect(!layout.isInstalled(model: model))
        try installLocalEmbedding(model, in: layout)
        #expect(layout.isServerBinaryInstalled())
        #expect(layout.isModelInstalled(model))
        #expect(layout.isInstalled(model: model))

        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o644)],
            ofItemAtPath: layout.serverBinaryURL().path
        )
        #expect(!layout.isServerBinaryInstalled())

        let otherRelease = LlamaCppRelease(
            tag: "v9.9.9",
            commit: String(repeating: "a", count: 40),
            repositoryURL: LocalEmbeddingCatalog.llamaCpp.repositoryURL
        )
        #expect(!layout.isServerBinaryInstalled(for: otherRelease))
    }

    // MARK: - Symbolic links below the support directory

    /// Installs the test model, then moves the directory at `linked` elsewhere
    /// and leaves a symbolic link to it in its place, so every file is still
    /// reachable through the link.
    private static func installBehindALink(_ linked: URL, in support: URL) throws -> LocalEmbeddingLayout {
        let layout = LocalEmbeddingLayout(supportDirectory: support)
        try installLocalEmbedding(localEmbeddingTestModel, in: layout)
        let moved = support.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.moveItem(at: linked, to: moved)
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: moved)
        return layout
    }

    @Test
    func aLinkedEmbeddingsDirectoryIsRefusedByEveryCreation() throws {
        let support = try makeLocalEmbeddingSupportDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        let layout = try Self.installBehindALink(LocalEmbeddingLayout(supportDirectory: support).rootDirectory, in: support)
        let model = localEmbeddingTestModel

        #expect(!layout.isInstalled(model: model))
        #expect(throws: LocalEmbeddingServerError.unsafePath(layout.rootDirectory.path)) {
            try layout.createDirectories()
        }
        #expect(throws: LocalEmbeddingServerError.unsafePath(layout.rootDirectory.path)) {
            try layout.createRuntimeDirectories()
        }
        #expect(throws: LocalEmbeddingServerError.unsafePath(layout.rootDirectory.path)) {
            try layout.createPrivateDirectoryChain(to: layout.modelDirectory(for: model))
        }
    }
}
