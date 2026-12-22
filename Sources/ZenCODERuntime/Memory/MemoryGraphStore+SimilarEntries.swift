//
//  MemoryGraphStore+SimilarEntries.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

extension MemoryGraphStore {
    /// Fraction of the new entry's own BM25 score (for its content as the
    /// query) that an existing entry must reach to be reported as similar.
    static let similarityThreshold: Float = 0.5
    static let similarityLimit = 3

    /// Raw cosine between the vectors of two entries from which the existing
    /// one is reported as similar even with few words in common: the
    /// "chains" of one fact (release 8.0.3 → 8.1.0, the phases of a plan that
    /// was then completed) share little vocabulary but sit close in the
    /// embedding space.
    ///
    /// Measured on the real graph of this project with `Qwen3-Embedding-4B`
    /// (Q4_K_M GGUF), 452 active entries: 35 pairs reach a cosine of 0.85 or
    /// more, all of them entries about the same subject, the maximum is 0.917,
    /// and no pair is a true duplicate. Like the recall thresholds
    /// (``MemoryEngineConfiguration/recallSemanticThresholdModels``) the value
    /// is a raw cosine of the models it was measured on, so it applies only to
    /// them (``semanticSimilarityModelMarkers``).
    static let semanticSimilarityThreshold: Float = 0.85
    /// How many entries found only through their vector are reported, besides
    /// the lexical ones.
    static let semanticSimilarityLimit = 3
    /// Lowercased fragments of the embedding model ids the cosine threshold was
    /// measured on, matched as substrings of the model of the new entry: the
    /// ids of the remote models (`qwen/qwen3-embedding-4b`, `-8b`) contain it,
    /// as did those of the retired local embeddings (10.1.0–10.2.0).
    static let semanticSimilarityModelMarkers: Set<String> = ["qwen3-embedding"]

    /// Whether the cosine rule applies to vectors of `model`: it is one of the
    /// models ``semanticSimilarityThreshold`` was measured on.
    static func appliesSemanticSimilarity(toModel model: String?) -> Bool {
        guard let model else { return false }
        let lowered = model.lowercased()
        return semanticSimilarityModelMarkers.contains { lowered.contains($0) }
    }

    /// Active entries that overlap `entry`: those whose words cover much of its
    /// content (the lexical rule) and, when `entry` has a vector of a calibrated
    /// model, those whose vector is close to its own (the semantic rule).
    ///
    /// The lexical rule is scored relative to the entry itself so the measure
    /// does not depend on corpus statistics, and reports at most `limit`
    /// entries. The semantic rule compares the vector of `entry` with every
    /// other active entry of `graph` that has one from the same model and with
    /// the same dimensions, and adds, after the lexical entries, at most
    /// `semanticLimit` entries the lexical rule did not report, by decreasing
    /// cosine and then by id. A lexical entry that also reaches
    /// `semanticThreshold` carries its cosine too. No embedding request, no
    /// network: the vector of `entry` was computed by the write.
    static func similarActiveEntries(
        to entry: GraphEntry,
        in graph: MemoryGraph,
        threshold: Float = similarityThreshold,
        limit: Int = similarityLimit,
        semanticThreshold: Float = semanticSimilarityThreshold,
        semanticLimit: Int = semanticSimilarityLimit
    ) -> [SimilarEntry] {
        let lexical = lexicallySimilarActiveEntries(to: entry, in: graph, threshold: threshold, limit: limit)
        let semantic = semanticallySimilarActiveEntries(to: entry, in: graph, threshold: semanticThreshold)
        guard !semantic.isEmpty else { return lexical }

        let cosines = Dictionary(uniqueKeysWithValues: semantic.map { ($0.entry.id, $0.cosine) })
        let enriched = lexical.map { similar in
            SimilarEntry(
                entry: similar.entry,
                basis: .lexical,
                similarity: similar.similarity,
                cosine: cosines[similar.entry.id]
            )
        }
        let lexicalIDs = Set(lexical.map(\.entry.id))
        let onlySemantic = semantic
            .filter { !lexicalIDs.contains($0.entry.id) }
            .prefix(max(semanticLimit, 0))
            .map { SimilarEntry(entry: $0.entry, basis: .semantic, similarity: $0.cosine, cosine: $0.cosine) }
        return enriched + onlySemantic
    }

    /// The lexical rule alone: see ``similarActiveEntries(to:in:threshold:limit:semanticThreshold:semanticLimit:)``.
    /// Only the engine's lexical scoring is used. `/memory verify` reuses it
    /// for the detail of one entry, without the vectors.
    static func lexicallySimilarActiveEntries(
        to entry: GraphEntry,
        in graph: MemoryGraph,
        threshold: Float,
        limit: Int
    ) -> [SimilarEntry] {
        let corpus = graph.memories.values.filter(\.active)
        guard corpus.count > 1 else { return [] }
        let ranking = MemorySearch.lexicalBM25(
            memories: Array(corpus),
            query: entry.content,
            scope: .all,
            limit: corpus.count
        )
        guard let selfScore = ranking.first(where: { $0.id == entry.id })?.score, selfScore > 0 else {
            return []
        }
        return ranking
            .filter { $0.id != entry.id && $0.score / selfScore >= threshold }
            .prefix(limit)
            .compactMap { scored in
                graph.memories[scored.id].map { SimilarEntry(entry: $0, similarity: scored.score / selfScore) }
            }
    }

    /// The semantic rule alone: every other active entry of `graph` whose vector
    /// has a cosine of at least `threshold` to the vector of `entry`, best
    /// first (ties by id). Empty unless `entry` has a non-empty vector of a
    /// calibrated model; an entry compares only with vectors of exactly the
    /// same model and the same dimensions.
    private static func semanticallySimilarActiveEntries(
        to entry: GraphEntry,
        in graph: MemoryGraph,
        threshold: Float
    ) -> [(entry: GraphEntry, cosine: Float)] {
        guard let vector = entry.embedding, !vector.isEmpty,
              let model = entry.embeddingModel,
              appliesSemanticSimilarity(toModel: model) else {
            return []
        }
        return graph.memories.values
            .compactMap { other -> (entry: GraphEntry, cosine: Float)? in
                guard other.id != entry.id, other.active,
                      let cosine = MemorySearch.semanticSimilarity(of: other, to: vector, modelID: model),
                      cosine >= threshold else {
                    return nil
                }
                return (entry: other, cosine: cosine)
            }
            .sorted { lhs, rhs in
                if lhs.cosine != rhs.cosine { return lhs.cosine > rhs.cosine }
                return lhs.entry.id < rhs.entry.id
            }
    }
}
