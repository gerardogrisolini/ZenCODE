//
//  LocalEmbeddingSettingsTests.swift
//  ZenCODE
//
//  The additive `memoryEmbedding.local` state and its resolution.
//

import Foundation
@testable import ZenCODERuntime
import Testing

@Suite
struct LocalEmbeddingSettingsTests {
    private static func canonicalJSON(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private static func decodeSettings(_ json: String) throws -> AgentSettingsManifest {
        try JSONDecoder().decode(AgentSettingsManifest.self, from: Data(json.utf8))
    }

    // MARK: - Persisted format

    @Test
    func localStateEncodesAsLocalModelObjectOnly() throws {
        let value = AgentMemoryEmbeddingSettingsManifest(
            local: AgentMemoryEmbeddingLocalSettingsManifest(model: "qwen3-embedding-4b")
        )
        #expect(try Self.canonicalJSON(value) == #"{"local":{"model":"qwen3-embedding-4b"}}"#)
        #expect(String(decoding: try JSONEncoder().encode(value), as: UTF8.self) == #"{"local":{"model":"qwen3-embedding-4b"}}"#)
        #expect(value.isLocal)
        #expect(value.localModelID == "qwen3-embedding-4b")
        #expect(!value.isConfigured)
        #expect(!value.isExplicitlyDisabled)
        #expect(value.endpoint == nil && value.model == nil && value.providerID == nil)
    }

    @Test
    func localStateDecodesAndRoundTripsThroughSettings() throws {
        let manifest = try Self.decodeSettings(
            #"{"version":15,"models":[],"memoryEmbedding":{"local":{"model":" qwen3-embedding-0.6b "}}}"#
        )
        let embedding = try #require(manifest.memoryEmbedding)
        #expect(embedding.localModelID == "qwen3-embedding-0.6b")
        #expect(manifest.version == AgentSettingsManifest.currentVersion)

        let reencoded = try Self.decodeSettings(
            String(decoding: try AgentSettingsManifestStore.encodedData(for: manifest), as: UTF8.self)
        )
        #expect(reencoded.memoryEmbedding == embedding)
    }

    @Test
    func endpointWinsOverLocalAsOlderReleasesRead() throws {
        let manifest = try Self.decodeSettings(
            #"{"version":15,"models":[],"memoryEmbedding":{"endpoint":"https://e.example.test/v1/embeddings","local":{"model":"qwen3-embedding-4b"}}}"#
        )
        let embedding = try #require(manifest.memoryEmbedding)
        #expect(embedding.endpoint == "https://e.example.test/v1/embeddings")
        #expect(embedding.local == nil)
        #expect(!embedding.isLocal)
        #expect(try Self.canonicalJSON(embedding) == #"{"endpoint":"https:\/\/e.example.test\/v1\/embeddings"}"#)
    }

    @Test(arguments: [
        #"{"local":{"model":"   "}}"#,
        #"{"local":{}}"#,
        #"{"local":"qwen3-embedding-4b"}"#,
        #"{"local":{"model":4}}"#
    ])
    func malformedLocalDecodesAsDisabledWithoutFailing(_ json: String) throws {
        let decoded = try JSONDecoder().decode(AgentMemoryEmbeddingSettingsManifest.self, from: Data(json.utf8))
        #expect(decoded == .disabled)
        #expect(decoded.isExplicitlyDisabled)
        #expect(try Self.canonicalJSON(decoded) == "{}")
    }

    @Test
    func unknownLocalModelIsKept() throws {
        let manifest = try Self.decodeSettings(
            #"{"version":15,"models":[],"memoryEmbedding":{"local":{"model":"future-embedding-9b"}}}"#
        )
        #expect(manifest.memoryEmbedding?.localModelID == "future-embedding-9b")
        #expect(try Self.canonicalJSON(try #require(manifest.memoryEmbedding)) == #"{"local":{"model":"future-embedding-9b"}}"#)
    }

    // MARK: - Resolver

    @Test
    func installedLocalModelResolvesToTheLocalProvider() throws {
        let support = try makeLocalEmbeddingSupportDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        let layout = LocalEmbeddingLayout(supportDirectory: support)
        let model = LocalEmbeddingCatalog.qwen3Embedding0_6B
        try installLocalEmbedding(model, in: layout)

        let manifest = AgentSettingsManifest(
            models: [],
            memoryEmbedding: AgentMemoryEmbeddingSettingsManifest(
                local: AgentMemoryEmbeddingLocalSettingsManifest(model: model.id)
            )
        )
        let provider = try #require(
            MemoryEmbedding.provider(manifest: manifest, environment: [:], localLayout: layout)
                as? LocalLlamaEmbeddingProvider
        )
        #expect(provider.model == model)
        #expect(provider.modelID == "Qwen/Qwen3-Embedding-0.6B-GGUF@370f27d7550e/Qwen3-Embedding-0.6B-Q8_0.gguf")
        // Resolution starts nothing and writes nothing.
        #expect(!FileManager.default.fileExists(atPath: layout.runtimeDirectory.path))
    }

    @Test
    func localWithoutInstallationOrWithUnknownModelIsBM25WithoutEnvironmentFallback() throws {
        let support = try makeLocalEmbeddingSupportDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        let layout = LocalEmbeddingLayout(supportDirectory: support)
        let environment = [MemoryEmbedding.environmentEndpointKey: "https://env.example.test/v1/embeddings"]
        let model = LocalEmbeddingCatalog.qwen3Embedding0_6B

        func resolve(_ id: String) -> (any EmbeddingProvider)? {
            MemoryEmbedding.provider(
                manifest: AgentSettingsManifest(
                    models: [],
                    memoryEmbedding: AgentMemoryEmbeddingSettingsManifest(
                        local: AgentMemoryEmbeddingLocalSettingsManifest(model: id)
                    )
                ),
                environment: environment,
                localLayout: layout
            )
        }

        #expect(resolve(model.id) == nil)
        try installLocalEmbedding(model, in: layout, binary: false)
        #expect(resolve(model.id) == nil)
        try FileManager.default.removeItem(at: layout.modelFileURL(for: model))
        try installLocalEmbedding(model, in: layout, modelFile: false)
        #expect(resolve(model.id) == nil)
        try installLocalEmbedding(model, in: layout)
        #expect(resolve(model.id) != nil)
        #expect(resolve("future-embedding-9b") == nil)
    }
}
