//
//  MemoryEmbeddingSettingsCompatibilityTests.swift
//  ZenCODE
//
//  Characterization of the persisted `memoryEmbedding` states that existed
//  before the local option: absent, disabled, endpoint-only and the OpenRouter
//  preset must keep decoding and re-encoding identically.
//
//  The settings store encodes with `.prettyPrinted` and no `.sortedKeys`, so
//  the key order of `settings.json` already varies between processes. Byte
//  identity is therefore asserted on the canonical (`.sortedKeys`) encoding,
//  and the store's own output is compared as parsed JSON.
//

import Foundation
@testable import ZenCODERuntime
import Testing

@Suite
struct MemoryEmbeddingSettingsCompatibilityTests {
    private static let endpointOnlyJSON = #"{"endpoint":"https:\/\/embeddings.example.test\/v1\/embeddings"}"#
    private static let openRouterJSON = #"{"endpoint":"https:\/\/openrouter.ai\/api\/v1\/embeddings","model":"qwen\/qwen3-embedding-4b","providerID":"openrouter"}"#

    private static let absentSettingsJSON = """
    {
      "models" : [

      ],
      "version" : 15
    }
    """

    private static let disabledSettingsJSON = """
    {
      "memoryEmbedding" : {

      },
      "models" : [

      ],
      "version" : 15
    }
    """

    private static let endpointSettingsJSON = """
    {
      "memoryEmbedding" : {
        "endpoint" : "https:\\/\\/embeddings.example.test\\/v1\\/embeddings"
      },
      "models" : [

      ],
      "version" : 15
    }
    """

    private static let openRouterSettingsJSON = """
    {
      "memoryEmbedding" : {
        "endpoint" : "https:\\/\\/openrouter.ai\\/api\\/v1\\/embeddings",
        "model" : "qwen\\/qwen3-embedding-4b",
        "providerID" : "openrouter"
      },
      "models" : [

      ],
      "version" : 15
    }
    """

    private static func canonicalEncoder(pretty: Bool) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        return encoder
    }

    private static func canonicalString(_ value: some Encodable, pretty: Bool = false) throws -> String {
        String(decoding: try canonicalEncoder(pretty: pretty).encode(value), as: UTF8.self)
    }

    // MARK: - Embedding value

    @Test
    func endpointOnlyValueRoundTripsByteIdentically() throws {
        let decoded = try JSONDecoder().decode(
            AgentMemoryEmbeddingSettingsManifest.self,
            from: Data(Self.endpointOnlyJSON.utf8)
        )
        #expect(decoded.endpoint == "https://embeddings.example.test/v1/embeddings")
        #expect(decoded.model == nil && decoded.providerID == nil)
        #expect(decoded.isConfigured)
        #expect(!decoded.isExplicitlyDisabled)
        #expect(try Self.canonicalString(decoded) == Self.endpointOnlyJSON)
        // A single key has one order only: the store's encoder agrees.
        #expect(String(decoding: try JSONEncoder().encode(decoded), as: UTF8.self) == Self.endpointOnlyJSON)

        let built = AgentMemoryEmbeddingSettingsManifest(endpoint: "https://embeddings.example.test/v1/embeddings")
        #expect(built == decoded)
        #expect(try Self.canonicalString(built) == Self.endpointOnlyJSON)
    }

    @Test
    func openRouterPresetRoundTripsByteIdentically() throws {
        let decoded = try JSONDecoder().decode(
            AgentMemoryEmbeddingSettingsManifest.self,
            from: Data(Self.openRouterJSON.utf8)
        )
        #expect(decoded.endpoint == AgentMemoryEmbeddingSettingsManifest.openRouterEmbeddingsEndpoint)
        #expect(decoded.model == AgentMemoryEmbeddingSettingsManifest.openRouterEmbeddingsModel)
        #expect(decoded.providerID == "openrouter")
        #expect(try Self.canonicalString(decoded) == Self.openRouterJSON)

        let built = AgentMemoryEmbeddingSettingsManifest(
            endpoint: AgentMemoryEmbeddingSettingsManifest.openRouterEmbeddingsEndpoint,
            model: AgentMemoryEmbeddingSettingsManifest.openRouterEmbeddingsModel,
            providerID: "openrouter"
        )
        #expect(built == decoded)
        #expect(try Self.canonicalString(built) == Self.openRouterJSON)
    }

    @Test
    func invalidEndpointStillFailsDecoding() {
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(
                AgentMemoryEmbeddingSettingsManifest.self,
                from: Data(#"{"endpoint":"ftp://example.test"}"#.utf8)
            )
        }
    }

    // MARK: - settings.json

    @Test(arguments: [
        absentSettingsJSON,
        disabledSettingsJSON,
        endpointSettingsJSON,
        openRouterSettingsJSON
    ])
    func settingsFileRoundTripsIdentically(_ golden: String) throws {
        let manifest = try JSONDecoder().decode(AgentSettingsManifest.self, from: Data(golden.utf8))
        #expect(try Self.canonicalString(manifest, pretty: true) == golden)

        let stored = try AgentSettingsManifestStore.encodedData(for: manifest)
        let storedObject = try #require(JSONSerialization.jsonObject(with: stored) as? NSDictionary)
        let goldenObject = try #require(JSONSerialization.jsonObject(with: Data(golden.utf8)) as? NSDictionary)
        #expect(storedObject == goldenObject)
    }

    // MARK: - Resolver

    @Test
    func resolverKeepsTheExistingPrecedence() throws {
        let environment = [MemoryEmbedding.environmentEndpointKey: "https://env.example.test/v1/embeddings"]

        // Absent field: legacy environment fallback.
        let absent = AgentSettingsManifest(models: [])
        let fromEnvironment = try #require(MemoryEmbedding.provider(manifest: absent, environment: environment))
        #expect(fromEnvironment.modelID == OpenAICompatibleEmbeddingProvider.endpointModelID(
            for: try #require(URL(string: "https://env.example.test/v1/embeddings"))
        ))
        #expect(MemoryEmbedding.provider(manifest: absent, environment: [:]) == nil)
        #expect(MemoryEmbedding.provider(manifest: nil, environment: [:]) == nil)

        // Explicitly disabled: no provider, no environment fallback.
        let disabled = AgentSettingsManifest(models: [], memoryEmbedding: .disabled)
        #expect(MemoryEmbedding.provider(manifest: disabled, environment: environment) == nil)

        // Endpoint: OpenAI-compatible provider, model as identity when present.
        let endpoint = AgentSettingsManifest(
            models: [],
            memoryEmbedding: AgentMemoryEmbeddingSettingsManifest(
                endpoint: "https://embeddings.example.test/v1/embeddings",
                model: "text-embedding-3-small"
            )
        )
        let remote = try #require(
            MemoryEmbedding.provider(manifest: endpoint, environment: environment) as? OpenAICompatibleEmbeddingProvider
        )
        #expect(remote.modelID == "text-embedding-3-small")
        #expect(remote.endpoint.absoluteString == "https://embeddings.example.test/v1/embeddings")
        #expect(remote.apiKey == nil)
    }
}
