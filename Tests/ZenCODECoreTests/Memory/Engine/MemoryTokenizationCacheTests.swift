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
        let memories = TokenizationFixture.memories()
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

                    for query in TokenizationFixture.queries {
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
                        queries: TokenizationFixture.queries,
                        scope: scope,
                        limit: 50,
                        requireActive: requireActive,
                        tokenizationCache: cache
                    )
                    let coalescedBatch = await MemorySearch.coalescedLexicalBM25(
                        memories: memories,
                        queries: TokenizationFixture.queries,
                        scope: scope,
                        limit: 50,
                        requireActive: requireActive,
                        tokenizationCache: cache
                    )
                    let expectedBatch = TokenizationFixture.queries.map { query -> [String] in
                        let tokens = MemorySearch.tokens(query)
                        return tokens.isEmpty ? [] : bits(reference.bm25(queryTokens: tokens, limit: 50, k1: 1.2, b: 0.75))
                    }
                    #expect(batch.map(bits) == expectedBatch, "\(label)")
                    #expect(coalescedBatch.map(bits) == expectedBatch, "\(label)")

                    let retrieval = await MemoryLexicalRetrieval.coalesced(
                        memories: memories,
                        queries: TokenizationFixture.queries,
                        scope: scope,
                        requireActive: requireActive,
                        tokenizationCache: cache
                    )
                    let ids = Set(memories.map(\.id))
                    let terms = Set(TokenizationFixture.queries.flatMap(MemorySearch.tokens))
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
        let graph = try await TokenizationFixture.embeddedGraph()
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
                for prompt in TokenizationFixture.prompts {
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
}

// MARK: - Fixtures

enum TokenizationFixture {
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
struct FixtureAnalyzer: MemoryQueryAnalyzer {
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
actor Gate {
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
final class BuildObservation: Sendable {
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

func referenceDocuments(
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
