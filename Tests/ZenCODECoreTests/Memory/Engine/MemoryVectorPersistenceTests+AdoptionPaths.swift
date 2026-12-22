//
//  MemoryVectorPersistenceTests+AdoptionPaths.swift
//  ZenCODECoreTests (memory engine)
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

extension MemoryVectorPersistenceTests {
    // MARK: - Adoption paths

    /// Every store path that changes vectors leaves the engine, its reload
    /// cache and the files in agreement, and returns entries holding exactly
    /// the stored vector.
    @Test func everyStorePathLeavesTheEngineEqualToTheDecodedFiles() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        let file = workspace.rootURL.appendingPathComponent("graph", isDirectory: true)
            .appendingPathComponent("memory.graph.json")
        let provider = FineGrainedEmbeddingProvider(modelID: "fine-a")
        let store = try await MemoryEmbedding.withProvider(provider) {
            try await MemoryGraphStore.open(graphURL: file)
        }
        func expectStored(_ entry: GraphEntry, sourceLocation: SourceLocation = #_sourceLocation) async throws {
            let decoded = try await JSONMemoryPersistence(url: file).load().memories[entry.id]
            #expect(entry == decoded, sourceLocation: sourceLocation)
            #expect(entry == (await store.engine.snapshot().memories[entry.id]), sourceLocation: sourceLocation)
        }

        // write (writeDetailed)
        let written = try await store.writeDetailed(content: "Summary: written entry", category: .fact, tags: ["w"]).entry
        #expect(written.embedding?.count == 6)
        try await expectStored(written)
        try await Self.expectCoherent(store.engine, file: file)
        let other = try await store.writeDetailed(content: "Summary: another entry", category: .fact, tags: ["o"]).entry

        // update
        let updated = try await store.update(
            id: written.id, content: "Summary: written entry, updated", tags: nil,
            updatedAt: Date(), timeZone: TimeZone(identifier: "UTC")!
        )
        #expect(updated.embedding != written.embedding)
        try await expectStored(updated)
        try await Self.expectCoherent(store.engine, file: file)

        // archive, re-embedding run (clears the archived vector), restore
        _ = try await store.setArchived(true, id: other.id)
        _ = try await store.reembed(run: MemoryReembeddingRun())
        #expect(try await JSONMemoryPersistence(url: file).load().memories[other.id]?.embedding == nil)
        let restored = try await store.setArchived(false, id: other.id)
        #expect(restored.embedding?.count == 6)
        try await expectStored(restored)
        try await Self.expectCoherent(store.engine, file: file)

        // recall maintenance replayed by a flush
        for _ in 0..<3 { _ = try await store.context(for: "written entry updated") }
        try await store.engine.flushRecallMaintenance()
        try await Self.expectCoherent(store.engine, file: file)

        // re-embedding blocks with another model, on a second store of the file
        let reembedder = try await MemoryEmbedding.withProvider(FineGrainedEmbeddingProvider(modelID: "fine-b", dimensions: 5)) {
            try await MemoryGraphStore.open(graphURL: file)
        }
        let summary = try await reembedder.reembed(run: MemoryReembeddingRun())
        #expect(summary.embedded == 2)
        try await Self.expectCoherent(reembedder.engine, file: file)
        #expect(try await JSONMemoryPersistence(url: file).load().memories.values.allSatisfy { $0.embedding?.count == 5 })

        // cleanup, which also writes the backup pair
        _ = try await reembedder.setArchived(true, id: other.id)
        _ = try await reembedder.cleanup(
            MemoryCleanupPolicy(archivedRetentionDays: 30),
            now: Date().addingTimeInterval(40 * 86_400)
        )
        try await Self.expectCoherent(reembedder.engine, file: file)
        let backup = try await PersistenceCharacterizationTests.loadCleanupBackup(of: file)
        #expect(backup.memories[other.id]?.active == false)
    }
}
