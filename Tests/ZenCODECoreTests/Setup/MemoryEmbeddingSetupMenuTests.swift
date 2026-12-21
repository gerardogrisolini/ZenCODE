//
//  MemoryEmbeddingSetupMenuTests.swift
//  ZenCODE
//
//  The entries and the default of the "Memory embeddings" menu of zen --setup,
//  and what the setup summary shows for a value read from settings.json. Pure
//  menu construction: no prompt, no network and no file.
//

import Foundation
import Testing
import ZenCODERuntime
@testable import ZenCODECore

@Suite
struct MemoryEmbeddingSetupMenuTests {
    private typealias Runner = ZenCODESetupRunner

    private static let endpoint = "https://embeddings.example.test/v1/embeddings"

    private static let openRouterProposal = Runner.MemoryEmbeddingOpenRouterProposal(
        endpoint: AgentMemoryEmbeddingSettingsManifest.openRouterEmbeddingsEndpoint,
        model: AgentMemoryEmbeddingSettingsManifest.openRouterEmbeddingsModel,
        providerID: "openrouter"
    )

    /// The `memoryEmbedding` value of a `settings.json` that carries `json`.
    private static func decodedSettings(_ json: String) throws -> AgentMemoryEmbeddingSettingsManifest {
        try JSONDecoder().decode(AgentMemoryEmbeddingSettingsManifest.self, from: Data(json.utf8))
    }

    @Test
    func withoutSettingsTheMenuOffersBM25AndTheEndpointAndPreselectsBM25() {
        let menu = Runner.memoryEmbeddingSetupMenu(
            existingSettings: nil,
            openRouterProposal: nil
        )

        #expect(menu.items.map(\.value) == [.bm25Only, .configureEndpoint])
        #expect(menu.items.map(\.title) == ["Use BM25 only", "Add embedding endpoint"])
        #expect(menu.defaultChoice == .bm25Only)
    }

    @Test
    func theOpenRouterProposalComesSecondAndLeavesTheDefaultAlone() {
        let menu = Runner.memoryEmbeddingSetupMenu(
            existingSettings: nil,
            openRouterProposal: Self.openRouterProposal
        )

        #expect(menu.items.map(\.value) == [.bm25Only, .openRouter, .configureEndpoint])
        #expect(menu.items[1].title == "Use OpenRouter embeddings")
        #expect(menu.defaultChoice == .bm25Only)
    }

    @Test
    func withAnEndpointTheMenuEndsWithRemoveAndPreselectsTheEndpoint() {
        let settings = AgentMemoryEmbeddingSettingsManifest(endpoint: Self.endpoint)

        let menu = Runner.memoryEmbeddingSetupMenu(
            existingSettings: settings,
            openRouterProposal: nil
        )

        #expect(menu.items.map(\.value) == [.bm25Only, .configureEndpoint, .removeConfiguration])
        #expect(menu.items[1].title == "Change embedding endpoint")
        #expect(menu.items[1].detail == Self.endpoint)
        #expect(menu.defaultChoice == .configureEndpoint)

        let withProposal = Runner.memoryEmbeddingSetupMenu(
            existingSettings: settings,
            openRouterProposal: Self.openRouterProposal
        )
        #expect(
            withProposal.items.map(\.value)
                == [.bm25Only, .openRouter, .configureEndpoint, .removeConfiguration]
        )
        #expect(withProposal.defaultChoice == .configureEndpoint)
    }

    @Test
    func aValueDecodedFromTheLocalKeyIsShownAsBM25OnlyWithTheMenuOfNoEndpoint() throws {
        let settings = try Self.decodedSettings(#"{"local":{"model":"qwen3-embedding-4b"}}"#)

        let menu = Runner.memoryEmbeddingSetupMenu(
            existingSettings: settings,
            openRouterProposal: nil
        )
        let reference = Runner.memoryEmbeddingSetupMenu(
            existingSettings: nil,
            openRouterProposal: nil
        )

        #expect(menu.items.map(\.value) == [.bm25Only, .configureEndpoint])
        #expect(menu.items.map(\.title) == reference.items.map(\.title))
        #expect(menu.defaultChoice == .bm25Only)

        let manifest = AgentSettingsManifest(models: [], memoryEmbedding: settings)
        #expect(Runner.memoryEmbeddingSetupDetail(manifest) == "BM25 only")
    }
}
