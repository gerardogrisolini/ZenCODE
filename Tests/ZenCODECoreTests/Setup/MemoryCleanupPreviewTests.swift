//
//  MemoryCleanupPreviewTests.swift
//  ZenCODECoreTests
//
//  What the Clean memory preview says when Graph hygiene removes embedding
//  vectors: the provider it detected, why the vectors go, and what follows.
//  In-memory synthetic graphs only: nothing is read, written or embedded.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct MemoryCleanupPreviewTests {
    @Test("Without a provider the preview says none is configured and that every vector is removed")
    func noProviderRemovesEveryVector() {
        let result = Self.plan(vectorModels: ["model-a", "model-a", "model-b"], embeddingModel: nil)

        #expect(result.report.clearedEmbeddings == 3)
        #expect(result.report.keptEmbeddings == 0)
        #expect(result.report.embeddingModel == nil)
        #expect(result.graph.memories.values.allSatisfy { $0.embedding == nil })
        #expect(result.text.contains("3 embedding vectors"))
        #expect(result.text.contains("Embedding provider: none configured"))
        #expect(result.text.contains("Without a provider, Graph hygiene removes all 3 embedding vectors."))
        Self.expectConsequences(result.text)
    }

    @Test("With a model, the preview names it and tells the removed vectors from the kept ones")
    func anotherModelRemovesOnlyItsVectors() {
        let result = Self.plan(vectorModels: ["model-a", "model-a", "model-b"], embeddingModel: "model-b")

        #expect(result.report.clearedEmbeddings == 2)
        #expect(result.report.keptEmbeddings == 1)
        #expect(result.report.embeddingModel == "model-b")
        #expect(result.text.contains("Embedding provider: model model-b"))
        #expect(result.text.contains("removes 2 incompatible vectors and keeps 1 matching vector."))
        #expect(!result.text.contains("removes all"))
        Self.expectConsequences(result.text)
    }

    @Test("A provider that matches no vector removes them all, and an endpoint identity is explained")
    func aChangedEndpointRemovesEveryVector() {
        let identity = OpenAICompatibleEmbeddingProvider.endpointModelID(
            for: URL(string: "http://localhost:1/v1/embeddings")!
        )
        let result = Self.plan(vectorModels: ["model-a", "model-a"], embeddingModel: identity)

        #expect(result.report.clearedEmbeddings == 2)
        #expect(result.report.keptEmbeddings == 0)
        #expect(result.text.contains("unnamed model (endpoint identity: \(identity))"))
        #expect(!result.text.contains("localhost"))
        #expect(result.text.contains("No vectors match this model. Graph hygiene removes all 2."))
        Self.expectConsequences(result.text)
    }

    @Test("A plan that removes no vector says nothing about the provider")
    func matchingVectorsAreNotExplained() {
        let result = Self.plan(vectorModels: ["model-a", "model-a"], embeddingModel: "model-a", danglingEdge: true)

        #expect(result.report.clearedEmbeddings == 0)
        #expect(result.report.keptEmbeddings == 2)
        #expect(!result.report.isEmpty)
        #expect(result.text.contains("Graph hygiene:"))
        #expect(!result.text.contains("Embedding provider"))
        #expect(!result.text.contains("Rebuild memory embeddings"))
    }

    // MARK: - Fixtures

    private static func plan(
        vectorModels: [String],
        embeddingModel: String?,
        danglingEdge: Bool = false
    ) -> (graph: MemoryGraph, report: MemoryCleanupReport, text: String) {
        var graph = MemoryGraph()
        for (index, model) in vectorModels.enumerated() {
            var entry = EngineMemoryEntry(id: "entry-\(index)", category: .fact, content: "Entry number \(index)")
            entry.setEmbedding([1, 2, 3], model: model)
            graph.addMemory(entry)
        }
        if danglingEdge {
            graph.edges["gone"] = [MemoryEdge(target: "entry-0", kind: .relatesTo(weight: 0.7))]
        }
        let policy = MemoryCleanupPolicy(graphHygiene: true)
        let plan = MemoryCleanup.plan(graph, policy: policy, now: Date(), embeddingModel: embeddingModel)
        let text = ZenCODESetupRunner.renderMemoryCleanupReport(
            plan.report,
            graphURL: URL(fileURLWithPath: "/nowhere/memory.graph.json"),
            policy: policy
        )
        return (plan.graph, plan.report, text)
    }

    private static func expectConsequences(_ text: String) {
        #expect(text.contains("notes remain searchable by keyword (BM25)"))
        #expect(text.contains("Deselect Graph hygiene to keep the vectors"))
        #expect(text.contains("Rebuild memory embeddings sends note text to the configured provider"))
    }
}
