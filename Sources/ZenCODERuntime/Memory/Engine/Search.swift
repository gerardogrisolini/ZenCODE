//  Created by Gerardo Grisolini on 30/05/26.
//
import Foundation

package struct ScoredMemoryID: Codable, Sendable, Equatable {
    public var id: String
    public var score: Float

    public init(id: String, score: Float) {
        self.id = id
        self.score = score
    }
}

extension Sequence where Element == ScoredMemoryID {
    /// The `limit` best entries: by descending score, the id breaking a tie.
    func ranked(keeping limit: Int) -> [ScoredMemoryID] {
        Array(sorted {
            if $0.score == $1.score { return $0.id < $1.id }
            return $0.score > $1.score
        }.prefix(limit))
    }
}

struct MemoryCandidate: Sendable, Equatable {
    public var memory: EngineMemoryEntry
    public var score: Float

    public init(memory: EngineMemoryEntry, score: Float) {
        self.memory = memory
        self.score = score
    }
}

/// The evidence a retrieval candidate carries for the query, as the minimum
/// evidence recall gate (``MemoryEngineConfiguration/recallMinimumLexicalEvidenceRatio``,
/// ``MemoryEngineConfiguration/recallMinimumSemanticSimilarity``,
/// ``MemoryEngineConfiguration/recallLexicalSupportMinimumSimilarity``) and a
/// measurement see it. It describes the candidate, it never scores it.
struct MemoryCandidateEvidence: Sendable, Equatable {
    /// Sum of the BM25 IDF of the distinct query terms the entry contains, over
    /// the active entries of the retrieval scope (`0` when it shares no term).
    /// It is the absolute value: the gate compares it with `ratio × idfMax(n)`
    /// (the maximum evidence of the corpus, reported with the retrieval).
    var lexical: Float
    /// Raw cosine between the first query embedding and the entry vector;
    /// `nil` when the semantic search did not run for this prompt or the entry
    /// has no vector of the same model and size.
    var semantic: Float?
    /// Whether a retrieval seed (a fused lexical/semantic/metadata hit) rather
    /// than an entry reached only through the graph cascade.
    var isSeed: Bool
}

/// The scale the lexical evidence of a retrieval is judged on: `n`, the
/// active entries of the retrieval scope the BM25 corpus is made of, and
/// `idfMax(n)`, the evidence of an entry that contains one term found in no
/// other entry. The relative lexical threshold of the recall gate
/// (``MemoryEngineConfiguration/recallMinimumLexicalEvidenceRatio``) is a
/// fraction of it.
struct MemoryLexicalScale: Sendable, Equatable {
    /// `n`: documents of the corpus; `0` when it was not built (no query token).
    let documentCount: Int
    /// `idfMax(n)`; `0` for an empty corpus.
    let maximumEvidence: Float

    init(documentCount: Int) {
        self.documentCount = max(0, documentCount)
        maximumEvidence = MemoryLexicalCorpus.maximumInverseDocumentFrequency(documentCount: documentCount)
    }

    static let empty = MemoryLexicalScale(documentCount: 0)

    /// The effective absolute threshold of `ratio`: `ratio × idfMax(n)`.
    func threshold(ratio: Float) -> Float { ratio * maximumEvidence }
}

enum MemorySearch {
    public static func cosineSimilarity(_ lhs: [Float], _ rhs: [Float]) -> Float {
        guard lhs.count == rhs.count, !lhs.isEmpty else { return 0 }
        var dot: Float = 0
        var lhsNorm: Float = 0
        var rhsNorm: Float = 0
        for index in lhs.indices {
            dot += lhs[index] * rhs[index]
            lhsNorm += lhs[index] * lhs[index]
            rhsNorm += rhs[index] * rhs[index]
        }
        guard lhsNorm > 0, rhsNorm > 0 else { return 0 }
        return dot / (sqrtf(lhsNorm) * sqrtf(rhsNorm))
    }

    /// Semantic ranking of the active, in-scope entries that carry a vector
    /// from `modelID`, best first.
    ///
    /// Sentence embeddings are anisotropic: the cosine of a prompt against
    /// unrelated entries is not 0 but a prompt-specific baseline (about 0.35 to
    /// 0.45 for a 4096-dimensional model) with a narrow spread, so an absolute
    /// `threshold` cannot tell a real match from the top of that noise band and
    /// a prompt with no relevant memory still yields a full list. With
    /// `minimumZScore > 0` the ranking is gated per prompt: a hit must stand
    /// out from the bulk of the prompt's similarity distribution by that many
    /// robust standard deviations (median and scaled median absolute
    /// deviation, which a handful of genuine matches cannot inflate), so a
    /// flat distribution yields no hit at all. The gate needs at least
    /// ``minimumGateSampleSize`` eligible vectors — below that a single
    /// outlier cannot reach the required z — and `threshold` always applies
    /// as an absolute floor on the raw cosine.
    public static func semantic(
        graph: MemoryGraph,
        queryEmbedding: [Float],
        modelID: String,
        scope: EngineMemoryScope = .all,
        threshold: Float = 0.4,
        minimumZScore: Float = 0,
        limit: Int = 10
    ) -> [ScoredMemoryID] {
        guard limit > 0 else { return [] }
        let scored = semanticSimilarities(
            graph: graph,
            queryEmbedding: queryEmbedding,
            modelID: modelID,
            scope: scope
        )
        guard !scored.isEmpty else { return [] }

        var floor = threshold
        if minimumZScore > 0, scored.count >= minimumGateSampleSize {
            // A degenerate spread means nothing stands out for this prompt.
            guard let gate = robustOutlierGate(scored.map(\.score), zScore: minimumZScore) else {
                return []
            }
            floor = max(floor, gate)
        }

        return scored
            .filter { $0.score >= floor }
            .ranked(keeping: limit)
    }

    /// Fewest eligible vectors for which the z-score gate is applied.
    static let minimumGateSampleSize = 8

    /// `median + z · scale`, where `scale` is the median absolute deviation
    /// scaled to the standard deviation of a normal distribution (× 1.4826),
    /// falling back to the standard deviation when more than half of the
    /// values coincide. `nil` when the values have no spread at all.
    static func robustOutlierGate(_ values: [Float], zScore: Float) -> Float? {
        guard values.count >= 2 else { return nil }
        let sorted = values.sorted()
        let median = medianOfSorted(sorted)
        let deviations = values.map { abs($0 - median) }.sorted()
        var scale = 1.4826 * medianOfSorted(deviations)
        if scale <= 0 {
            let mean = values.reduce(0, +) / Float(values.count)
            scale = sqrtf(values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(values.count))
        }
        guard scale > 0 else { return nil }
        return median + zScore * scale
    }

    private static func medianOfSorted(_ sorted: [Float]) -> Float {
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    /// Unfiltered, unsorted raw cosine of every eligible entry to the prompt.
    static func semanticSimilarities(
        graph: MemoryGraph,
        queryEmbedding: [Float],
        modelID: String,
        scope: EngineMemoryScope
    ) -> [ScoredMemoryID] {
        guard !queryEmbedding.isEmpty else { return [] }
        return graph.memories.values.compactMap { entry in
            guard entry.active,
                  scopeAllows(entry.scope, requested: scope),
                  let similarity = semanticSimilarity(of: entry, to: queryEmbedding, modelID: modelID) else {
                return nil
            }
            return ScoredMemoryID(id: entry.id, score: similarity)
        }
    }

    /// Raw cosine of `entry`'s vector to the query vector, or `nil` when the
    /// entry has no vector of `modelID` with the query's dimensions. The one
    /// definition of semantic eligibility shared by the ranking and by the
    /// candidate evidence.
    static func semanticSimilarity(
        of entry: EngineMemoryEntry,
        to queryEmbedding: [Float],
        modelID: String
    ) -> Float? {
        guard !queryEmbedding.isEmpty,
              entry.embeddingMatches(model: modelID),
              let embedding = entry.embedding,
              embedding.count == queryEmbedding.count else { return nil }
        return cosineSimilarity(queryEmbedding, embedding)
    }

    /// BM25 over `memories`. Inactive entries are skipped unless
    /// `requireActive` is `false`, which lets a lookup that was explicitly
    /// asked for archived entries rank them with the same scoring. The
    /// documents' tokenizations come from `tokenizationCache` (see
    /// ``MemoryTokenizationCache``), without waiting for a concurrent build.
    public static func lexicalBM25(
        memories: [EngineMemoryEntry],
        query: String,
        scope: EngineMemoryScope = .all,
        limit: Int = 10,
        k1: Float = 1.2,
        b: Float = 0.75,
        requireActive: Bool = true,
        tokenizationCache: MemoryTokenizationCache = .shared
    ) -> [ScoredMemoryID] {
        guard limit > 0 else { return [] }
        let queryTokens = tokens(query)
        guard !queryTokens.isEmpty else { return [] }
        return MemoryLexicalCorpus(
            memories: memories,
            scope: scope,
            requireActive: requireActive,
            tokenizationCache: tokenizationCache
        )
        .bm25(queryTokens: queryTokens, limit: limit, k1: k1, b: b)
    }

    /// BM25 of every query in `queries` over the same `memories`: one ranking
    /// per query, in order, each identical to
    /// ``lexicalBM25(memories:query:scope:limit:k1:b:requireActive:tokenizationCache:)`` for
    /// that query. The corpus is built once — and only when some query has
    /// tokens — and shared by all the queries.
    static func lexicalBM25(
        memories: [EngineMemoryEntry],
        queries: [String],
        scope: EngineMemoryScope = .all,
        limit: Int = 10,
        requireActive: Bool = true,
        tokenizationCache: MemoryTokenizationCache = .shared
    ) -> [[ScoredMemoryID]] {
        guard limit > 0 else { return queries.map { _ in [] } }
        var corpus: MemoryLexicalCorpus?
        var rankings: [[ScoredMemoryID]] = []
        rankings.reserveCapacity(queries.count)
        for query in queries {
            let queryTokens = tokens(query)
            guard !queryTokens.isEmpty else {
                rankings.append([])
                continue
            }
            let shared = corpus ?? MemoryLexicalCorpus(
                memories: memories,
                scope: scope,
                requireActive: requireActive,
                tokenizationCache: tokenizationCache
            )
            corpus = shared
            rankings.append(shared.bm25(queryTokens: queryTokens, limit: limit, k1: 1.2, b: 0.75))
        }
        return rankings
    }

    /// ``lexicalBM25(memories:queries:scope:limit:k1:b:requireActive:tokenizationCache:)``
    /// with the corpus built through the coalescing
    /// ``MemoryTokenizationCache/tokenizations(of:)``: a document a concurrent
    /// retrieval is already tokenizing is awaited, not tokenized again. Same
    /// rankings, in the same order, with the same scores.
    static func coalescedLexicalBM25(
        memories: [EngineMemoryEntry],
        queries: [String],
        scope: EngineMemoryScope = .all,
        limit: Int = 10,
        k1: Float = 1.2,
        b: Float = 0.75,
        requireActive: Bool = true,
        tokenizationCache: MemoryTokenizationCache = .shared
    ) async -> [[ScoredMemoryID]] {
        guard limit > 0 else { return queries.map { _ in [] } }
        return await MemoryLexicalRetrieval.coalesced(
            memories: memories,
            queries: queries,
            scope: scope,
            requireActive: requireActive,
            tokenizationCache: tokenizationCache
        )
        .rankings(limit: limit, k1: k1, b: b)
    }

    /// The best `limit` scores, ties broken by ID.
    private static func ranked(_ scores: [String: Float], limit: Int) -> [ScoredMemoryID] {
        Array(
            scores.map { ScoredMemoryID(id: $0.key, score: $0.value) }
                .sorted { $0.score == $1.score ? $0.id < $1.id : $0.score > $1.score }
                .prefix(limit)
        )
    }

    public static func reciprocalRankFusion(
        rankedLists: [[ScoredMemoryID]],
        rankConstant: Float = 60,
        limit: Int = 10
    ) -> [ScoredMemoryID] {
        guard limit > 0 else { return [] }
        var scores: [String: Float] = [:]
        for list in rankedLists where !list.isEmpty {
            for (rank, item) in list.enumerated() {
                scores[item.id, default: 0] += 1 / (rankConstant + Float(rank + 1))
            }
        }
        return ranked(scores, limit: limit)
    }

    /// Max-normalised score fusion (CombSUM). Every ranking's scores are divided
    /// by that ranking's top score, so each list contributes values in `(0, 1]`
    /// regardless of its native scale (BM25 weights, cosines), and the
    /// per-entry contributions are summed. Unlike reciprocal-rank fusion the
    /// shape of each ranking survives: a hit that dominates one list keeps a
    /// score no mid-ranked entry of two lists can reach, while an entry near
    /// the top of both lists still outranks the top of either. Lists with a
    /// non-positive top score contribute nothing.
    public static func normalizedScoreFusion(
        rankedLists: [[ScoredMemoryID]],
        limit: Int = 10
    ) -> [ScoredMemoryID] {
        guard limit > 0 else { return [] }
        var scores: [String: Float] = [:]
        for list in rankedLists {
            guard let top = list.map(\.score).max(), top > 0 else { continue }
            for item in list where item.score > 0 {
                scores[item.id, default: 0] += item.score / top
            }
        }
        return ranked(scores, limit: limit)
    }

    /// Creates a lightweight ranking from analyzer-produced tags and entities. Exact tag matches
    /// are strongest; entity token matches in content provide an additional lexical signal.
    /// The contents' tokenizations come from `tokenizationCache`.
    public static func metadataRanking(
        memories: [EngineMemoryEntry],
        tags: [String],
        entities: [String],
        scope: EngineMemoryScope = .all,
        limit: Int = 10,
        tokenizationCache: MemoryTokenizationCache = .shared
    ) -> [ScoredMemoryID] {
        guard limit > 0, !tags.isEmpty || !entities.isEmpty else { return [] }
        let wantedTags = Set(tags.map { $0.lowercased() })
        let entityTokens = entities.flatMap(tokens)

        let eligible = memories.filter { $0.active && scopeAllows($0.scope, requested: scope) }
        // Without entity tokens nothing can match: skip tokenizing the content.
        let contents = entityTokens.isEmpty
            ? []
            : tokenizationCache.tokenizationsWithoutCoalescing(of: eligible.map(\.content))
        return eligible.enumerated().compactMap { position, memory -> ScoredMemoryID? in
            let memoryTags = Set(memory.tags.map { $0.lowercased() })
            let tagMatches = wantedTags.intersection(memoryTags).count
            var entityMatches = 0
            if !entityTokens.isEmpty {
                // The distinct tokens of the content are the keys of its term
                // frequencies.
                let documentTerms = contents[position].termFrequencies
                entityMatches = entityTokens.reduce(into: 0) { count, token in
                    if documentTerms[token] != nil { count += 1 }
                }
            }
            let score = Float(tagMatches) * 2 + Float(entityMatches)
            return score > 0 ? ScoredMemoryID(id: memory.id, score: score) : nil
        }
        .ranked(keeping: limit)
    }

    public static func tokens(_ text: String) -> [String] {
        MemoryTokenizer.tokens(text)
    }

    public static func scopeAllows(_ memoryScope: EngineMemoryScope, requested: EngineMemoryScope) -> Bool {
        switch requested {
        case .all: true
        case .project: memoryScope == .project || memoryScope == .all
        case .global: memoryScope == .global || memoryScope == .all
        }
    }
}
