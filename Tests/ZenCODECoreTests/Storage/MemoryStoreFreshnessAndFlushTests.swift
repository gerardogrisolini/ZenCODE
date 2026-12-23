//
//  MemoryStoreFreshnessAndFlushTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing

private struct FailingReloadPersistence: MemoryReadOnlyReloadPersistence {
    struct LoadFailed: Error {}
    struct Unavailable: Error {}

    func load() async throws -> MemoryGraph { MemoryGraph() }
    func reloadReadOnly() async throws -> MemoryGraph { throw LoadFailed() }
    func save(_ graph: MemoryGraph) async throws {}
    func transaction<T: Sendable>(
        initialGraph: MemoryGraph?,
        _ body: @Sendable (inout MemoryGraph) throws -> T
    ) async throws -> (result: T, graph: MemoryGraph, didChange: Bool) {
        throw Unavailable()
    }
}

@Suite
struct MemoryStoreFreshnessTests {
    @Test
    func entriesSearchAndEntryObserveAnotherEnginesCommittedGraph() async throws {
        try await MemoryEmbedding.withProvider(nil) {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("memory-freshness-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let file = directory.appendingPathComponent("memory.graph.json")

            let writer = try await MemoryEngine.open(persistence: JSONMemoryPersistence(url: file))
            try await writer.remember("writers isolate mutable state", id: "writer")
            let reader = try await MemoryEngine.open(persistence: JSONMemoryPersistence(url: file))
            let store = MemoryGraphStore(graphURL: file, engine: reader, embedder: nil)
            try await writer.remember("reader fact committed later", id: "later")

            let entries = try await store.entries(includeArchived: false, offset: 0, limit: 50, filter: .none)
            #expect(Set(entries.map(\.id)) == ["writer", "later"])
            #expect(try await store.entry(id: "later")?.content == "reader fact committed later")
            let hits = try await store.search(query: "reader fact", includeArchived: false, limit: 10)
            #expect(hits.contains { $0.id == "later" })
        }
    }

    @Test
    func updateFindsAnEntryAnotherStoreCreatedAfterThisOneWasOpened() async throws {
        try await MemoryEmbedding.withProvider(nil) {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("memory-update-freshness-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let file = directory.appendingPathComponent("memory.graph.json")

            // Two stores on one file stand for two zen processes; B is opened
            // before A writes, so its live graph never contains the entry.
            let storeA = try await MemoryGraphStore.open(graphURL: file)
            let storeB = try await MemoryGraphStore.open(graphURL: file)
            let created = try await storeA.writeDetailed(content: "Summary: created by A", category: .fact, tags: []).entry

            let updated = try await storeB.update(
                id: created.id,
                content: "Summary: updated by B",
                tags: nil,
                updatedAt: Date(),
                timeZone: .current
            )

            #expect(updated.id == created.id)
            #expect(updated.content.contains("updated by B"))
            #expect(try await storeA.entry(id: created.id)?.content == updated.content)
            #expect(try await JSONMemoryPersistence(url: file).load().memories[created.id]?.content == updated.content)
        }
    }

    /// The local snapshot of B still shows the entry as active: only the
    /// durable graph can tell that A archived or deleted it.
    @Test(arguments: [true, false])
    func writeStoresAgainAFactAnotherStoreArchivedOrDeleted(archives: Bool) async throws {
        try await MemoryEmbedding.withProvider(nil) {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("memory-write-freshness-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let file = directory.appendingPathComponent("memory.graph.json")
            let content = "Summary: a fact another process retired"

            let storeA = try await MemoryGraphStore.open(graphURL: file)
            let original = try await storeA.writeDetailed(content: content, category: .fact, tags: []).entry
            let storeB = try await MemoryGraphStore.open(graphURL: file)
            if archives {
                _ = try await storeA.setArchived(true, id: original.id)
            } else {
                try await storeA.delete(id: original.id)
            }

            let rewritten = try await storeB.writeDetailed(content: content, category: .fact, tags: [])

            #expect(rewritten.created)
            #expect(rewritten.entry.id != original.id)
            let durable = try await JSONMemoryPersistence(url: file).load().memories
            #expect(durable[rewritten.entry.id]?.active == true)
            #expect(durable[original.id]?.active == (archives ? false : nil))
        }
    }

    @Test
    func writeReusesAnActiveDuplicateAsTheDurableGraphHoldsIt() async throws {
        try await MemoryEmbedding.withProvider(nil) {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("memory-write-duplicate-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let file = directory.appendingPathComponent("memory.graph.json")
            let content = "Summary: a fact both processes keep"

            let storeA = try await MemoryGraphStore.open(graphURL: file)
            let original = try await storeA.writeDetailed(content: content, category: .fact, tags: []).entry
            let storeB = try await MemoryGraphStore.open(graphURL: file)
            // Archived and restored by A: active again, with a later change.
            _ = try await storeA.setArchived(true, id: original.id)
            let restored = try await storeA.setArchived(false, id: original.id)

            let duplicate = try await storeB.writeDetailed(content: content, category: .fact, tags: [])

            #expect(!duplicate.created)
            #expect(duplicate.entry.id == original.id)
            #expect(abs(duplicate.entry.updatedAt.timeIntervalSince(restored.updatedAt)) < 0.01)
            #expect(try await JSONMemoryPersistence(url: file).load().memories.count == 1)
        }
    }

    /// An unreadable graph must fail the write: the local copy cannot tell
    /// whether the duplicate it holds is still active.
    @Test
    func writeDoesNotReportALocalDuplicateWhenTheDurableGraphCannotBeRead() async throws {
        let content = "Summary: a fact only the local copy shows"
        var seeded = MemoryGraph()
        seeded.addMemory(EngineMemoryEntry(id: "local", category: .fact, content: content))
        let store = MemoryGraphStore(
            graphURL: URL(fileURLWithPath: "/unused"),
            engine: MemoryEngine(graph: seeded, persistence: FailingReloadPersistence()),
            embedder: nil
        )

        await #expect(throws: FailingReloadPersistence.Unavailable.self) {
            _ = try await store.writeDetailed(content: content, category: .fact, tags: [])
        }
    }

    @Test
    func ordinaryReloadFailureFallsBackToLocalGraph() async throws {
        var seeded = MemoryGraph()
        seeded.addMemory(EngineMemoryEntry(id: "local", category: .fact, content: "local fact survives"))
        let cleanEngine = MemoryEngine(graph: seeded, persistence: FailingReloadPersistence())
        let store = MemoryGraphStore(graphURL: URL(fileURLWithPath: "/unused"), engine: cleanEngine, embedder: nil)
        #expect(try await store.entries(includeArchived: false, offset: 0, limit: 10, filter: .none).map(\.id) == ["local"])
    }

    @Test
    func futureVersionIsNotHiddenByLocalFallback() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("memory-future-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("memory.graph.json")
        let persistence = JSONMemoryPersistence(url: file)
        try await persistence.save(MemoryGraph())
        let engine = try await MemoryEngine.open(persistence: persistence)
        let store = MemoryGraphStore(graphURL: file, engine: engine, embedder: nil)
        try "{\"graph_version\":999999}".write(to: file, atomically: true, encoding: .utf8)

        await #expect(throws: MemoryPersistenceError.unsupportedGraphVersion(999999)) {
            _ = try await store.entries(includeArchived: false, offset: 0, limit: 10, filter: .none)
        }
    }
}

@Suite
struct MemoryGraphStoreRegistryFlushAllTests {
    @Test
    func flushAllPersistsOnlyPendingMaintenanceAndIsIdempotent() async throws {
        try await MemoryEmbedding.withProvider(nil) {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("memory-flush-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let workspace = directory.appendingPathComponent("workspace", isDirectory: true)
            let graphURL = directory.appendingPathComponent("memory.graph.json")
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            var graph = MemoryGraph()
            graph.addMemory(EngineMemoryEntry(id: "seed", category: .fact, content: "flush durability boundary"))
            try await JSONMemoryPersistence(url: graphURL).save(graph)

            let registry = MemoryGraphStoreRegistry()
            let store = try await registry.store(graphURL: graphURL)
            _ = try await store.context(for: "flush durability")
            #expect(try await JSONMemoryPersistence(url: graphURL).reloadReadOnly().metadata.retrievalCount == 0)
            try await registry.flushAll()
            #expect(try await JSONMemoryPersistence(url: graphURL).reloadReadOnly().metadata.retrievalCount > 0)
            let bytes = try Data(contentsOf: graphURL)
            try await registry.flushAll()
            #expect(try Data(contentsOf: graphURL) == bytes)
        }
    }
}
