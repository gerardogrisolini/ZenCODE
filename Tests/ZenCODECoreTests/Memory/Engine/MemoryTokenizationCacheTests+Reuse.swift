//
//  MemoryTokenizationCacheTests+Reuse.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODERuntime

extension MemoryTokenizationCacheTests {
    // MARK: (b) Reuse

    @Test func secondRetrievalOnAnUnchangedGraphTokenizesNothing() async throws {
        let graph = try await TokenizationFixture.embeddedGraph()
        let cache = MemoryTokenizationCache()
        let engine = MemoryEngine(
            graph: graph,
            lexicalIndex: BM25MemoryIndex(tokenizationCache: cache),
            embedder: DeterministicHashEmbeddingProvider(dimensions: 64),
            queryAnalyzer: FixtureAnalyzer()
        )

        _ = try await engine.retrieveAndSelectDetailed("How does MemoryEngine recall work?", scope: .all)
        let cold = cache.statistics
        let active = graph.memories.values.filter(\.active)
        // The searchable texts of the BM25 corpus and the contents the
        // entity ranking reads.
        #expect(cold.tokenizations == Set(active.map(\.searchableText) + active.map(\.content)).count)

        // Another prompt, both recall branches, and the same graph decoded
        // again from disk: new strings with the same bytes.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("memory.graph.json")
        try await JSONMemoryPersistence(url: file).save(graph)
        let reloaded = try await JSONMemoryPersistence(url: file).load()

        _ = try await engine.retrieveAndSelectDetailed("validazione dei test su Linux", scope: .all)
        _ = try await engine.retrieveAndSelectDetailed("Swift actors", scope: .all, includeSemantic: false)
        _ = try await engine.lexicalContextReadOnly(for: "BM25 corpus tokenizer", scope: .all, graph: reloaded)
        _ = try await engine.searchReadOnlyDetailed("MemoryEngine", scope: .all, graph: reloaded, limit: 20)

        let warm = cache.statistics
        #expect(warm.tokenizations == cold.tokenizations)
        #expect(warm.hits > cold.hits)
        #expect(warm.entryCount == cold.entryCount)
    }

    // MARK: (c) Changed and removed entries

    @Test func changedEntryIsTokenizedAgainAndRemovedEntryIsNotUsed() async throws {
        var memories = TokenizationFixture.memories()
        let cache = MemoryTokenizationCache()
        _ = MemoryLexicalCorpus(memories: memories, tokenizationCache: cache)
        let before = cache.statistics.tokenizations

        let editedIndex = try #require(memories.firstIndex { $0.id == "fx-03" })
        var edited = memories[editedIndex]
        edited.content = "Quokka deployment notes: the release gate runs on Linux too."
        edited.refreshSearchText()
        memories[editedIndex] = edited
        let removed = memories.remove(at: try #require(memories.firstIndex { $0.id == "fx-07" }))

        let corpus = await MemoryLexicalCorpus.coalesced(memories: memories, tokenizationCache: cache)
        #expect(cache.statistics.tokenizations == before + 1)
        #expect(corpus.documents == referenceDocuments(memories))
        #expect(!corpus.documents.contains { $0.id == removed.id })

        // The removed entry's own word finds nothing; the edited one is found
        // by its new content and no longer by its old one.
        let removedOnly = MemorySearch.lexicalBM25(memories: memories, query: "flamingo", tokenizationCache: cache)
        #expect(removedOnly.isEmpty)
        let renamed = MemorySearch.lexicalBM25(memories: memories, query: "quokka", tokenizationCache: cache)
        #expect(renamed.map(\.id) == ["fx-03"])
        let stale = MemorySearch.lexicalBM25(memories: memories, query: "pelican", tokenizationCache: cache)
        #expect(!stale.contains { $0.id == "fx-03" })
        #expect(cache.statistics.tokenizations == before + 1)
    }

    // MARK: (d) Coalescing

    @Test(.timeLimit(.minutes(1)))
    func concurrentColdBuildsTokenizeEveryDocumentOnce() async throws {
        let gate = Gate()
        let cache = MemoryTokenizationCache(coalescedBuildHook: { await gate.pass() })
        let memories = TokenizationFixture.memories()
        let reference = referenceDocuments(memories)
        let distinct = Set(memories.filter(\.active).map(\.searchableText)).count

        let first = Task { await MemoryLexicalCorpus.coalesced(memories: memories, tokenizationCache: cache) }
        #expect(await eventuallyHolds { cache.statistics.buildsInFlight == 1 })
        let second = Task { await MemoryLexicalCorpus.coalesced(memories: memories, tokenizationCache: cache) }
        #expect(await eventuallyHolds { cache.statistics.coalescedWaits == distinct })
        await gate.open()

        #expect(await first.value.documents == reference)
        #expect(await second.value.documents == reference)
        let statistics = cache.statistics
        #expect(statistics.tokenizations == distinct)
        #expect(statistics.buildsInFlight == 0)
        #expect(statistics.entryCount == distinct)
    }

    @Test func concurrentRecallBranchesTokenizeEveryDocumentOnce() async throws {
        let graph = try await TokenizationFixture.embeddedGraph()
        let cache = MemoryTokenizationCache()
        let engine = MemoryEngine(
            graph: graph,
            lexicalIndex: BM25MemoryIndex(tokenizationCache: cache),
            embedder: DeterministicHashEmbeddingProvider(dimensions: 64)
        )
        let prompt = "MemoryEngine recall with BM25 and actors"
        // The two branches of the automatic recall race: the full retrieval
        // and the read-only lexical fallback.
        async let full = engine.retrieveAndSelectDetailed(prompt, scope: .all)
        async let fallback = engine.lexicalContextReadOnly(for: prompt, scope: .all, graph: graph)
        _ = try await (full, fallback)

        let active = graph.memories.values.filter(\.active)
        #expect(cache.statistics.tokenizations == Set(active.map(\.searchableText)).count)
        #expect(cache.statistics.buildsInFlight == 0)
    }

    // MARK: (e) Cancellation

    @Test(.timeLimit(.minutes(1)), arguments: [CancelledCaller.builder, .waiter])
    func cancelledCallerDoesNotCancelTheSharedBuild(cancelled: CancelledCaller) async throws {
        let gate = Gate()
        let observed = BuildObservation()
        let cache = MemoryTokenizationCache(coalescedBuildHook: {
            await gate.pass()
            observed.record(cancelled: Task.isCancelled)
        })
        let memories = TokenizationFixture.memories()
        let reference = referenceDocuments(memories)
        let distinct = Set(memories.filter(\.active).map(\.searchableText)).count

        let builder = Task { await MemoryLexicalCorpus.coalesced(memories: memories, tokenizationCache: cache) }
        #expect(await eventuallyHolds { cache.statistics.buildsInFlight == 1 })
        let waiter = Task { await MemoryLexicalCorpus.coalesced(memories: memories, tokenizationCache: cache) }
        #expect(await eventuallyHolds { cache.statistics.coalescedWaits == distinct })

        switch cancelled {
        case .builder: builder.cancel()
        case .waiter: waiter.cancel()
        }
        await gate.open()

        // Both return once the build completes, the cancelled one included,
        // each with the complete corpus.
        #expect(await waiter.value.documents == reference)
        #expect(await builder.value.documents == reference)
        #expect(observed.cancelledBuilds == 0)
        #expect(observed.builds == 1)
        #expect(cache.statistics.tokenizations == distinct)
        #expect(cache.statistics.buildsInFlight == 0)
    }

    enum CancelledCaller: Sendable, CustomTestStringConvertible {
        case builder
        case waiter

        var testDescription: String {
            switch self {
            case .builder: "builder"
            case .waiter: "waiter"
            }
        }
    }

    // MARK: (f) Eviction and limits

    @Test func evictsTheLeastRecentlyUsedTextsBeyondTheEntryLimit() {
        let cache = MemoryTokenizationCache(maximumEntries: 3)
        _ = cache.tokenizationsWithoutCoalescing(of: ["alpha one", "beta two", "gamma three"])
        // A lookup refreshes "alpha one": "beta two" is now the oldest.
        _ = cache.tokenizationsWithoutCoalescing(of: ["alpha one"])
        _ = cache.tokenizationsWithoutCoalescing(of: ["delta four"])

        #expect(cache.contains("alpha one"))
        #expect(!cache.contains("beta two"))
        #expect(cache.contains("gamma three"))
        #expect(cache.contains("delta four"))
        let statistics = cache.statistics
        #expect(statistics.entryCount == 3)
        #expect(statistics.evictions == 1)
        #expect(statistics.tokenizations == 4)
        #expect(statistics.hits == 1)

        // The evicted text is tokenized again, and evicts the next oldest.
        _ = cache.tokenizationsWithoutCoalescing(of: ["beta two"])
        #expect(!cache.contains("gamma three"))
        #expect(cache.statistics.tokenizations == 5)
        #expect(cache.statistics.entryCount == 3)
    }

    @Test func evictionBringsTheEntryCountDownToTheLowWaterMark() {
        let limit = 100
        let target = MemoryTokenizationCache.lowWaterMark(of: limit)
        #expect(target == 90)
        let cache = MemoryTokenizationCache(maximumEntries: limit)
        let texts = (0 ..< limit + 1).map { "entry number \($0)" }

        // Up to the limit nothing is evicted.
        _ = cache.tokenizationsWithoutCoalescing(of: Array(texts.prefix(limit)))
        #expect(cache.statistics.entryCount == limit)
        #expect(cache.statistics.evictions == 0)

        // One more text exceeds it: the oldest go until the mark, not just one.
        _ = cache.tokenizationsWithoutCoalescing(of: [texts[limit]])
        let statistics = cache.statistics
        #expect(statistics.entryCount == target)
        #expect(statistics.evictions == limit + 1 - target)
        // The survivors are the most recently stored texts, in order.
        let oldestSurvivor = texts.count - target
        for (index, text) in texts.enumerated() {
            #expect(cache.contains(text) == (index >= oldestSurvivor), "text \(index)")
        }

        // The room made by the eviction is filled without evicting again.
        let refill = (0 ..< limit - target).map { "refill number \($0)" }
        _ = cache.tokenizationsWithoutCoalescing(of: refill)
        #expect(cache.statistics.entryCount == limit)
        #expect(cache.statistics.evictions == statistics.evictions)
        #expect(refill.allSatisfy(cache.contains))
        #expect(cache.contains(texts[limit]))
    }

    @Test func evictionHonoursRecencyOfLookupsAtTheLowWaterMark() async {
        let cache = MemoryTokenizationCache(maximumEntries: 20)
        let texts = (0 ..< 20).map { "stored text \($0)" }
        _ = await cache.tokenizations(of: texts)
        // The oldest text is looked up again: it is now the most recent but one.
        _ = await cache.tokenizations(of: [texts[0]])
        _ = await cache.tokenizations(of: ["overflowing text"])

        let target = MemoryTokenizationCache.lowWaterMark(of: 20)
        #expect(target == 18)
        #expect(cache.statistics.entryCount == target)
        #expect(cache.contains("overflowing text"))
        #expect(cache.contains(texts[0]))
        // 21 texts, 3 evicted: the three least recently used are 1, 2 and 3.
        for index in 1 ... 3 {
            #expect(!cache.contains(texts[index]), "text \(index)")
        }
        for index in 4 ..< 20 {
            #expect(cache.contains(texts[index]), "text \(index)")
        }
    }

    @Test func evictionBringsTheEstimatedBytesDownToTheLowWaterMark() {
        let texts = (0 ..< 12).map { "entry \($0) about actors" }
        let costs = texts.map {
            MemoryTokenizationCache.estimatedBytes(text: $0, tokenization: MemoryTextTokenization(text: $0))
        }
        // The first ten texts fill the budget exactly: nothing is evicted yet.
        let limit = costs.prefix(10).reduce(0, +)
        let target = MemoryTokenizationCache.lowWaterMark(of: limit)
        #expect(target < limit)
        let cache = MemoryTokenizationCache(maximumEstimatedBytes: limit)
        for text in texts.prefix(10) {
            _ = cache.tokenizationsWithoutCoalescing(of: [text])
        }
        #expect(cache.statistics.estimatedBytes == limit)
        #expect(cache.statistics.evictions == 0)

        _ = cache.tokenizationsWithoutCoalescing(of: [texts[10]])
        let statistics = cache.statistics
        #expect(statistics.estimatedBytes <= target)
        // The mark leaves a margin of more than one text: at least two were
        // evicted, where eviction just below the limit would have evicted one.
        #expect(statistics.evictions >= 2)
        // What remains is exactly the most recent texts, down to the newest.
        let survivors = texts.prefix(11).filter(cache.contains)
        #expect(survivors == Array(texts.prefix(11).suffix(survivors.count)))
        #expect(survivors.last == texts[10])
        let costByText = Dictionary(uniqueKeysWithValues: zip(texts, costs))
        #expect(statistics.estimatedBytes == survivors.reduce(0) { $0 + (costByText[$1] ?? 0) })

        // A text larger than the whole budget is returned but not retained.
        let oversized = String(repeating: "oversized tokenization payload ", count: 200)
        let result = cache.tokenizationsWithoutCoalescing(of: [oversized])
        #expect(result == [MemoryTextTokenization(text: oversized)])
        #expect(!cache.contains(oversized))
        #expect(cache.statistics.estimatedBytes <= target)
    }

    @Test func lowWaterMarkIsNinetyPercentRoundedUp() {
        #expect(MemoryTokenizationCache.lowWaterMark(of: 0) == 0)
        #expect(MemoryTokenizationCache.lowWaterMark(of: -5) == 0)
        // Below 10 there is no margin: eviction stops exactly at the limit.
        for limit in 1 ... 9 {
            #expect(MemoryTokenizationCache.lowWaterMark(of: limit) == limit)
        }
        #expect(MemoryTokenizationCache.lowWaterMark(of: 10) == 9)
        #expect(MemoryTokenizationCache.lowWaterMark(of: 100) == 90)
        #expect(MemoryTokenizationCache.lowWaterMark(of: 32 * 1_024 * 1_024) == 30_198_989)
        #expect(MemoryTokenizationCache.lowWaterMark(of: .max) < .max)
    }

    @Test func defaultLimitsHoldTheTextsOfALargeGraph() {
        // Two texts per entry: a graph of several thousand entries must not
        // evict itself between two retrievals.
        #expect(MemoryTokenizationCache.defaultMaximumEntries == 32_768)
        #expect(MemoryTokenizationCache.defaultMaximumEstimatedBytes == 32 * 1_024 * 1_024)
        let cache = MemoryTokenizationCache()
        #expect(cache.maximumEntries == MemoryTokenizationCache.defaultMaximumEntries)
        #expect(cache.maximumEstimatedBytes == MemoryTokenizationCache.defaultMaximumEstimatedBytes)
    }

    @Test func coalescedLookupsRefreshRecencyToo() async {
        let cache = MemoryTokenizationCache(maximumEntries: 2)
        _ = await cache.tokenizations(of: ["one", "two"])
        _ = await cache.tokenizations(of: ["one"])
        _ = await cache.tokenizations(of: ["three"])
        #expect(cache.contains("one"))
        #expect(!cache.contains("two"))
        #expect(cache.contains("three"))
        // A text repeated in one call is tokenized once.
        _ = await cache.tokenizations(of: ["four", "four"])
        #expect(cache.statistics.tokenizations == 4)
    }

    @Test func zeroLimitRetainsNothingAndStaysCorrect() async {
        let memories = TokenizationFixture.memories()
        let reference = referenceDocuments(memories)
        let cache = MemoryTokenizationCache(maximumEntries: 0)
        #expect(MemoryLexicalCorpus(memories: memories, tokenizationCache: cache).documents == reference)
        #expect(await MemoryLexicalCorpus.coalesced(memories: memories, tokenizationCache: cache).documents == reference)
        #expect(cache.statistics.entryCount == 0)
        #expect(cache.statistics.tokenizations == 2 * Set(memories.filter(\.active).map(\.searchableText)).count)
    }

    @Test func corpusLargerThanTheCacheStaysIdentical() async {
        let memories = TokenizationFixture.memories()
        let reference = referenceDocuments(memories)
        let cache = MemoryTokenizationCache(maximumEntries: 5)
        for _ in 0..<2 {
            #expect(await MemoryLexicalCorpus.coalesced(memories: memories, tokenizationCache: cache).documents == reference)
            #expect(MemoryLexicalCorpus(memories: memories, tokenizationCache: cache).documents == reference)
        }
        #expect(cache.statistics.entryCount == 5)
    }

    @Test func keysCompareBytesNotCanonicalEquivalence() {
        let composed = "caff\u{E9} ristretto"
        let decomposed = "caffe\u{301} ristretto"
        #expect(composed == decomposed)
        let cache = MemoryTokenizationCache()
        _ = cache.tokenizationsWithoutCoalescing(of: [composed])
        #expect(cache.contains(composed))
        #expect(!cache.contains(decomposed))
        #expect(cache.tokenizationsWithoutCoalescing(of: [decomposed]) == [MemoryTextTokenization(text: decomposed)])
        #expect(cache.statistics.tokenizations == 2)
    }

    @Test(arguments: ["", "a", "seven b", "exactly8", "nine byte", String(repeating: "è lunga ", count: 37) + "x"])
    func keysOfTheSameBytesInAnotherStorageAreEqual(text: String) {
        let copy = String(decoding: Array(text.utf8), as: UTF8.self)
        #expect(MemoryTokenizationKey(text) == MemoryTokenizationKey(copy))
        #expect(MemoryTokenizationKey(text).hashValue == MemoryTokenizationKey(copy).hashValue)
        #expect(MemoryTokenizationKey(text) != MemoryTokenizationKey(text + "!"))
    }
}
