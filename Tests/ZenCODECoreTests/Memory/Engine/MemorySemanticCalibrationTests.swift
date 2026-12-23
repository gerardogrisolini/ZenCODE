//
//  MemorySemanticCalibrationTests.swift
//  ZenCODE
//

import Testing
@testable import ZenCODERuntime

struct MemorySemanticCalibrationTests {
    private struct Embedder: EmbeddingProvider {
        let modelID: String
        func embed(_ text: String) async throws -> [Float] { [1, 0] }
    }

    private static let fourB = "qwen/qwen3-embedding-4b"

    // At cosine 0.50 a lexical match passes the 8B support floor, but not
    // the 4B one. It must remain available to an explicit search in both.
    @Test(arguments: [fourB, "qwen/qwen3-embedding-8b", "uncalibrated"])
    func onlyTheCalibratedModelChangesSelection(model: String) async throws {
        var graph = MemoryGraph()
        graph.addMemory(EngineMemoryEntry(
            id: "lock", category: .fact, content: "flock notes",
            embedding: [0.5, Float(0.75).squareRoot()], embeddingModel: model
        ))
        let engine = MemoryEngine(graph: graph, embedder: Embedder(modelID: model), selector: ScoreThresholdMemorySelector())
        let result = try await engine.searchReadOnlyDetailed("explain flock", scope: .all, graph: graph)
        #expect(result.candidates.map(\.memory.id) == ["lock"])
        #expect(result.selected.isEmpty == (model == Self.fourB))
        let single = try await engine.searchReadOnlyDetailed(" flock  ", scope: .all, graph: graph)
        #expect(single.selected.map(\.memory.id) == ["lock"])
        let local = try await engine.lexicalContextReadOnly(for: "explain flock", scope: .all, graph: graph)
        #expect(local.contains("flock notes"))
    }

    @Test func fourBRequiresStrongSemanticSupportEvenWithoutSharedWords() async throws {
        var graph = MemoryGraph()
        for (id, vector) in [("weak", [Float(0.5), 0.866]), ("strong", [Float(0.6), 0.8])] {
            graph.addMemory(EngineMemoryEntry(
                id: id, category: .fact, content: "other topic", embedding: vector, embeddingModel: Self.fourB
            ))
        }
        let engine = MemoryEngine(graph: graph, embedder: Embedder(modelID: Self.fourB))
        let result = try await engine.retrieveAndSelect("no overlap", scope: .all)
        #expect(result.candidates.count == 2)
        #expect(result.selected.map(\.memory.id) == ["strong"])
    }

    @Test func explicitThresholdsAndDisabledModelsAreRespected() {
        let model = " QWEN/QWEN3-EMBEDDING-4B "
        var config = MemoryEngineConfiguration()
        #expect(config.recallCosineThresholds(for: model, prompt: "two words").lexicalSupport == 0.55)
        config.recallLexicalSupportMinimumSimilarity = 0.32
        #expect(config.recallCosineThresholds(for: model, prompt: "two words").lexicalSupport == 0.32)
        config.recallSemanticThresholdModels = []
        let disabled = config.recallCosineThresholds(for: model, prompt: "two words")
        #expect(disabled.semantic == nil)
        #expect(disabled.lexicalSupport == nil)
    }
}
