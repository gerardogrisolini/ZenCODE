//
//  MemoryRecallDeliveryTests.swift
//  ZenCODECoreTests (memory)
//
//  Created by Gerardo Grisolini on 23/12/26.
//
//  Recall maintenance follows the block: only the entries whose text reaches
//  the model are reinforced and linked, whatever the selection held.
//

import Foundation
import Testing
@testable import ZenCODERuntime

@Suite
struct MemoryRecallDeliveryTests {
    private typealias Fixture = RecallDeliveryFixture

    // MARK: - What the budget leaves in the block

    @Test("Eight selected notes and room for one: the pointed ones are neither reinforced nor linked")
    func pointersAreNotReinforced() async throws {
        try await Fixture.run { fixture in
            try await fixture.seed((0..<8).map { Fixture.note($0, length: 2_500) })
            let selected = try await fixture.store().recallSelection(for: Fixture.prompt).recall.selected
            try #require(selected.count == 8)

            let block = try #require(await fixture.block())

            #expect(block.contains("7 more entries omitted"))
            #expect(selected.allSatisfy { block.contains("- [id: \($0.memory.id)]") })
            let graph = try await fixture.flushedGraph()
            #expect(graph.accessCounts == [selected[0].memory.id: 1])
            #expect(graph.linkedIDs.isEmpty)
            #expect(graph.metadata.retrievalCount == 1)
        }
    }

    @Test("Only the entries delivered whole are linked to each other")
    func deliveredEntriesAreLinked() async throws {
        try await Fixture.run { fixture in
            try await fixture.seed((0..<8).map { Fixture.note($0, length: 1_200) })
            let selected = try await fixture.store().recallSelection(for: Fixture.prompt).recall.selected
            try #require(selected.count == 8)

            let block = try #require(await fixture.block())

            #expect(block.contains("5 more entries omitted"))
            let delivered = selected.prefix(3).map(\.memory.id)
            let graph = try await fixture.flushedGraph()
            #expect(graph.accessCounts == Dictionary(uniqueKeysWithValues: delivered.map { ($0, 1) }))
            #expect(graph.linkedIDs == Set(delivered))
        }
    }

    @Test("A first entry cut to the budget is delivered, so it is reinforced")
    func aClippedEntryIsReinforced() async throws {
        try await Fixture.run { fixture in
            try await fixture.seed((0..<3).map { Fixture.note($0, length: 6_000) })
            let first = try #require(
                try await fixture.store().recallSelection(for: Fixture.prompt).recall.selected.first?.memory.id
            )

            let block = try #require(await fixture.block())

            #expect(block.contains(MemoryTurnCoordinator.truncationNotice))
            #expect(try await fixture.flushedGraph().accessCounts == [first: 1])
        }
    }

    @Test("Everything that fits is reinforced, as before")
    func aSelectionThatFitsIsReinforcedWhole() async throws {
        try await Fixture.run { fixture in
            try await fixture.seed((0..<4).map { Fixture.note($0, length: 200) })
            _ = try #require(await fixture.block())
            let graph = try await fixture.flushedGraph()
            #expect(graph.accessCounts == Dictionary(uniqueKeysWithValues: (0..<4).map { (fixture.id($0), 1) }))
            #expect(graph.linkedIDs.count == 4)
        }
    }

    @Test("A note takes its place in the budget before the delivered entries are counted")
    func notesCountBeforeTheDelivery() async throws {
        let notes = (0..<2).map { Fixture.note($0, length: 300) + "\nSee Sources/Gone.swift" }
        // Exactly the two entries as they are stored: the notes do not fit.
        let raw = BulletMemoryContextFormatter().format(notes.enumerated().map { number, note in
            MemoryCandidate(
                memory: EngineMemoryEntry(id: "00000000-0000-0000-0000-00000000000\(number)", category: .fact, content: note),
                score: 1
            )
        })
        for cited in [false, true] {
            try await Fixture.run(budget: raw.count) { fixture in
                try await fixture.seed(notes)
                if cited {
                    // With `Sources` in the checkout, the cited path reads as missing.
                    try FileManager.default.createDirectory(
                        at: fixture.workspace.workspaceURL.appendingPathComponent("Sources"),
                        withIntermediateDirectories: true
                    )
                }
                let block = try #require(await fixture.block())
                #expect(block.contains("Not found in the current checkout") == cited)
                #expect(try await fixture.flushedGraph().accessCounts.count == (cited ? 1 : 2))
            }
        }
    }

    @Test("The count of delivered entries follows the text the budget keeps")
    func budgetedDeliveryCountsTheEntriesWithText() {
        let label = "- [id: A] "
        let text = "Relevant memory:\n\(label)alpha text\n  more\n- [id: B] beta"
        func count(_ characters: Int) -> Int {
            MemoryTurnCoordinator.budgetedDelivery(text, characters: characters).deliveredEntryCount
        }
        let labelEnd = "Relevant memory:\n\(label)".count
        #expect(count(text.count) == 2)
        #expect(count(text.count - 1) == 1)
        #expect(count(labelEnd + 1) == 1)
        // Up to the label, only the id of the entry is left.
        #expect(count(labelEnd) == 0)
        #expect(count(labelEnd - 4) == 0)
        #expect(count(5) == 0)
        #expect(count(0) == 0)
        for characters in 0...text.count {
            #expect(
                MemoryTurnCoordinator.budgetedDelivery(text, characters: characters).text
                    == MemoryTurnCoordinator.budgeted(text, characters: characters)
            )
        }
    }

    // MARK: - Between the selection and the commit

    @Test("An entry archived or rewritten after the selection is revalidated: the block and the maintenance follow the graph")
    func theCommitRevalidatesTheSelection() async throws {
        try await Fixture.run { fixture in
            try await fixture.seed((0..<3).map { Fixture.note($0, length: 300) })
            let store = try await fixture.store()
            let selection = try await store.recallSelection(for: Fixture.prompt)
            let ids = selection.recall.selected.map(\.memory.id)
            try #require(ids.count == 3)
            let annotated = MemoryTurnCoordinator.entryUnits(of: selection.text)
                .map { $0.hasPrefix("- ") ? $0 + "\n  Note about \($0.prefix(44))" : $0 }
                .joined(separator: "\n")

            // Another process, in the time the notes take.
            let other = try await MemoryGraphStore.open(graphURL: fixture.graphURL)
            try await other.engine.transaction { graph in
                graph.memories[ids[0]]?.active = false
                graph.memories[ids[1]]?.content = "Summary: rewritten meanwhile"
            }

            let delivery = try #require(
                await MemoryTurnCoordinator.committing(selection, annotated: annotated, in: store, within: .seconds(30))
            )
            let block = try #require(delivery.block)
            #expect(delivery.deliveredEntryCount == 2)
            #expect(!block.contains(ids[0]))
            #expect(block.contains("- [id: \(ids[1])] Summary: rewritten meanwhile\n- [id: \(ids[2])]"))
            // The unchanged entry keeps its note, the rewritten one loses it.
            #expect(block.components(separatedBy: "Note about").count - 1 == 1)
            #expect(block.contains("Note about - [id: \(ids[2])"))
            let graph = try await fixture.flushedGraph()
            #expect(graph.accessCounts == [ids[1]: 1, ids[2]: 1])
            #expect(graph.memories[ids[1]]?.content == "Summary: rewritten meanwhile")
        }
    }

    @Test("With the graph locked by another process the selection is not confirmed: no block and no maintenance")
    func aLockedGraphGivesNoBlock() async throws {
        try await Fixture.run { fixture in
            try await fixture.seed((0..<2).map { Fixture.note($0, length: 300) })
            let store = try await fixture.store()
            let selection = try await store.recallSelection(for: Fixture.prompt)
            @Sendable func commit(within bound: Duration) async -> MemoryRecallDelivery? {
                await MemoryTurnCoordinator.committing(selection, annotated: selection.text, in: store, within: bound)
            }

            try await fixture.holdingGraphLock {
                #expect(await commit(within: .milliseconds(20)) == nil)
                // A cancelled turn waits neither for its bound nor for the lock.
                let cancelled = Task { await commit(within: .seconds(3_600)) }
                cancelled.cancel()
                #expect(await cancelled.value == nil)
            }

            let graph = try await fixture.flushedGraph()
            #expect(graph.accessCounts.isEmpty)
            #expect(graph.metadata.retrievalCount == 0)
        }
    }

    @Test("A commit whose save outlasts the bound delivers the block it had confirmed")
    func aSlowSaveStillDeliversTheConfirmedBlock() async throws {
        try await Fixture.run { fixture in
            try await fixture.seed([Fixture.note(0, length: 300)])
            let persistence = SwitchablePersistence(try await fixture.persistedGraph())
            let store = try await fixture.store(on: persistence)
            let selection = try await store.recallSelection(for: Fixture.prompt)
            let gate = TestGate()
            await persistence.holdAfterBody(gate)

            let delivery = await MemoryTurnCoordinator.committing(
                selection, annotated: selection.text, in: store, within: .seconds(3)
            )
            #expect(delivery?.deliveredEntryCount == 1)
            await gate.open()
        }
    }

    // MARK: - Checkpoints and failures

    @Test("Below the threshold nothing is written; the fourth recall writes the replayed batch once, over another process's change")
    func theCheckpointReplaysTheDeliveredEntries() async throws {
        try await Fixture.run { fixture in
            try await fixture.seed((0..<8).map { Fixture.note($0, length: 2_500) })
            let first = try #require(
                try await fixture.store().recallSelection(for: Fixture.prompt).recall.selected.first?.memory.id
            )
            let seeded = try Data(contentsOf: fixture.graphURL)
            for _ in 0..<3 { _ = try #require(await fixture.block()) }
            #expect(try Data(contentsOf: fixture.graphURL) == seeded)

            let other = try await MemoryGraphStore.open(graphURL: fixture.graphURL)
            _ = try await other.engine.transaction { $0.memories["other-0"]?.content = "Summary: changed elsewhere" }

            _ = try #require(await fixture.block())
            let graph = try await fixture.persistedGraph()
            #expect(graph.accessCounts == [first: 4])
            #expect(graph.linkedIDs.isEmpty)
            #expect(graph.metadata.retrievalCount == 4)
            #expect(graph.memories["other-0"]?.content == "Summary: changed elsewhere")

            // Nothing is left to replay.
            let written = try Data(contentsOf: fixture.graphURL)
            try await fixture.registry.flushAll()
            #expect(try Data(contentsOf: fixture.graphURL) == written)
        }
    }

    @Test("A store that fails gives no block and reinforces nothing, and keeps what was recorded before")
    func aFailedCommitKeepsOnlyTheEarlierIntents() async throws {
        try await Fixture.run { fixture in
            try await fixture.seed([Fixture.note(0, length: 300)])
            let persistence = SwitchablePersistence(try await fixture.persistedGraph())
            let store = try await fixture.store(on: persistence)
            let engine = await store.engine
            func commit() async throws -> MemoryRecallDelivery? {
                let selection = try await store.recallSelection(for: Fixture.prompt)
                return await MemoryTurnCoordinator.committing(
                    selection, annotated: selection.text, in: store, within: .seconds(30)
                )
            }

            #expect(try await commit()?.deliveredEntryCount == 1)
            await persistence.setFailing(true)
            #expect(try await commit() == nil)
            #expect(await engine.snapshot().accessCounts == [fixture.id(0): 1])
            #expect(await engine.pendingRecallMaintenance.count == 1)

            await persistence.setFailing(false)
            try await engine.flushRecallMaintenance()
            let durable = try await persistence.load()
            #expect(durable.accessCounts == [fixture.id(0): 1])
            #expect(durable.metadata.retrievalCount == 1)
        }
    }

    @Test("When the embedding misses its bound the lexical fallback is delivered and records nothing")
    func theLexicalFallbackRecordsNothing() async throws {
        let gate = TestGate()
        try await Fixture.run(
            embedder: RecordingEmbedder(log: TestLog(), gate: gate),
            semanticMilliseconds: 3_000
        ) { fixture in
            try await fixture.seed((0..<2).map { Fixture.note($0, length: 300) })
            _ = try await fixture.store()
            let block = try #require(await fixture.block())
            #expect(block.contains(fixture.id(0)))
            await gate.open()
            let graph = try await fixture.flushedGraph()
            #expect(graph.accessCounts.isEmpty)
            #expect(graph.metadata.retrievalCount == 0)
        }
    }

    // MARK: - Engine

    @Test("The selected entries left out of the block do not decay as rejected ones do")
    func omittedEntriesDoNotDecay() async throws {
        var configuration = MemoryEngineConfiguration(decayRejectedBy: 0.1)
        configuration.recallMinimumLexicalEvidenceRatio = nil
        var graph = MemoryGraph()
        for id in ["a", "b", "c"] {
            var entry = EngineMemoryEntry(id: id, category: .fact, content: "swift actors \(id)")
            entry.confidence = 0.5
            graph.addMemory(entry)
        }
        let engine = MemoryEngine(graph: graph, configuration: configuration)
        let candidates = graph.memories.values.sorted { $0.id < $1.id }.map { MemoryCandidate(memory: $0, score: 1) }
        _ = try await engine.commitRecall(
            MemoryRecallResult(plan: .direct("swift"), candidates: candidates, selected: Array(candidates.prefix(2))),
            recordsWhenStoreFails: false,
            delivering: { _ in MemoryRecallDelivery(block: nil, deliveredEntryCount: 1) }
        )
        let after = await engine.snapshot().memories
        #expect(try #require(after["a"]).confidence > 0.5)
        #expect(after["b"]?.confidence == 0.5)
        #expect(try #require(after["c"]).confidence < 0.5)
    }
}

/// A transactional store in memory that can be made to fail, or to stay in its
/// save until a gate opens (or the save is cancelled).
private actor SwitchablePersistence: MemoryTransactionalPersistence {
    struct Unavailable: Error {}

    private var stored: MemoryGraph
    private var isFailing = false
    private var gate: TestGate?

    init(_ graph: MemoryGraph) { stored = graph }

    func setFailing(_ failing: Bool) { isFailing = failing }
    func holdAfterBody(_ gate: TestGate) { self.gate = gate }
    func load() async throws -> MemoryGraph { stored }
    func save(_ graph: MemoryGraph) async throws { stored = graph }

    func transaction<T: Sendable>(
        initialGraph: MemoryGraph?,
        _ body: @Sendable (inout MemoryGraph) throws -> T
    ) async throws -> (result: T, graph: MemoryGraph, didChange: Bool) {
        if isFailing { throw Unavailable() }
        var draft = stored
        let result = try body(&draft)
        try await gate?.wait()
        let didChange = draft != stored
        stored = draft
        return (result, draft, didChange)
    }
}
