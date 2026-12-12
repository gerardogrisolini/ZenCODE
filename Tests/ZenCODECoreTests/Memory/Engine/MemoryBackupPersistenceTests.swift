//
//  MemoryBackupPersistenceTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The rotating cleanup backup — `memory.graph.json.bak` and
//  `memory.graph.json.vectors.bak` — written in the persisted format, replaced
//  atomically, private to the owner.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct MemoryBackupPersistenceTests {
    private static func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("memory-backup-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private static func sampleGraph(contents: [String]) -> MemoryGraph {
        var graph = MemoryGraph()
        for (index, content) in contents.enumerated() {
            var entry = EngineMemoryEntry(
                id: "mem-\(index)",
                category: index.isMultiple(of: 2) ? .fact : .preference,
                content: content,
                tags: ["tag-\(index)"],
                createdAt: Date(timeIntervalSince1970: 1_800_000_000.123_456_789 + Double(index)),
                embedding: [0.25, -0.5, Float(index)],
                embeddingModel: "model-a"
            )
            entry.accessCount = UInt32(index)
            graph.addMemory(entry)
        }
        return graph
    }

    @Test
    func secondBackupReplacesTheFirstAndLeavesNoStagingFile() async throws {
        let directory = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let graphURL = directory.appendingPathComponent("memory.graph.json")
        let first = Self.sampleGraph(contents: ["first"])
        let second = Self.sampleGraph(contents: ["one", "two"])

        try JSONMemoryPersistence.writeBackup(of: first, forGraphAt: graphURL)
        try JSONMemoryPersistence.writeBackup(of: second, forGraphAt: graphURL)

        let reloaded = try await PersistenceCharacterizationTests.loadCleanupBackup(of: graphURL)
        #expect(reloaded.memories == second.memories)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        #expect(names == ["memory.graph.json.bak", "memory.graph.json.vectors.bak"])
    }

    /// Restoring only the JSON backup over a graph whose vectors moved on is
    /// safe: an entry whose content changed since the backup loses its vector,
    /// an unchanged one keeps the vector the live file still has for it, and no
    /// entry ever gets the vector of another text.
    @Test
    func restoringOnlyTheJSONBackupNeverPairsAVectorWithAnotherText() async throws {
        let directory = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let graphURL = directory.appendingPathComponent("memory.graph.json")
        let backedUp = Self.sampleGraph(contents: ["unchanged", "edited later"])
        try JSONMemoryPersistence.writeBackup(of: backedUp, forGraphAt: graphURL)

        var live = backedUp
        live.memories["mem-1"]?.content = "a different text"
        live.memories["mem-1"]?.setEmbedding([9, 9, 9], model: "model-a")
        try await JSONMemoryPersistence(url: graphURL).save(live)

        // Manual restore of the JSON alone.
        let backup = JSONMemoryPersistence.backupURLs(forGraphAt: graphURL)
        try FileManager.default.removeItem(at: graphURL)
        try FileManager.default.copyItem(at: backup.graph, to: graphURL)

        let restored = try await JSONMemoryPersistence(url: graphURL).load()
        #expect(restored.memories["mem-1"]?.content == "edited later")
        #expect(restored.memories["mem-1"]?.embedding == nil)
        #expect(restored.memories["mem-0"]?.embedding == backedUp.memories["mem-0"]?.embedding)
    }
}
