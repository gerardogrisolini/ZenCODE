//
//  MemoryRecallDeliveryFixture.swift
//  ZenCODECoreTests (memory)
//
//  Created by Gerardo Grisolini on 23/12/26.
//
//  A throwaway workspace whose graph holds notes on one topic among unrelated
//  ones, and a lock another process would hold.
//

import Foundation
import Testing
@testable import ZenCODERuntime

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

struct RecallDeliveryFixture {
    /// Shares its three words with every note of ``note(_:length:)`` and with no
    /// unrelated one.
    static let prompt = "flush durability boundary"

    let workspace: MemoryTestWorkspace
    let registry = MemoryGraphStoreRegistry()

    var graphURL: URL { workspace.graphURL() }

    /// Runs `body` in a workspace of its own, with a local bound long enough
    /// not to matter and `budget` as the character budget of the block.
    static func run(
        embedder: (any EmbeddingProvider)? = nil,
        budget: Int = 4_000,
        semanticMilliseconds: Int = MemoryAutomationSettings.maximumSemanticRecallTimeoutMilliseconds,
        _ body: @Sendable (RecallDeliveryFixture) async throws -> Void
    ) async throws {
        let fixture = RecallDeliveryFixture(workspace: try MemoryTestWorkspace())
        defer { fixture.workspace.remove() }
        let environment = [
            MemoryAutomationSettings.environmentRecallTimeoutKey:
                String(MemoryAutomationSettings.maximumRecallTimeoutMilliseconds),
            MemoryAutomationSettings.environmentSemanticRecallTimeoutKey: String(semanticMilliseconds),
            MemoryAutomationSettings.environmentRecallBudgetKey: String(budget),
        ]
        try await fixture.workspace.withIsolatedSupport {
            try await MemoryEmbedding.withProvider(embedder) {
                try await MemoryAutomationSettings.withEnvironment(environment) {
                    try await body(fixture)
                }
            }
        }
    }

    func id(_ number: Int) -> String {
        "00000000-0000-0000-0000-" + String(format: "%012d", number)
    }

    /// A note on the topic of ``prompt``, padded to `length` characters.
    static func note(_ number: Int, length: Int) -> String {
        let head = "Summary: flush durability boundary, part \(number)\nState: "
        return head + String(repeating: "x", count: max(length - head.count, 1))
    }

    /// Writes the graph: `notes`, with the ids of their positions, and 60
    /// unrelated entries that keep the words of the topic rare. All the entries
    /// have one date: with a date each, the age discount orders equally relevant
    /// notes by when a recall runs, and two recalls can select different ones.
    func seed(_ notes: [String]) async throws {
        var graph = MemoryGraph()
        let date = Date()
        for (number, note) in notes.enumerated() {
            graph.addMemory(EngineMemoryEntry(id: id(number), category: .fact, content: note, createdAt: date))
        }
        for number in 0..<60 {
            graph.addMemory(
                EngineMemoryEntry(
                    id: "other-\(number)",
                    category: .fact,
                    content: "Summary: unrelated\(number)",
                    createdAt: date
                )
            )
        }
        try FileManager.default.createDirectory(
            at: graphURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try await JSONMemoryPersistence(url: graphURL).save(graph)
    }

    func store() async throws -> MemoryGraphStore {
        try await registry.store(graphURL: graphURL)
    }

    /// A store on `persistence` instead of the graph file.
    func store(on persistence: any MemoryPersistence) async throws -> MemoryGraphStore {
        let engine = MemoryEngine(
            graph: try await persistence.load(),
            persistence: persistence,
            selector: ScoreThresholdMemorySelector()
        )
        return MemoryGraphStore(graphURL: graphURL, engine: engine, embedder: nil)
    }

    func block(
        for prompt: String = RecallDeliveryFixture.prompt,
        coordinator: MemoryTurnCoordinator = MemoryTurnCoordinator()
    ) async -> String? {
        await coordinator.memoryBlock(
            sessionID: "recall-delivery",
            graphTarget: .workspace(workspace.workspaceURL),
            prompt: prompt,
            registry: registry
        )
    }

    /// The graph on disk, after the pending maintenance was flushed.
    func flushedGraph() async throws -> MemoryGraph {
        try await registry.flushAll()
        return try await persistedGraph()
    }

    func persistedGraph() async throws -> MemoryGraph {
        try await JSONMemoryPersistence(url: graphURL).load()
    }

    /// Runs `body` while the lock of the graph is held as another process
    /// would: `flock` excludes any other open file description, whatever the
    /// process.
    func holdingGraphLock<T>(_ body: () async throws -> T) async throws -> T {
        let path = graphURL.appendingPathExtension("lock").path
        let descriptor = open(path, O_CREAT | O_RDWR, 0o600)
        try #require(descriptor >= 0)
        defer { close(descriptor) }
        try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        defer { _ = flock(descriptor, LOCK_UN) }
        return try await body()
    }
}

extension MemoryGraph {
    /// The ids of the entries a recall reinforced, with how many times.
    var accessCounts: [String: UInt32] {
        memories.compactMapValues { $0.accessCount > 0 ? $0.accessCount : nil }
    }

    /// The entries joined by a co-relevance link.
    var linkedIDs: Set<String> {
        Set(edges.flatMap { source, edges in
            edges.flatMap { edge -> [String] in
                guard case .relatesTo = edge.kind else { return [] }
                return [source, edge.target]
            }
        })
    }
}
