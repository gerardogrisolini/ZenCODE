//
//  MemoryGraphDeletionTests.swift
//  ZenCODECoreTests
//
//  Deleting a graph's directory while other stores have it open. Two stores on
//  one file stand for two zen processes: each has its own engine, persistence
//  and lock descriptor, and `flock` separates descriptors, not processes.
//

import Dispatch
import Foundation
import Synchronization
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite struct MemoryGraphDeletionTests {
    /// `<temporary>/<uuid>/project/memory.graph.json`: the graph's directory has
    /// a parent of its own, so a test sees everything a deletion leaves there.
    private struct Location {
        let root: URL
        let directory: URL
        let graph: URL

        init() throws {
            root = try makeMemoryTestDirectory()
            directory = root.appendingPathComponent("project", isDirectory: true)
            graph = directory.appendingPathComponent("memory.graph.json")
        }

        func remove() { try? FileManager.default.removeItem(at: root) }

        var directoryExists: Bool { FileManager.default.fileExists(atPath: directory.path) }

        func names() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: root.path)
        }

        func deleteFromAnotherProcess() async throws {
            try await JSONMemoryPersistence(url: graph).deleteDirectory()
        }

        func contentsOnDisk() async throws -> Set<String> {
            Set(try await JSONMemoryPersistence(url: graph).load().memories.values.map(\.content))
        }
    }

    private static func write(_ content: String, to store: MemoryGraphStore) async throws {
        _ = try await store.writeDetailed(content: content, category: .fact, tags: [])
    }

    private static func permissions(of url: URL) throws -> Int? {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.posixPermissions] as? NSNumber)?.intValue
    }

    // MARK: - Stores left open

    @Test func aWriteAfterTheDeletionPublishesOnlyItsOwnEntry() async throws {
        try await MemoryEmbedding.withProvider(nil) {
            let location = try Location()
            defer { location.remove() }
            let storeA = try await MemoryGraphStore.open(graphURL: location.graph)
            try await Self.write("deleted fact one", to: storeA)
            try await Self.write("deleted fact two", to: storeA)

            try await location.deleteFromAnotherProcess()
            #expect(try location.names().isEmpty)

            try await Self.write("fact after the deletion", to: storeA)
            #expect(try await location.contentsOnDisk() == ["fact after the deletion"])
            #expect(await storeA.engine.snapshot().memories.count == 1)
            #expect(try Self.permissions(of: location.directory) == 0o700)
            #expect(try Self.permissions(of: location.graph) == 0o600)
        }
    }

    /// The store only read the graph, which another store published.
    @Test func aStoreThatOnlyReadTheGraphDoesNotBringItBack() async throws {
        try await MemoryEmbedding.withProvider(nil) {
            let location = try Location()
            defer { location.remove() }
            let storeB = try await MemoryGraphStore.open(graphURL: location.graph)
            try await Self.write("published by B", to: storeB)
            let storeA = try await MemoryGraphStore.open(graphURL: location.graph)

            try await location.deleteFromAnotherProcess()

            try await Self.write("written by A", to: storeA)
            #expect(try await location.contentsOnDisk() == ["written by A"])
            // B reloads the graph A published instead of its own old copy.
            try await Self.write("written by B", to: storeB)
            #expect(try await location.contentsOnDisk() == ["written by A", "written by B"])
        }
    }

    @Test func aFlushAfterTheDeletionLeavesTheDirectoryDeleted() async throws {
        try await MemoryEmbedding.withProvider(nil) {
            let location = try Location()
            defer { location.remove() }
            let storeA = try await MemoryGraphStore.open(graphURL: location.graph)
            try await Self.write("flush durability boundary", to: storeA)
            _ = try await storeA.context(for: "flush durability")
            #expect(await storeA.engine.pendingRecallMaintenance.isEmpty == false)

            try await location.deleteFromAnotherProcess()
            try await storeA.flushRecallMaintenance()

            #expect(try location.names().isEmpty)
            #expect(await storeA.engine.pendingRecallMaintenance.isEmpty)
            #expect(await storeA.engine.snapshot().memories.isEmpty)
        }
    }

    /// Recalls past the checkpoint threshold, then a delete that finds nothing.
    @Test func checkpointsAndFailedMutationsLeaveTheDirectoryDeleted() async throws {
        let location = try Location()
        defer { location.remove() }
        let engine = try await MemoryEngine.open(
            persistence: JSONMemoryPersistence(url: location.graph),
            configuration: MemoryEngineConfiguration(
                recallMinimumLexicalEvidenceRatio: nil,
                recallMinimumSemanticSimilarity: nil,
                recallLexicalSupportMinimumSimilarity: nil
            )
        )
        try await engine.remember("actors protect mutable state", id: "actors")
        #expect(try await engine.recallDetailed("actors").selected.map(\.memory.id) == ["actors"])

        try await location.deleteFromAnotherProcess()
        let checkpoint = MemoryEngineConfiguration().recallMaintenanceCheckpointSize
        for _ in 0..<(checkpoint + 1) {
            #expect(try await engine.recallDetailed("actors").selected.isEmpty)
            #expect(try location.names().isEmpty)
            // A suppressed checkpoint still consumes the pending batch. Keeping
            // it would replay an ever-growing list on every subsequent recall.
            #expect(await engine.pendingRecallMaintenance.count < checkpoint)
        }

        struct NotFound: Error {}
        await #expect(throws: NotFound.self) {
            try await engine.transaction { graph in
                guard graph.memories["actors"] != nil else { throw NotFound() }
            }
        }
        #expect(try location.names().isEmpty)
    }

    /// Removing only the JSON deletes the entries too; the other files stay.
    @Test func removingOnlyTheGraphFileDeletesItsEntries() async throws {
        try await MemoryEmbedding.withProvider(nil) {
            let location = try Location()
            defer { location.remove() }
            let store = try await MemoryGraphStore.open(graphURL: location.graph)
            try await Self.write("deleted fact", to: store)
            _ = try await store.context(for: "deleted fact")
            try FileManager.default.removeItem(at: location.graph)

            try await store.flushRecallMaintenance()
            #expect(!FileManager.default.fileExists(atPath: location.graph.path))
            #expect(location.directoryExists)

            try await Self.write("new fact", to: store)
            #expect(try await location.contentsOnDisk() == ["new fact"])
        }
    }

    // MARK: - Graphs never saved

    @Test func aGraphThatWasNeverSavedStillSeedsTheFirstTransaction() async throws {
        let location = try Location()
        defer { location.remove() }
        var unsaved = MemoryGraph()
        unsaved.addMemory(EngineMemoryEntry(id: "seed", category: .fact, content: "seed fact"))
        let persistence = JSONMemoryPersistence(url: location.graph)
        // Reading a missing file is not seeing a graph.
        #expect(try await persistence.load().memories.isEmpty)
        let engine = MemoryEngine(graph: unsaved, persistence: persistence)

        try await engine.remember("second fact", id: "second")

        #expect(try await location.contentsOnDisk() == ["seed fact", "second fact"])
    }

    // MARK: - Coordination

    @Test func theDeletionWaitsForARunningTransaction() async throws {
        let location = try Location()
        defer { location.remove() }
        let writer = JSONMemoryPersistence(url: location.graph)
        _ = try await writer.transaction { graph in
            graph.addMemory(EngineMemoryEntry(id: "old", category: .fact, content: "old fact"))
        }

        let entered = Mutex(false)
        let release = DispatchSemaphore(value: 0)
        let running = Task {
            try await writer.transaction { graph in
                entered.withLock { $0 = true }
                // The persistence runs on its own dispatch queue: blocking here
                // holds the lock without parking a cooperative thread.
                _ = release.wait(timeout: .now() + 30)
                graph.addMemory(EngineMemoryEntry(id: "last", category: .fact, content: "last fact"))
            }
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while !entered.withLock({ $0 }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(entered.withLock { $0 })

        let deletion = Task { try await location.deleteFromAnotherProcess() }
        // Only gives an uncoordinated deletion the time to show itself.
        try await Task.sleep(for: .milliseconds(100))
        #expect(location.directoryExists)
        release.signal()

        #expect(try await running.value.didChange)
        try await deletion.value
        #expect(try location.names().isEmpty)
    }

    /// Writers waiting on the lock of a directory that is deleted must not go on
    /// with it: the others already use the lock of the new directory.
    @Test func deletionsNeverLetTwoTransactionsRunTogether() async throws {
        let location = try Location()
        defer { location.remove() }
        let inside = Mutex((now: 0, most: 0))

        try await withThrowingTaskGroup(of: Void.self) { group in
            for writer in 0..<4 {
                group.addTask {
                    let persistence = JSONMemoryPersistence(url: location.graph)
                    for round in 0..<20 {
                        let id = "\(writer)-\(round)"
                        let outcome = try await persistence.transaction { graph in
                            inside.withLock {
                                $0.now += 1
                                $0.most = max($0.most, $0.now)
                            }
                            defer { inside.withLock { $0.now -= 1 } }
                            Thread.sleep(forTimeInterval: 0.001)
                            graph.addMemory(EngineMemoryEntry(id: id, category: .fact, content: id))
                        }
                        #expect(outcome.didChange)
                    }
                }
            }
            group.addTask {
                for _ in 0..<40 {
                    try await location.deleteFromAnotherProcess()
                    try await Task.sleep(for: .milliseconds(1))
                }
            }
            try await group.waitForAll()
        }

        #expect(inside.withLock { $0.most } == 1)
        try await location.deleteFromAnotherProcess()
        #expect(try location.names().isEmpty)
    }

    /// A directory removed by hand, without the lock, in the middle of a
    /// transaction: the save fails instead of recreating it with its old data.
    @Test func aDirectoryRemovedDuringATransactionIsNotRecreated() async throws {
        let location = try Location()
        defer { location.remove() }
        let persistence = JSONMemoryPersistence(url: location.graph)
        _ = try await persistence.transaction { graph in
            graph.addMemory(EngineMemoryEntry(id: "old", category: .fact, content: "old fact"))
        }

        let directory = location.directory
        await #expect(throws: POSIXError.self) {
            _ = try await persistence.transaction { graph in
                try FileManager.default.removeItem(at: directory)
                graph.addMemory(EngineMemoryEntry(id: "new", category: .fact, content: "new fact"))
            }
        }
        #expect(try location.names().isEmpty)
    }

    @Test func deletingAMissingDirectoryCreatesNothing() async throws {
        let location = try Location()
        defer { location.remove() }
        try await location.deleteFromAnotherProcess()
        #expect(try location.names().isEmpty)
    }

    // MARK: - Setup

    /// The deletion setup runs, with the graph still open in another process and
    /// next to the graph of another project.
    @Test func setupDeletesTheWholeFolderAndAnOpenStoreDoesNotRestoreIt() async throws {
        try await MemoryEmbedding.withProvider(nil) {
            let support = try makeMemoryTestDirectory()
            defer { try? FileManager.default.removeItem(at: support) }
            let memory = ZenCODESetupRunner.memoryDirectoryURL(supportDirectoryURL: support)
            func graphURL(_ project: String) -> URL {
                memory.appendingPathComponent(project, isDirectory: true)
                    .appendingPathComponent(MemoryGraphLocation.graphFilename)
                    .standardizedFileURL
            }
            func inventory() -> [ZenCODESetupRunner.MemoryGraphInventoryItem] {
                ZenCODESetupRunner.memoryGraphInventory(supportDirectoryURL: support, currentWorkspaceURL: support)
            }
            let deletedStore = try await MemoryGraphStore.open(graphURL: graphURL("deleted-project"))
            let keptStore = try await MemoryGraphStore.open(graphURL: graphURL("kept-project"))
            try await Self.write("deleted fact", to: deletedStore)
            try await Self.write("kept fact", to: keptStore)
            try JSONMemoryPersistence.writeBackup(
                of: await deletedStore.engine.snapshot(),
                forGraphAt: graphURL("deleted-project")
            )
            _ = try await deletedStore.context(for: "deleted fact")

            let item = try #require(inventory().first { $0.directoryName == "deleted-project" })
            try await ZenCODESetupRunner.deleteMemoryFolder(item)

            #expect(try FileManager.default.contentsOfDirectory(atPath: memory.path) == ["kept-project"])
            try await deletedStore.flushRecallMaintenance()
            #expect(inventory().map(\.directoryName) == ["kept-project"])
            #expect(try await keptStore.entries(includeArchived: true, offset: 0, limit: 10, filter: .none).count == 1)
        }
    }
}
