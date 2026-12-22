import Foundation

/// The BM25 documents of a memory set, built once so that several queries over
/// the same set — the queries of one retrieval — share them. A document is an
/// eligible entry (active unless `requireActive` is `false`, and allowed by
/// `scope`) with the term frequencies and the token count of its
/// `searchableText`, in the order of the memories given.
///
/// Transient by design: a corpus lives for one ranking call. What it is built
/// from, the tokenization of each `searchableText` (its term frequencies and
/// token count), is kept between calls by a ``MemoryTokenizationCache``,
/// keyed by the exact text, so an unchanged entry is not tokenized again by
/// the next corpus — the other branch of the recall race, the next turn —
/// while an edited one is. The cache is in process and bounded (a number of
/// texts and estimated bytes, least recently used evicted first), and nothing
/// derived from ``MemoryTokenizer`` is persisted: the graph files, their
/// format and `graph_version` are unaffected. A corpus is the same whether its
/// tokenizations were cached or not.
struct MemoryLexicalCorpus: Sendable {
    struct Document: Sendable, Equatable {
        let id: String
        let termFrequencies: [String: Int]
        let length: Int
    }

    let documents: [Document]
    /// Mean token count of `documents`; `0` when there are none.
    let averageLength: Float

    /// The corpus of `memories`, with the tokenizations `tokenizationCache`
    /// has or makes now; a document a concurrent build is tokenizing is
    /// tokenized again rather than awaited (see
    /// ``coalesced(memories:scope:requireActive:tokenizationCache:)``).
    init(
        memories: [EngineMemoryEntry],
        scope: EngineMemoryScope = .all,
        requireActive: Bool = true,
        tokenizationCache: MemoryTokenizationCache = .shared
    ) {
        let eligible = Self.eligible(memories, scope: scope, requireActive: requireActive)
        self.init(
            eligible: eligible,
            tokenizations: tokenizationCache.tokenizationsWithoutCoalescing(of: eligible.map(\.searchableText))
        )
    }

    /// The corpus of `memories`, built through the coalescing
    /// ``MemoryTokenizationCache/tokenizations(of:)``: the documents a
    /// concurrent build is already tokenizing are awaited, so two retrievals
    /// building the same corpus at once tokenize each document once.
    static func coalesced(
        memories: [EngineMemoryEntry],
        scope: EngineMemoryScope = .all,
        requireActive: Bool = true,
        tokenizationCache: MemoryTokenizationCache = .shared
    ) async -> MemoryLexicalCorpus {
        let eligible = Self.eligible(memories, scope: scope, requireActive: requireActive)
        let tokenizations = await tokenizationCache.tokenizations(of: eligible.map(\.searchableText))
        return MemoryLexicalCorpus(eligible: eligible, tokenizations: tokenizations)
    }

    /// A corpus of the given documents, in order.
    init(documents: [Document]) {
        self.documents = documents
        averageLength = documents.isEmpty
            ? 0
            : Float(documents.reduce(0) { $0 + $1.length }) / Float(documents.count)
    }

    private init(eligible: [EngineMemoryEntry], tokenizations: [MemoryTextTokenization]) {
        self.init(documents: zip(eligible, tokenizations).map { entry, tokenization in
            Document(id: entry.id, termFrequencies: tokenization.termFrequencies, length: tokenization.length)
        })
    }

    private static func eligible(
        _ memories: [EngineMemoryEntry],
        scope: EngineMemoryScope,
        requireActive: Bool
    ) -> [EngineMemoryEntry] {
        memories.filter { (!requireActive || $0.active) && MemorySearch.scopeAllows($0.scope, requested: scope) }
    }

    /// The BM25 inverse document frequency of a term found in
    /// `documentFrequency` of `documentCount` documents. The single definition
    /// of the formula: the BM25 score and the candidate lexical evidence both
    /// use it.
    static func inverseDocumentFrequency(documentCount n: Float, documentFrequency df: Float) -> Float {
        logf(1 + (n - df + 0.5) / (df + 0.5))
    }

    /// `idfMax(n)`: the largest IDF a single term can have in a corpus of
    /// `documentCount` documents, that of a term found in exactly one of them
    /// (`ln(1 + (n - 0.5) / 1.5)`: 5.46 for 353 documents, 2.64 for 20). The
    /// scale the relative lexical threshold of the recall gate is taken on
    /// (``MemoryEngineConfiguration/recallMinimumLexicalEvidenceRatio``); `0`
    /// for an empty corpus, where no term has an IDF.
    static func maximumInverseDocumentFrequency(documentCount: Int) -> Float {
        guard documentCount > 0 else { return 0 }
        return inverseDocumentFrequency(documentCount: Float(documentCount), documentFrequency: 1)
    }

    /// How many documents contain each of `terms`; a term in no document is
    /// absent from the result.
    func documentFrequencies(of terms: Set<String>) -> [String: Int] {
        var documentFrequency: [String: Int] = [:]
        for document in documents {
            for term in terms where document.termFrequencies[term] != nil {
                documentFrequency[term, default: 0] += 1
            }
        }
        return documentFrequency
    }

    /// Lexical evidence of the documents `ids` for the query `terms`: for each
    /// document, the sum of the IDF (over this corpus) of the distinct terms it
    /// contains. A document with no term — or an id outside the corpus — gets
    /// `0`. The terms are summed in sorted order so the value does not depend
    /// on the run's hash seed.
    func lexicalEvidence(terms: Set<String>, ids: Set<String>) -> [String: Float] {
        var evidence: [String: Float] = Dictionary(uniqueKeysWithValues: ids.map { ($0, Float(0)) })
        guard !terms.isEmpty, !documents.isEmpty else { return evidence }

        let n = Float(documents.count)
        let documentFrequency = documentFrequencies(of: terms)
        let weighted: [(term: String, idf: Float)] = terms.sorted().compactMap { term in
            guard let df = documentFrequency[term] else { return nil }
            return (term, Self.inverseDocumentFrequency(documentCount: n, documentFrequency: Float(df)))
        }
        for document in documents where ids.contains(document.id) {
            var sum: Float = 0
            for (term, idf) in weighted where document.termFrequencies[term] != nil {
                sum += idf
            }
            evidence[document.id] = sum
        }
        return evidence
    }

    /// BM25 of the already tokenized query over the documents, best first,
    /// ties broken by id.
    func bm25(queryTokens: [String], limit: Int, k1: Float, b: Float) -> [ScoredMemoryID] {
        guard limit > 0, !queryTokens.isEmpty, !documents.isEmpty, averageLength > 0 else { return [] }

        let documentFrequency = documentFrequencies(of: Set(queryTokens))

        let n = Float(documents.count)
        return documents.compactMap { document -> ScoredMemoryID? in
            guard document.length > 0 else { return nil }
            var score: Float = 0
            for token in queryTokens {
                guard let tfValue = document.termFrequencies[token], tfValue > 0 else { continue }
                let df = Float(documentFrequency[token] ?? 0)
                let idf = Self.inverseDocumentFrequency(documentCount: n, documentFrequency: df)
                let tf = Float(tfValue)
                let dl = Float(document.length)
                let denominator = tf + k1 * (1 - b + b * dl / averageLength)
                score += idf * (tf * (k1 + 1)) / denominator
            }
            return score > 0 ? ScoredMemoryID(id: document.id, score: score) : nil
        }
        .sorted {
            if $0.score == $1.score { return $0.id < $1.id }
            return $0.score > $1.score
        }
        .prefix(limit)
        .map { $0 }
    }
}

/// The queries of one retrieval, tokenized once, together with the corpus they
/// rank. The default BM25 rankings and the lexical evidence of the recall gate
/// both read it, so a retrieval builds the corpus of the memories a single time
/// instead of once for the ranking and once more for the evidence (the
/// tokenization of the memories dominates the cost of a cold lexical
/// retrieval; the ``MemoryTokenizationCache`` the corpus is built through
/// spares it to the following ones).
///
/// The rankings are those of ``MemorySearch/lexicalBM25(memories:queries:scope:limit:k1:b:requireActive:tokenizationCache:)``
/// (the same corpus function, so identical scores and order) and the evidence
/// that of ``MemoryLexicalCorpus/lexicalEvidence(terms:ids:)`` over the union
/// of the query terms. Transient, like the corpus.
struct MemoryLexicalRetrieval: Sendable {
    /// The tokens of each query, in order; empty for a query with none.
    let queryTokens: [[String]]
    /// The documents of the eligible memories. `nil` when no query has tokens:
    /// nothing can then rank or be evidenced, and the memories are not
    /// tokenized at all.
    let corpus: MemoryLexicalCorpus?

    /// The retrieval of `queries` over `memories`, its corpus built without
    /// waiting for a concurrent build (see
    /// ``MemoryLexicalCorpus/init(memories:scope:requireActive:tokenizationCache:)``).
    init(
        memories: [EngineMemoryEntry],
        queries: [String],
        scope: EngineMemoryScope = .all,
        requireActive: Bool = true,
        tokenizationCache: MemoryTokenizationCache = .shared
    ) {
        let queryTokens = queries.map(MemorySearch.tokens)
        let corpus = queryTokens.contains { !$0.isEmpty }
            ? MemoryLexicalCorpus(
                memories: memories,
                scope: scope,
                requireActive: requireActive,
                tokenizationCache: tokenizationCache
            )
            : nil
        self.init(queryTokens: queryTokens, corpus: corpus)
    }

    /// The retrieval of `queries` over `memories`, its corpus built through
    /// ``MemoryLexicalCorpus/coalesced(memories:scope:requireActive:tokenizationCache:)``.
    /// Identical to the synchronous initializer for the same arguments.
    static func coalesced(
        memories: [EngineMemoryEntry],
        queries: [String],
        scope: EngineMemoryScope = .all,
        requireActive: Bool = true,
        tokenizationCache: MemoryTokenizationCache = .shared
    ) async -> MemoryLexicalRetrieval {
        let queryTokens = queries.map(MemorySearch.tokens)
        var corpus: MemoryLexicalCorpus?
        if queryTokens.contains(where: { !$0.isEmpty }) {
            corpus = await MemoryLexicalCorpus.coalesced(
                memories: memories,
                scope: scope,
                requireActive: requireActive,
                tokenizationCache: tokenizationCache
            )
        }
        return MemoryLexicalRetrieval(queryTokens: queryTokens, corpus: corpus)
    }

    private init(queryTokens: [[String]], corpus: MemoryLexicalCorpus?) {
        self.queryTokens = queryTokens
        self.corpus = corpus
    }

    /// BM25 of every query over the shared corpus: one ranking per query, in
    /// order, empty for a query without tokens.
    func rankings(limit: Int, k1: Float, b: Float) -> [[ScoredMemoryID]] {
        queryTokens.map { tokens in
            guard let corpus, !tokens.isEmpty else { return [] }
            return corpus.bm25(queryTokens: tokens, limit: limit, k1: k1, b: b)
        }
    }

    /// The lexical evidence of the documents `ids` for the union of the distinct
    /// terms of all the queries; empty when the queries have no term.
    func evidence(ids: Set<String>) -> [String: Float] {
        let terms = Set(queryTokens.joined())
        guard let corpus, !terms.isEmpty else { return [:] }
        return corpus.lexicalEvidence(terms: terms, ids: ids)
    }

    /// The scale the evidence is judged on: the size of the corpus it is taken
    /// over and the largest evidence a single term can give there. Empty when
    /// no query has tokens and the corpus was not built.
    var scale: MemoryLexicalScale {
        MemoryLexicalScale(documentCount: corpus?.documents.count ?? 0)
    }
}
