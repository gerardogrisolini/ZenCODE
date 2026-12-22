//
//  MemoryEngine+Evidence.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

extension MemoryEngine {
    /// The evidence of each candidate: its `lexical` evidence (computed over
    /// the corpus the BM25 ranks, the active entries of the retrieval scope,
    /// for the union of the distinct terms of all the retrieval queries) and
    /// its raw cosine to the first query embedding when the semantic search
    /// ran. Computed for the candidates only.
    static func candidateEvidence(
        for candidates: [MemoryCandidate],
        lexical: [String: Float],
        seedIDs: Set<String>,
        queryEmbedding: [Float]?,
        modelID: String?
    ) -> [String: MemoryCandidateEvidence] {
        guard !candidates.isEmpty else { return [:] }
        return Dictionary(uniqueKeysWithValues: candidates.map { candidate in
            let semantic: Float? = if let queryEmbedding, let modelID {
                MemorySearch.semanticSimilarity(of: candidate.memory, to: queryEmbedding, modelID: modelID)
            } else {
                nil
            }
            return (candidate.memory.id, MemoryCandidateEvidence(
                lexical: lexical[candidate.memory.id] ?? 0,
                semantic: semantic,
                isSeed: seedIDs.contains(candidate.memory.id)
            ))
        })
    }

    /// The candidates with enough evidence to be selected, in the same order.
    /// With the three thresholds `nil` the gate is off and every candidate
    /// stays. Otherwise a candidate must be a retrieval seed and
    /// - `lexicalOK` is its lexical evidence ≥ `minimumLexicalRatio × idfMax(n)`
    ///   (`lexicalScale`; with no ratio: any evidence at all, > 0). With no
    ///   document in the corpus (`n = 0`) the lexical rule selects nothing;
    /// - when the semantic search ran for the prompt *and* the candidate has a
    ///   cosine (a vector of the embedder's model), it is selectable if
    ///   `semanticOK || (lexicalOK && cosineOK)`, where `semanticOK` is cosine
    ///   ≥ `minimumSemantic` (with none: being a hit that passed the semantic
    ///   gate) and `cosineOK` is cosine ≥ `minimumLexicalSupportSimilarity`
    ///   (with none: always true), so a lexically supported entry that is far
    ///   from the query in the embedding space is rejected;
    /// - otherwise (no semantic search, an endpoint failure, `includeSemantic`
    ///   off, or a candidate without a vector of the model) only `lexicalOK`
    ///   decides and both cosine thresholds are ignored.
    ///
    /// The caller passes the cosine thresholds already resolved against the
    /// embedder's model (``MemoryEngineConfiguration/appliesSemanticThresholds(toModelID:)``):
    /// `nil` for a model they were not measured on.
    ///
    /// With `minimumLexicalSupportSimilarity` `nil` this is the plain
    /// "lexically or semantically supported" rule.
    static func filteringByMinimumEvidence(
        _ candidates: [MemoryCandidate],
        evidence: [String: MemoryCandidateEvidence],
        lexicalScale: MemoryLexicalScale,
        semanticRan: Bool,
        gatedSemanticHitIDs: Set<String>,
        minimumLexicalRatio: Float?,
        minimumSemantic: Float?,
        minimumLexicalSupportSimilarity: Float?
    ) -> [MemoryCandidate] {
        guard minimumLexicalRatio != nil || minimumSemantic != nil || minimumLexicalSupportSimilarity != nil else {
            return candidates
        }
        let lexicalThreshold = minimumLexicalRatio.map { lexicalScale.threshold(ratio: $0) }
        return candidates.filter { candidate in
            let id = candidate.memory.id
            guard let evidence = evidence[id], evidence.isSeed else { return false }
            // An empty corpus has no term to be evidenced by.
            let lexicalOK = lexicalScale.documentCount > 0
                && (lexicalThreshold.map { evidence.lexical >= $0 } ?? (evidence.lexical > 0))
            guard semanticRan, let cosine = evidence.semantic else { return lexicalOK }
            let semanticOK = minimumSemantic.map { cosine >= $0 } ?? gatedSemanticHitIDs.contains(id)
            guard !semanticOK else { return true }
            let cosineOK = minimumLexicalSupportSimilarity.map { cosine >= $0 } ?? true
            return lexicalOK && cosineOK
        }
    }

    /// The candidates the selector may choose from: scanning in order, the
    /// entries that are not seeds beyond the first `maximum` are dropped, so
    /// the slots they would take go to the following candidates. `nil` keeps
    /// every candidate.
    static func limitingGraphOnly(
        _ candidates: [MemoryCandidate],
        seedIDs: Set<String>,
        maximum: Int?
    ) -> [MemoryCandidate] {
        guard let maximum else { return candidates }
        var graphOnly = 0
        return candidates.filter { candidate in
            guard !seedIDs.contains(candidate.memory.id) else { return true }
            graphOnly += 1
            return graphOnly <= maximum
        }
    }

    /// The embedding of each query, in order, or the error its request ended
    /// with. Off the engine actor, so the requests run while the engine ranks
    /// locally; the caller handles the failures where it used to await them.
    static func embeddings(
        for queries: [String],
        using embedder: (any EmbeddingProvider)?
    ) async -> [Result<[Float], any Error>] {
        guard let embedder else { return [] }
        var embeddings: [Result<[Float], any Error>] = []
        embeddings.reserveCapacity(queries.count)
        for query in queries {
            do {
                embeddings.append(.success(try await embedder.embed(query)))
            } catch {
                embeddings.append(.failure(error))
            }
        }
        return embeddings
    }

    func retrievalQueries(from plan: MemoryQueryPlan, originalPrompt: String) -> [String] {
        var values = Array(plan.queries.prefix(configuration.maxAnalyzedQueries))
        if configuration.includeOriginalQuery {
            values.append(originalPrompt)
        }
        var seen = Set<String>()
        return values.compactMap { raw in
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return nil }
            let key = value.lowercased()
            guard seen.insert(key).inserted else { return nil }
            return value
        }
    }

    func analyzeWithPolicy(_ prompt: String) async throws -> MemoryQueryPlan {
        do {
            return try await queryAnalyzer.analyze(prompt)
        } catch {
            switch configuration.intelligenceFailurePolicy {
            case .fallback:
                return .direct(prompt)
            case .propagate:
                throw error
            }
        }
    }

    func selectWithPolicy(
        context: String,
        candidates: [MemoryCandidate],
        limit: Int? = nil
    ) async throws -> [MemoryCandidate] {
        let resultLimit = limit ?? configuration.maxResults
        do {
            let proposed = try await selector.select(
                context: context,
                candidates: candidates,
                limit: resultLimit
            )
            let byID = Dictionary(uniqueKeysWithValues: candidates.map { ($0.memory.id, $0) })
            var seen = Set<String>()
            return proposed.compactMap { candidate in
                let id = candidate.memory.id
                guard seen.insert(id).inserted else { return nil }
                return byID[id]
            }.prefix(resultLimit).map { $0 }
        } catch {
            switch configuration.intelligenceFailurePolicy {
            case .fallback:
                return Array(candidates.prefix(resultLimit))
            case .propagate:
                throw error
            }
        }
    }
}
