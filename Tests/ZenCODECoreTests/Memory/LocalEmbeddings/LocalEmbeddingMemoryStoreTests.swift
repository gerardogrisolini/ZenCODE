//
//  LocalEmbeddingMemoryStoreTests.swift
//  ZenCODE
//
//  The memory store around a local embedding model: the bounded wait of the
//  memory tools for a server that is still starting (and the unbounded one of
//  recall), and Graph hygiene, which keeps the vectors of a configured local
//  model whose files are not installed. No process is started.
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODERuntime

/// Records, for every text it embeds, the startup wait limit bound for the
/// calling task.
private final class StartupWaitRecordingProvider: EmbeddingProvider, Sendable {
    let modelID = "recording-model"
    private let limits = Mutex<[String: Duration?]>([:])

    func embed(_ text: String) async throws -> [Float] {
        let limit = LocalLlamaEmbeddingProvider.startupWaitLimit
        limits.withLock { $0[text] = limit }
        return [1, 0, 0, Float(text.utf8.count % 7)]
    }

    func limit(for text: String) -> Duration?? {
        limits.withLock { limits in
            limits[text] ?? limits.first { $0.key.contains(text) }?.value
        }
    }
}

/// Embeds every text with a constant vector of `modelID`.
private struct ConstantProvider: EmbeddingProvider {
    let modelID: String

    func embed(_ text: String) async throws -> [Float] {
        [0.5, 0.5, 0.5, 0.5]
    }
}

@Suite
struct LocalEmbeddingMemoryStoreTests {
    private static func graphURL(in workspace: MemoryTestWorkspace) -> URL {
        workspace.rootURL
            .appendingPathComponent("graph", isDirectory: true)
            .appendingPathComponent("memory.graph.json")
    }

    // MARK: - Bounded wait of the memory tools (M3)

    @Test
    func memoryToolsBoundTheWaitForAStartingServerAndRecallDoesNot() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        let provider = StartupWaitRecordingProvider()
        let store = try await MemoryEmbedding.withProvider(provider) {
            try await MemoryGraphStore.open(graphURL: Self.graphURL(in: workspace))
        }
        let bound = MemoryGraphStore.embeddingStartupWaitLimit
        #expect(bound == .seconds(30))

        // memory.write
        let written = try await store.writeDetailed(content: "Summary: written", category: .fact, tags: []).entry
        #expect(provider.limit(for: "Summary: written") == .some(bound))
        // memory.update
        _ = try await store.update(
            id: written.id,
            content: "Summary: updated",
            tags: nil,
            updatedAt: Date(),
            timeZone: TimeZone(identifier: "UTC")!
        )
        #expect(provider.limit(for: "Summary: updated") == .some(bound))
        // memory.search
        _ = try await store.search(query: "search query", includeArchived: false, limit: 5)
        #expect(provider.limit(for: "search query") == .some(bound))
        // memory.restore: the restored entry lost its vector to another model.
        let other = try await MemoryEmbedding.withProvider(ConstantProvider(modelID: "another-model")) {
            try await MemoryGraphStore.open(graphURL: Self.graphURL(in: workspace))
        }
        let restoredContent = "Summary: archived and restored"
        let archived = try await other.writeDetailed(content: restoredContent, category: .fact, tags: []).entry
        _ = try await other.setArchived(true, id: archived.id)
        _ = try await store.setArchived(false, id: archived.id)
        #expect(provider.limit(for: restoredContent) == .some(bound))

        // Automatic recall keeps its own deadline: no bound of the start.
        _ = try await store.context(for: "recall prompt")
        #expect(provider.limit(for: "recall prompt") == .some(nil))
        // So does the re-embedding run, which waits for the start it reports.
        let foreignContent = "Summary: embedded by another model"
        _ = try await other.writeDetailed(content: foreignContent, category: .fact, tags: [])
        _ = try await store.reembed(run: MemoryReembeddingRun())
        #expect(provider.limit(for: foreignContent) == .some(nil))
    }

    // MARK: - Graph hygiene with an unavailable local model (M5)

    @Test
    func hygieneKeepsEveryVectorWhileTheConfiguredProviderIsUnavailable() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        let file = Self.graphURL(in: workspace)
        let local = try await MemoryEmbedding.withProvider(ConstantProvider(modelID: "local-model")) {
            try await MemoryGraphStore.open(graphURL: file)
        }
        _ = try await local.writeDetailed(content: "Summary: one", category: .fact, tags: [])
        _ = try await local.writeDetailed(content: "Summary: two", category: .fact, tags: [])
        let hygiene = MemoryCleanupPolicy(graphHygiene: true)

        // The local model is configured but its files are not installed (after
        // a backup import): the store has no provider, and keeps the vectors.
        let engine = await local.engine
        let unavailable = MemoryGraphStore(
            graphURL: file,
            engine: engine,
            embedder: nil,
            keepsVectorsOfUnavailableProvider: true
        )
        #expect(try await unavailable.cleanupPreview(hygiene).clearedEmbeddings == 0)
        #expect(try await unavailable.cleanup(hygiene).clearedEmbeddings == 0)
        #expect(try await JSONMemoryPersistence(url: file).load().memories.values.allSatisfy { $0.embedding != nil })

        // With no provider configured at all, they are cleared as before.
        let none = MemoryGraphStore(graphURL: file, engine: engine, embedder: nil)
        #expect(try await none.cleanupPreview(hygiene).clearedEmbeddings == 2)
    }

    @Test
    func thePlanTouchesNoVectorWhenAskedToKeepThem() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        let file = Self.graphURL(in: workspace)
        let store = try await MemoryEmbedding.withProvider(ConstantProvider(modelID: "model-a")) {
            try await MemoryGraphStore.open(graphURL: file)
        }
        _ = try await store.writeDetailed(content: "Summary: kept", category: .fact, tags: [])
        let graph = await store.engine.snapshot()
        let hygiene = MemoryCleanupPolicy(graphHygiene: true)

        let kept = MemoryCleanup.plan(graph, policy: hygiene, now: Date(), embeddingModel: nil, keepsEveryVector: true)
        #expect(kept.report.clearedEmbeddings == 0)
        #expect(kept.graph.memories.values.allSatisfy { $0.embedding != nil })
        let otherModel = MemoryCleanup.plan(graph, policy: hygiene, now: Date(), embeddingModel: "model-b")
        #expect(otherModel.report.clearedEmbeddings == 1)
        let sameModel = MemoryCleanup.plan(graph, policy: hygiene, now: Date(), embeddingModel: "model-a")
        #expect(sameModel.report.clearedEmbeddings == 0)
    }
}
