//
//  MemoryEmbeddingLocalMenuTests.swift
//  ZenCODE
//
//  The "Use local embeddings" entry of the Memory embeddings menu: the choice
//  that stages the model once it is ready. No build, download or process.
//

import Testing
import ZenCODERuntime
@testable import ZenCODECore

@Suite
struct MemoryEmbeddingLocalMenuTests {
    private typealias Runner = ZenCODESetupRunner

    @Test
    func theLocalChoiceStagesTheModelOnceItIsReady() async throws {
        let fixture = try LocalEmbeddingSetupFixture()
        defer { fixture.cleanUp() }
        let options = fixture.options(modelID: "qwen3-embedding-0.6b")
        var offered: [[Runner.MemoryEmbeddingSetupChoice]] = []

        let selection = try await Runner.promptMemoryEmbeddingSettings(
            existingSettings: nil,
            openRouterProposal: nil,
            selectChoice: { title, items, _ in
                #expect(title == "Memory embeddings")
                offered.append(items.map(\.value))
                return .local
            },
            localEmbeddings: options
        )

        #expect(selection == Runner.MemoryEmbeddingSetupSelection(endpoint: nil, localModelID: "qwen3-embedding-0.6b"))
        #expect(offered == [[.bm25Only, .local, .configureEndpoint]])
        #expect(fixture.layout.isInstalled(model: LocalEmbeddingCatalog.qwen3Embedding0_6B))
    }
}
