//
//  MemoryGraphStore+Cleanup.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

extension MemoryGraphStore {
    // MARK: - Cleanup

    /// What ``cleanup(_:now:)`` would change right now. Reads one coherent
    /// snapshot and mutates nothing: no save, no backup.
    package func cleanupPreview(
        _ policy: MemoryCleanupPolicy,
        now: Date = Date()
    ) async throws -> MemoryCleanupReport {
        let graph = try await engine.freshSnapshotForReadOnly()
        return MemoryCleanup.plan(
            graph,
            policy: policy,
            now: now,
            embeddingModel: embedder?.modelID
        ).report
    }

    /// Cleans the graph in one engine transaction and returns the report of what
    /// was applied.
    ///
    /// The plan is recomputed on the graph the transaction reloads under the
    /// file lock, so the report can differ from an earlier preview when another
    /// process wrote in between. A plan that changes nothing leaves the graph
    /// file and the backup alone. Otherwise the pre-cleanup graph and its
    /// vectors file are first copied next to the graph
    /// (`JSONMemoryPersistence.backupURLs(forGraphAt:)`, replacing any
    /// previous copy) inside the same transaction: a failing backup throws
    /// before anything is saved.
    @discardableResult
    package func cleanup(
        _ policy: MemoryCleanupPolicy,
        now: Date = Date()
    ) async throws -> MemoryCleanupReport {
        let embeddingModel = embedder?.modelID
        let graphURL = graphURL
        return try await engine.transaction { graph in
            let (cleaned, report) = MemoryCleanup.plan(
                graph,
                policy: policy,
                now: now,
                embeddingModel: embeddingModel
            )
            guard !report.isEmpty else { return report }
            try JSONMemoryPersistence.writeBackup(of: graph, forGraphAt: graphURL)
            graph = cleaned
            return report
        }
    }
}
