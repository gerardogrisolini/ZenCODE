//
//  MemoryGraphStore+WriteSupport.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

extension MemoryGraphStore {
    /// The restored entry with a vector from the store's embedder when it
    /// lacked a compatible one, or `entry` unchanged. Never throws: the restore
    /// is already durable, so a failing endpoint, a failing save or a
    /// cancellation only leaves the entry without a vector.
    func embeddedAfterRestore(_ entry: GraphEntry) async -> GraphEntry {
        guard let embedder,
              entry.active,
              !entry.embeddingMatches(model: embedder.modelID) else {
            return entry
        }
        do {
            let embedded = try await MemoryEmbeddingFallback.embed(
                entry.content,
                with: embedder,
                operation: "restore",
                reporter: semanticFailureReporter
            )
            guard let values = embedded.values, let model = embedded.model else {
                return entry
            }
            let id = entry.id
            let content = entry.content
            return try await engine.transaction { graph -> GraphEntry in
                guard var current = graph.memories[id] else {
                    return entry
                }
                guard current.active,
                      current.content == content,
                      !current.embeddingMatches(model: model) else {
                    return current
                }
                current.setEmbedding(values, model: model)
                graph.memories[id] = current
                return current
            }
        } catch is CancellationError {
            return entry
        } catch {
            semanticFailureReporter(
                MemorySemanticFallbackDiagnostics.mutationFallbackMessage(
                    operation: "restore",
                    error: error
                )
            )
            return entry
        }
    }

    func delete(id rawIdentifier: String, visibility: MemoryAuthorScope? = nil) async throws {
        let id = try MemoryIdentifier.validated(rawIdentifier)
        let removed = try await engine.transaction { graph -> Bool in
            guard let entry = graph.memories[id], visibility?.allows(entry) ?? true else {
                return false
            }
            graph.removeMemory(id: id)
            return true
        }
        guard removed else {
            throw MemoryServiceError.entryNotFound(rawIdentifier)
        }
    }

    // MARK: - Helpers

    /// Each retry is caused by a *concurrent* commit on the same entry; the last
    /// round commits unconditionally.
    static let maximumUpdateAttempts = 3

    enum UpdateOutcome: Sendable {
        case updated(GraphEntry)
        case missing
        /// The transaction produced a different text than the one embedded.
        case staleEmbedding(String)
    }

    /// An embedding paired with the exact text it describes.
    struct EmbeddedContent: Sendable {
        let content: String
        let values: [Float]?
        let model: String?
    }

    func embedded(_ content: String) async throws -> EmbeddedContent {
        let embedded = try await MemoryEmbeddingFallback.embed(
            content,
            with: embedder,
            operation: "update",
            reporter: semanticFailureReporter
        )
        return EmbeddedContent(
            content: content,
            values: embedded.values,
            model: embedded.model
        )
    }

    /// The active entry a write would duplicate, if any: newest-first (deterministic
    /// when nodes share content) and case-insensitive; what may be ignored is
    /// decided by the key (see ``MemoryDeduplicationKey``). Only entries
    /// `visibility` allows count.
    static func activeDuplicate(
        matching key: MemoryDeduplicationKey,
        in graph: MemoryGraph,
        visibility: MemoryAuthorScope?
    ) -> GraphEntry? {
        ordered(graph.memories.values).first { entry in
            entry.active && key.matches(entry) && (visibility?.allows(entry) ?? true)
        }
    }

    /// Journal order: newest first, with a stable tie-break.
    static func ordered(
        _ entries: some Sequence<GraphEntry>
    ) -> [GraphEntry] {
        entries.sorted { lhs, rhs in
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt > rhs.createdAt
            }
            return lhs.id < rhs.id
        }
    }
}
