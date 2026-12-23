//
//  PersistenceReloadCacheTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite struct PersistenceReloadCacheTests {
    private static func entry(_ id: String, _ content: String) -> EngineMemoryEntry {
        EngineMemoryEntry(id: id, category: .fact, content: content)
    }

    @Test func repeatedLoadsDecodeOnce() async throws {
        let directory = try makeMemoryTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("graph.json")
        try Data(memoryGraphFixtureJSON().utf8).write(to: file)

        let persistence = JSONMemoryPersistence(url: file)
        let first = try await persistence.load()
        let second = try await persistence.load()
        let third = try await persistence.reloadReadOnly()
        #expect(await persistence.diskDecodeCount == 1)
        #expect(first == second)
        #expect(second == third)
    }

    @Test func atomicReplacementIsObserved() async throws {
        let directory = try makeMemoryTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("graph.json")
        try Data(memoryGraphFixtureJSON().utf8).write(to: file)

        let persistence = JSONMemoryPersistence(url: file)
        let initial = try await persistence.load()
        #expect(initial.memories["mem_1"] != nil)
        #expect(await persistence.diskDecodeCount == 1)

        try Data(memoryGraphFixtureJSON(id: "mem_2", content: "Different content").utf8)
            .write(to: file, options: .atomic)
        let reloaded = try await persistence.reloadReadOnly()
        #expect(await persistence.diskDecodeCount == 2)
        #expect(reloaded.memories["mem_2"]?.content == "Different content")
        #expect(reloaded.memories["mem_1"] == nil)

        _ = try await persistence.reloadReadOnly()
        #expect(await persistence.diskDecodeCount == 2)
    }

    @Test func deletingTheFileDropsTheCache() async throws {
        let directory = try makeMemoryTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("graph.json")
        try Data(memoryGraphFixtureJSON().utf8).write(to: file)

        let persistence = JSONMemoryPersistence(url: file)
        _ = try await persistence.load()
        try FileManager.default.removeItem(at: file)

        let empty = try await persistence.reloadReadOnly()
        #expect(empty.memories.isEmpty)

        try Data(memoryGraphFixtureJSON().utf8).write(to: file)
        let restored = try await persistence.load()
        #expect(await persistence.diskDecodeCount == 2)
        #expect(restored.memories["mem_1"] != nil)
    }

    @Test func saveReprimesTheCache() async throws {
        let directory = try makeMemoryTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("graph.json")
        try Data(memoryGraphFixtureJSON().utf8).write(to: file)

        let persistence = JSONMemoryPersistence(url: file)
        var graph = try await persistence.load()
        #expect(await persistence.diskDecodeCount == 1)

        graph.addMemory(Self.entry("added", "Added after load"))
        try await persistence.save(graph)

        let reloaded = try await persistence.reloadReadOnly()
        #expect(reloaded.memories["added"] != nil)
        #expect(await persistence.diskDecodeCount == 1)

        let fresh = JSONMemoryPersistence(url: file)
        let fromDisk = try await fresh.load()
        #expect(await fresh.diskDecodeCount == 1)
        #expect(fromDisk == reloaded)
    }

    @Test func transactionObservesExternalChangeUnderLock() async throws {
        let directory = try makeMemoryTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("graph.json")
        try Data(memoryGraphFixtureJSON().utf8).write(to: file)

        let a = JSONMemoryPersistence(url: file)
        let b = JSONMemoryPersistence(url: file)
        _ = try await a.load()
        #expect(await a.diskDecodeCount == 1)

        let external = Self.entry("from_b", "Written by B")
        _ = try await b.transaction { graph in
            graph.addMemory(external)
        }

        let outcome = try await a.transaction { graph in graph.memories.count }
        #expect(outcome.result == 2)
        #expect(outcome.graph.memories["from_b"] != nil)
        #expect(outcome.didChange == false)
        #expect(await a.diskDecodeCount == 2)
    }

    @Test func transactionDoesNotDecodeWhenUnchanged() async throws {
        let directory = try makeMemoryTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("graph.json")
        try Data(memoryGraphFixtureJSON().utf8).write(to: file)

        let persistence = JSONMemoryPersistence(url: file)
        _ = try await persistence.load()
        #expect(await persistence.diskDecodeCount == 1)

        let outcome = try await persistence.transaction { graph in graph.memories.count }
        #expect(outcome.result == 1)
        #expect(outcome.didChange == false)
        #expect(await persistence.diskDecodeCount == 1)
    }
}
