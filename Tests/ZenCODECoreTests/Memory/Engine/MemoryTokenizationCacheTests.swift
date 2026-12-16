//
//  MemoryTokenizationCacheTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The tokenization cache of the BM25 corpora: identical results with and
//  without it, reuse across retrievals, coalescing of concurrent cold builds,
//  cancellation, and the eviction policy. Every test injects its own cache and
//  asserts on that instance's counters only.
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODERuntime

@Suite struct MemoryTokenizationCacheTests {
    // MARK: (a) Equivalence

    @Test func corpusRankingsAndEvidenceMatchAFreshTokenization() async {
        let memories = Fixture.memories()
        let cache = MemoryTokenizationCache()

        for pass in ["cold", "warm"] {
            for scope in EngineMemoryScope.allCases {
                for requireActive in [true, false] {
                    let reference = MemoryLexicalCorpus(
                        documents: referenceDocuments(memories, scope: scope, requireActive: requireActive)
                    )
                    let synchronous = MemoryLexicalCorpus(
                        memories: memories,
                        scope: scope,
                        requireActive: requireActive,
                        tokenizationCache: cache
                    )
                    let coalesced = await MemoryLexicalCorpus.coalesced(
                        memories: memories,
                        scope: scope,
                        requireActive: requireActive,
                        tokenizationCache: cache
                    )
                    let label = "\(pass) \(scope) requireActive=\(requireActive)"
                    #expect(synchronous.documents == reference.documents, "\(label)")
                    #expect(coalesced.documents == reference.documents, "\(label)")
                    #expect(synchronous.averageLength.bitPattern == reference.averageLength.bitPattern, "\(label)")
                    #expect(coalesced.averageLength.bitPattern == reference.averageLength.bitPattern, "\(label)")

                    for query in Fixture.queries {
                        let tokens = MemorySearch.tokens(query)
                        let expected = bits(reference.bm25(queryTokens: tokens, limit: 50, k1: 1.2, b: 0.75))
                        let single = MemorySearch.lexicalBM25(
                            memories: memories,
                            query: query,
                            scope: scope,
                            limit: 50,
                            requireActive: requireActive,
                            tokenizationCache: cache
                        )
                        #expect(bits(single) == expected, "\(label) \(query)")
                    }
                    let batch = MemorySearch.lexicalBM25(
                        memories: memories,
                        queries: Fixture.queries,
                        scope: scope,
                        limit: 50,
                        requireActive: requireActive,
                        tokenizationCache: cache
                    )
                    let coalescedBatch = await MemorySearch.coalescedLexicalBM25(
                        memories: memories,
                        queries: Fixture.queries,
                        scope: scope,
                        limit: 50,
                        requireActive: requireActive,
                        tokenizationCache: cache
                    )
                    let expectedBatch = Fixture.queries.map { query -> [String] in
                        let tokens = MemorySearch.tokens(query)
                        return tokens.isEmpty ? [] : bits(reference.bm25(queryTokens: tokens, limit: 50, k1: 1.2, b: 0.75))
                    }
                    #expect(batch.map(bits) == expectedBatch, "\(label)")
                    #expect(coalescedBatch.map(bits) == expectedBatch, "\(label)")

                    let retrieval = await MemoryLexicalRetrieval.coalesced(
                        memories: memories,
                        queries: Fixture.queries,
                        scope: scope,
                        requireActive: requireActive,
                        tokenizationCache: cache
                    )
                    let ids = Set(memories.map(\.id))
                    let terms = Set(Fixture.queries.flatMap(MemorySearch.tokens))
                    #expect(
                        bits(retrieval.evidence(ids: ids)) == bits(reference.lexicalEvidence(terms: terms, ids: ids)),
                        "\(label)"
                    )
                    #expect(retrieval.scale == MemoryLexicalScale(documentCount: reference.documents.count), "\(label)")
                }

                let metadata = MemorySearch.metadataRanking(
                    memories: memories,
                    tags: ["swift", "memory"],
                    entities: ["MemoryEngine", "BM25 corpus", "actors"],
                    scope: scope,
                    limit: 50,
                    tokenizationCache: cache
                )
                let expectedMetadata = referenceMetadataRanking(
                    memories,
                    tags: ["swift", "memory"],
                    entities: ["MemoryEngine", "BM25 corpus", "actors"],
                    scope: scope,
                    limit: 50
                )
                #expect(bits(metadata) == bits(expectedMetadata), "\(pass) \(scope) metadata")
            }
        }
    }

    @Test func engineRetrievalIsIdenticalWithAndWithoutTheCache() async throws {
        let graph = try await Fixture.embeddedGraph()
        let embedder = DeterministicHashEmbeddingProvider(dimensions: 64)
        var gateOff = MemoryEngineConfiguration()
        gateOff.recallMinimumLexicalEvidenceRatio = nil
        gateOff.recallMinimumSemanticSimilarity = nil
        gateOff.recallLexicalSupportMinimumSimilarity = nil
        let analyzers: [any MemoryQueryAnalyzer] = [DirectMemoryQueryAnalyzer(), FixtureAnalyzer()]
        let workspace = MemoryGraphTarget.workspace(URL(fileURLWithPath: "/tmp/\(UUID().uuidString)"))
        let visibilities: [MemoryAuthorScope?] = [
            nil,
            MemoryAuthorScope(profileName: nil, graphTarget: workspace),
            MemoryAuthorScope(profileName: "Reviewer", graphTarget: workspace),
        ]

        for configuration in [MemoryEngineConfiguration(), gateOff] {
            for analyzer in analyzers {
                let cache = MemoryTokenizationCache()
                let cached = MemoryEngine(
                    graph: graph,
                    lexicalIndex: BM25MemoryIndex(tokenizationCache: cache),
                    embedder: embedder,
                    queryAnalyzer: analyzer,
                    configuration: configuration
                )
                let uncached = MemoryEngine(
                    graph: graph,
                    lexicalIndex: BM25MemoryIndex(tokenizationCache: MemoryTokenizationCache(maximumEntries: 0)),
                    embedder: embedder,
                    queryAnalyzer: analyzer,
                    configuration: configuration
                )
                for prompt in Fixture.prompts {
                    for scope in EngineMemoryScope.allCases {
                        for visibility in visibilities {
                            for includeSemantic in [true, false] {
                                let label = "\(prompt) \(scope) \(String(describing: visibility?.author)) semantic=\(includeSemantic)"
                                let expected = RetrievalSnapshot(try await uncached.retrieveAndSelectDetailed(
                                    prompt,
                                    scope: scope,
                                    includeSemantic: includeSemantic,
                                    visibility: visibility
                                ))
                                // Cold for the first combination, warm afterwards.
                                for _ in 0..<2 {
                                    let actual = RetrievalSnapshot(try await cached.retrieveAndSelectDetailed(
                                        prompt,
                                        scope: scope,
                                        includeSemantic: includeSemantic,
                                        visibility: visibility
                                    ))
                                    #expect(actual == expected, "\(label)")
                                }
                            }
                            let restricted = graph.restricted(to: visibility)
                            let expectedBlock = try await uncached.lexicalContextReadOnly(
                                for: prompt,
                                scope: scope,
                                graph: restricted
                            )
                            let block = try await cached.lexicalContextReadOnly(for: prompt, scope: scope, graph: restricted)
                            #expect(block == expectedBlock, "\(prompt) \(scope) lexical block")
                        }
                    }
                }
                #expect(cache.statistics.hits > 0)
            }
        }
    }

    // MARK: (b) Reuse

    @Test func secondRetrievalOnAnUnchangedGraphTokenizesNothing() async throws {
        let graph = try await Fixture.embeddedGraph()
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
        var memories = Fixture.memories()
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
        let memories = Fixture.memories()
        let reference = referenceDocuments(memories)
        let distinct = Set(memories.filter(\.active).map(\.searchableText)).count

        let first = Task { await MemoryLexicalCorpus.coalesced(memories: memories, tokenizationCache: cache) }
        #expect(try await eventually { cache.statistics.buildsInFlight == 1 })
        let second = Task { await MemoryLexicalCorpus.coalesced(memories: memories, tokenizationCache: cache) }
        #expect(try await eventually { cache.statistics.coalescedWaits == distinct })
        await gate.open()

        #expect(await first.value.documents == reference)
        #expect(await second.value.documents == reference)
        let statistics = cache.statistics
        #expect(statistics.tokenizations == distinct)
        #expect(statistics.buildsInFlight == 0)
        #expect(statistics.entryCount == distinct)
    }

    @Test func concurrentRecallBranchesTokenizeEveryDocumentOnce() async throws {
        let graph = try await Fixture.embeddedGraph()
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
        let memories = Fixture.memories()
        let reference = referenceDocuments(memories)
        let distinct = Set(memories.filter(\.active).map(\.searchableText)).count

        let builder = Task { await MemoryLexicalCorpus.coalesced(memories: memories, tokenizationCache: cache) }
        #expect(try await eventually { cache.statistics.buildsInFlight == 1 })
        let waiter = Task { await MemoryLexicalCorpus.coalesced(memories: memories, tokenizationCache: cache) }
        #expect(try await eventually { cache.statistics.coalescedWaits == distinct })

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
        let memories = Fixture.memories()
        let reference = referenceDocuments(memories)
        let cache = MemoryTokenizationCache(maximumEntries: 0)
        #expect(MemoryLexicalCorpus(memories: memories, tokenizationCache: cache).documents == reference)
        #expect(await MemoryLexicalCorpus.coalesced(memories: memories, tokenizationCache: cache).documents == reference)
        #expect(cache.statistics.entryCount == 0)
        #expect(cache.statistics.tokenizations == 2 * Set(memories.filter(\.active).map(\.searchableText)).count)
    }

    @Test func corpusLargerThanTheCacheStaysIdentical() async {
        let memories = Fixture.memories()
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

// MARK: - Fixtures

private enum Fixture {
    /// Fixed dates in the future: the age discount is then exactly 1 whatever
    /// the clock says, so two engines retrieving a few milliseconds apart
    /// weigh every entry identically.
    static let created = Date(timeIntervalSince1970: 4_102_444_800)

    static let specs: [(id: String, content: String, tags: [String], scope: EngineMemoryScope, author: String?, active: Bool, confidence: Float)] = [
        ("fx-01", "Swift actors protect mutable state; MemoryEngine is an actor.", ["swift", "actors"], .project, nil, true, 1),
        ("fx-02", "The BM25 corpus is tokenized by MemoryTokenizer with camel-case humps.", ["memory", "bm25"], .project, "Developer", true, 0.9),
        ("fx-03", "Pelican release notes: the release gate runs on macOS and Linux.", ["release"], .global, nil, true, 0.8),
        ("fx-04", "La validazione dei test gira in parallelo su Linux e macOS.", ["test", "linux"], .project, "Reviewer", true, 1),
        ("fx-05", "AgentCoreSessionRunner drives one turn of the agent loop.", ["agent"], .all, nil, true, 0.95),
        ("fx-06", "Recall memories are injected in a <project-memory> block before the turn.", ["memory", "recall"], .project, nil, true, 0.7),
        ("fx-07", "Flamingo: the archived note about the former intake checklist.", ["archive"], .project, nil, true, 0.6),
        ("fx-08", "Embedding requests to OpenRouter take 0.5-2 s at the median.", ["embedding"], .global, "Reviewer", true, 1),
        ("fx-09", "Tokenizer stems validated, validation and validazione to valid.", ["tokenizer"], .project, nil, true, 1),
        ("fx-10", "Actors and tasks: cancellation is cooperative in Swift concurrency.", ["swift", "concurrency"], .project, "Developer", true, 0.85),
        ("fx-11", "The memory graph JSON is written atomically with graph_version 4.", ["memory", "persistence"], .project, nil, true, 1),
        ("fx-12", "Linux deployment target: build with swift build on Ubuntu.", ["linux", "deployment"], .all, nil, true, 0.9),
        ("fx-13", "Deprecated global graph is never read by the memory engine.", ["memory"], .global, nil, false, 1),
        ("fx-14", "Old BM25 notes superseded by the evidence gate documentation.", ["bm25"], .project, nil, false, 0.5),
        ("fx-15", "Le memorie stabilizzate vengono richiamate automaticamente a ogni turno.", ["memoria"], .project, "Reviewer", true, 1),
        ("fx-16", "Testing with Swift Testing: suites run in parallel on macOS and Linux.", ["test", "swift"], .project, nil, true, 1),
        ("fx-17", "The evidence gate keeps seeds with lexical or semantic evidence.", ["recall", "gate"], .project, "Developer", true, 0.75),
        ("fx-18", "Vectors file stores binary16 components next to the graph JSON.", ["persistence", "vectors"], .project, nil, true, 1),
        ("fx-19", "MemoryEngine recall runs BM25 first, then semantic fusion.", ["memory", "bm25", "recall"], .project, nil, true, 1),
        ("fx-20", "Actors actors actors: repeated terms raise the BM25 term frequency.", ["actors"], .project, nil, true, 0.65),
        ("fx-21", "Il corpus BM25 viene tokenizzato una volta per retrieval.", ["bm25", "memoria"], .global, nil, true, 1),
        ("fx-22", "Profile visibility restricts recall to the entries a profile owns.", ["visibility"], .project, "Reviewer", true, 1),
        ("fx-23", "Short note.", [], .project, nil, true, 1),
        ("fx-24", "!!! ??? ...", [], .project, nil, true, 1),
    ]

    static let queries = [
        "swift actors concurrency",
        "MemoryEngine recall BM25",
        "validazione dei test",
        "Linux deployment target",
        "AgentCoreSessionRunner",
        "...",
        "",
        "memorie memoria memory",
    ]

    static let prompts = [
        "How does MemoryEngine recall work with BM25?",
        "validazione dei test su Linux",
        "Swift actors and cancellation",
        "ok",
    ]

    static func memories() -> [EngineMemoryEntry] {
        specs.map { spec in
            var entry = EngineMemoryEntry(
                id: spec.id,
                category: .fact,
                content: spec.content,
                tags: spec.tags,
                scope: spec.scope,
                createdAt: created,
                confidence: spec.confidence,
                author: spec.author
            )
            entry.active = spec.active
            return entry
        }
    }

    /// The fixture graph with the deterministic test embedder's vectors.
    static func embeddedGraph() async throws -> MemoryGraph {
        let embedder = DeterministicHashEmbeddingProvider(dimensions: 64)
        var graph = MemoryGraph()
        for var entry in memories() {
            entry.setEmbedding(try await embedder.embed(entry.content), model: embedder.modelID)
            graph.addMemory(entry)
        }
        return graph
    }
}

/// An analyzer that also produces tags and entities, so the metadata ranking
/// (which tokenizes the contents) takes part in the retrieval.
private struct FixtureAnalyzer: MemoryQueryAnalyzer {
    func analyze(_ prompt: String) async throws -> MemoryQueryPlan {
        MemoryQueryPlan(
            queries: [prompt, "memory recall"],
            tags: ["memory", "swift"],
            entities: ["MemoryEngine", "BM25", "actors"]
        )
    }
}

/// What a retrieval returns, with every score as its bit pattern.
private struct RetrievalSnapshot: Equatable {
    let shouldRecall: Bool
    let candidates: [String]
    let selected: [String]
    let seedIDs: Set<String>
    let evidence: [String: String]
    let documentCount: Int
    let maximumEvidence: UInt32
    let semanticRan: Bool

    init(_ result: (
        plan: MemoryQueryPlan,
        candidates: [MemoryCandidate],
        selected: [MemoryCandidate],
        seedIDs: Set<String>,
        evidence: [String: MemoryCandidateEvidence],
        lexicalScale: MemoryLexicalScale,
        semanticRan: Bool
    )) {
        shouldRecall = result.plan.shouldRecall
        candidates = result.candidates.map { "\($0.memory.id):\($0.score.bitPattern)" }
        selected = result.selected.map { "\($0.memory.id):\($0.score.bitPattern)" }
        seedIDs = result.seedIDs
        evidence = result.evidence.mapValues { evidence in
            "\(evidence.lexical.bitPattern)|\(evidence.semantic.map { String($0.bitPattern) } ?? "nil")|\(evidence.isSeed)"
        }
        documentCount = result.lexicalScale.documentCount
        maximumEvidence = result.lexicalScale.maximumEvidence.bitPattern
        semanticRan = result.semanticRan
    }
}

/// A gate the coalesced builds of a test wait at, opened by the test.
private actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func pass() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters = []
        for waiter in pending { waiter.resume() }
    }
}

/// What the builds of a cache saw once released: how many ran, and how many
/// ran in a cancelled task.
private final class BuildObservation: Sendable {
    private let counts = Mutex((builds: 0, cancelled: 0))

    func record(cancelled: Bool) {
        counts.withLock { counts in
            counts.builds += 1
            if cancelled { counts.cancelled += 1 }
        }
    }

    var builds: Int { counts.withLock { $0.builds } }
    var cancelledBuilds: Int { counts.withLock { $0.cancelled } }
}

// MARK: - Reference implementation (the corpus as built before the cache)

private func referenceDocuments(
    _ memories: [EngineMemoryEntry],
    scope: EngineMemoryScope = .all,
    requireActive: Bool = true
) -> [MemoryLexicalCorpus.Document] {
    memories
        .filter { (!requireActive || $0.active) && MemorySearch.scopeAllows($0.scope, requested: scope) }
        .map { entry in
            let tokens = MemoryTokenizer.tokens(entry.searchableText)
            var frequencies: [String: Int] = [:]
            for token in tokens { frequencies[token, default: 0] += 1 }
            return MemoryLexicalCorpus.Document(id: entry.id, termFrequencies: frequencies, length: tokens.count)
        }
}

private func referenceMetadataRanking(
    _ memories: [EngineMemoryEntry],
    tags: [String],
    entities: [String],
    scope: EngineMemoryScope,
    limit: Int
) -> [ScoredMemoryID] {
    let wantedTags = Set(tags.map { $0.lowercased() })
    let entityTokens = entities.flatMap(MemoryTokenizer.tokens)
    return memories.compactMap { memory -> ScoredMemoryID? in
        guard memory.active, MemorySearch.scopeAllows(memory.scope, requested: scope) else { return nil }
        let tagMatches = wantedTags.intersection(Set(memory.tags.map { $0.lowercased() })).count
        let documentTokens = Set(MemoryTokenizer.tokens(memory.content))
        let entityMatches = entityTokens.filter { documentTokens.contains($0) }.count
        let score = Float(tagMatches) * 2 + Float(entityMatches)
        return score > 0 ? ScoredMemoryID(id: memory.id, score: score) : nil
    }
    .sorted {
        if $0.score == $1.score { return $0.id < $1.id }
        return $0.score > $1.score
    }
    .prefix(limit)
    .map { $0 }
}

private func bits(_ ranking: [ScoredMemoryID]) -> [String] {
    ranking.map { "\($0.id):\($0.score.bitPattern)" }
}

private func bits(_ scores: [String: Float]) -> [String: UInt32] {
    scores.mapValues(\.bitPattern)
}

/// Polls `condition` until it holds, for at most 30 seconds.
private func eventually(_ condition: @Sendable () -> Bool) async throws -> Bool {
    let deadline = ContinuousClock.now + .seconds(30)
    while !condition() {
        guard ContinuousClock.now < deadline else { return false }
        try await Task.sleep(for: .milliseconds(2))
    }
    return true
}
