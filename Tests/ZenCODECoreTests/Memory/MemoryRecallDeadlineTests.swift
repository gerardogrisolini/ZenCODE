//
//  MemoryRecallDeadlineTests.swift
//  ZenCODECoreTests (memory)
//
//  Created by Gerardo Grisolini on 23/12/26.
//
//  Which bound of a recall applies: the semantic one, longer or shorter than
//  the local one, to a store that embeds; the local one to a lexical store and
//  to one still opening. A bound that must not be reached is two minutes long,
//  so waiting for it fails the elapsed-time check instead of depending on how
//  fast the machine is.
//

import Foundation
import Testing
@testable import ZenCODERuntime

@Suite
struct MemoryRecallDeadlineTests {
    private static let unreachable: Duration = .seconds(120)
    private static let generous: Duration = .seconds(60)

    @Test
    func warmSemanticStoreKeepsTheShorterSemanticBoundWithoutAwaitingTheProvider() async {
        // The provider ignores cancellation: only an abandoned loser lets the
        // race return before the gate opens.
        let release = TestGate()
        let store = Self.store(embeds: true)
        let started = ContinuousClock.now

        let outcome = await MemoryTurnCoordinator.racingDeadline(
            local: Self.unreachable,
            semantic: .seconds(1),
            store: { store },
            operation: { _ in
                await Task.detached { try? await release.wait() }.value
                return "full"
            },
            fallback: { _ in "lexical" }
        )
        let elapsed = started.duration(to: .now)
        await release.open()

        #expect(outcome.value == "lexical")
        #expect(Self.describe(outcome.resolution) == "fallback")
        #expect(elapsed >= .seconds(1))
        #expect(elapsed < Self.generous)
    }

    /// A cold open that outlives the semantic bound but not the local one: the
    /// full recall, and so the provider request, is not started, and the
    /// lexical lookup is the last thing waited for, whatever it finds.
    @Test(arguments: ["lexical", nil] as [String?])
    func semanticStoreOpenedPastItsBoundWaitsForTheFallbackOnly(lexical: String?) async {
        let log = TestLog()

        let (outcome, elapsed) = await Self.race(
            embeds: true,
            local: Self.unreachable,
            semantic: .milliseconds(10),
            opening: .milliseconds(500),
            full: .zero,
            fallback: .milliseconds(100),
            lexical: lexical,
            log: log
        )

        #expect(outcome.value == lexical)
        #expect(Self.describe(outcome.resolution) == (lexical == nil ? "deadline" : "fallback"))
        #expect(outcome.storeHasEmbedder == true)
        #expect(!log.contains("full"))
        #expect(elapsed < Self.generous)
    }

    @Test
    func fallbackStuckAfterALateOpenIsStillCappedByTheLocalBound() async {
        let log = TestLog()

        let (outcome, elapsed) = await Self.race(
            embeds: true,
            local: .seconds(1),
            semantic: .milliseconds(10),
            opening: .milliseconds(300),
            full: .zero,
            fallback: Self.unreachable,
            log: log
        )

        #expect(outcome.value == nil)
        #expect(Self.describe(outcome.resolution) == "deadline")
        #expect(!log.contains("full"))
        #expect(elapsed >= .seconds(1))
        #expect(elapsed < Self.generous)
    }

    @Test(arguments: [Duration.zero, .milliseconds(100)])
    func lexicalStoreIsNotCutByAShorterSemanticBound(opening: Duration) async {
        let (outcome, _) = await Self.race(
            embeds: false,
            local: Self.unreachable,
            semantic: .milliseconds(10),
            opening: opening,
            full: .milliseconds(500),
            lexical: nil
        )

        #expect(outcome.value == "full")
        #expect(Self.describe(outcome.resolution) == "completed")
        #expect(outcome.storeHasEmbedder == false)
    }

    /// Neither a lexical store nor one still opening is known to embed.
    @Test(arguments: [(embeds: false, opening: Duration.zero), (embeds: true, opening: Duration.seconds(120))])
    func localBoundIsKeptWithoutAResolvedEmbedder(embeds: Bool, opening: Duration) async {
        let (outcome, elapsed) = await Self.race(
            embeds: embeds,
            local: .seconds(1),
            semantic: .milliseconds(10),
            opening: opening,
            full: Self.unreachable,
            lexical: nil
        )

        #expect(outcome.value == nil)
        #expect(Self.describe(outcome.resolution) == "deadline")
        #expect(elapsed >= .seconds(1))
        #expect(elapsed < Self.generous)
    }

    @Test
    func longerSemanticBoundStillOutlastsTheLocalOne() async {
        let (outcome, _) = await Self.race(
            embeds: true,
            local: .seconds(1),
            semantic: Self.unreachable,
            full: .seconds(2)
        )

        #expect(outcome.value == "full")
        #expect(Self.describe(outcome.resolution) == "completed")
    }

    @Test
    func cancellationEndsTheWaitForAStoreStillOpeningPastTheSemanticBound() async throws {
        let log = TestLog()
        let gate = TestGate()
        let store = Self.store(embeds: true)
        let race = Task {
            await MemoryTurnCoordinator.racingDeadline(
                local: Self.unreachable,
                semantic: .milliseconds(10),
                store: {
                    log.append("opening")
                    try await gate.wait()
                    return store
                },
                operation: { _ in "full" },
                fallback: { _ in "lexical" }
            )
        }
        try await eventually("the store to be opening") { log.contains("opening") }
        // Past the semantic bound, so the deadline task waits the local one.
        try await Task.sleep(for: .milliseconds(100))
        let cancelled = ContinuousClock.now
        race.cancel()

        let outcome = await race.value
        #expect(outcome.value == nil)
        #expect(cancelled.duration(to: .now) < Self.generous)
    }

    /// The whole turn with a provider that never answers: the lexical block at
    /// the shorter semantic bound, its warning, and nothing left running or
    /// recorded.
    @Test
    func turnRecallFallsBackAndWarnsAtTheShorterSemanticBound() async throws {
        let log = TestLog()
        let embedder = RecordingEmbedder(log: log, gate: TestGate())
        try await RecallDeliveryFixture.run(embedder: embedder, semanticMilliseconds: 1_000) { fixture in
            try await fixture.seed([RecallDeliveryFixture.note(0, length: 120)])
            // A warm store: only the provider is slow.
            _ = try await fixture.store()
            let session = "recall-deadline-\(UUID().uuidString)"
            let warnings = TestLog()
            let sink = MemorySemanticFallbackDiagnostics.installVisibleErrorSink { warnings.append($0) }
            defer { MemorySemanticFallbackDiagnostics.removeVisibleErrorSink(token: sink) }

            let block = await MemoryTurnCoordinator().memoryBlock(
                sessionID: session,
                graphTarget: .workspace(fixture.workspace.workspaceURL),
                prompt: RecallDeliveryFixture.prompt,
                registry: fixture.registry
            )

            #expect(block?.contains("part 0") == true)
            let reported = warnings.entries().filter { $0.contains(session) }
            #expect(reported.count == 1)
            #expect(reported.first?.contains("exceeded its 1000 ms bound") == true)
            // On a loaded machine the bound can pass before the recall asks the
            // provider, which it then does not ask at all. A request that did
            // start must be cancelled: the gate never opens.
            try await eventually("no provider request to be left running") {
                let entries = log.entries()
                return entries.count { $0 == "embed" } == entries.count { $0 == "embed-cancelled" }
            }
            #expect(try await fixture.flushedGraph().accessCounts.isEmpty)
        }
    }

    /// A race on a store that opens after `opening`, whose full recall and
    /// lexical lookup answer after their own delays. `log` records that the
    /// full recall was started.
    private static func race(
        embeds: Bool,
        local: Duration,
        semantic: Duration,
        opening: Duration = .zero,
        full: Duration,
        fallback: Duration = .zero,
        lexical: String? = "lexical",
        log: TestLog = TestLog()
    ) async -> (outcome: MemoryTurnCoordinator.RaceOutcome<String>, elapsed: Duration) {
        let store = store(embeds: embeds)
        let started = ContinuousClock.now
        let outcome = await MemoryTurnCoordinator.racingDeadline(
            local: local,
            semantic: semantic,
            store: {
                try await Task.sleep(for: opening)
                return store
            },
            operation: { _ in
                log.append("full")
                try await Task.sleep(for: full)
                return "full"
            },
            fallback: { _ in
                try await Task.sleep(for: fallback)
                return lexical
            }
        )
        return (outcome, started.duration(to: .now))
    }

    /// A store the race only asks whether it embeds: nothing is read or written.
    private static func store(embeds: Bool) -> MemoryGraphStore {
        MemoryGraphStore(
            graphURL: URL(fileURLWithPath: "/unused"),
            engine: MemoryEngine(),
            embedder: embeds ? DeterministicHashEmbeddingProvider() : nil
        )
    }

    private static func describe(_ resolution: FirstResultLatch<String>.Resolution) -> String {
        switch resolution {
        case .completed: "completed"
        case .failed: "failed"
        case let .deadline(fallbackAvailable): fallbackAvailable ? "fallback" : "deadline"
        }
    }
}
