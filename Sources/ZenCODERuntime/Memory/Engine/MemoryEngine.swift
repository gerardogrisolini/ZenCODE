//  Created by Gerardo Grisolini on 30/05/26.
//
import Foundation

/// Cross-platform agent memory engine.
///
/// The default path is dependency-free lexical retrieval. Query analysis, selection,
/// semantic embeddings and persistent indexes are optional, pluggable layers.
actor MemoryEngine {
    var graph: MemoryGraph
    let embedder: (any EmbeddingProvider)?
    let lexicalIndex: any MemoryIndex
    let persistence: (any MemoryPersistence)?
    let queryAnalyzer: any MemoryQueryAnalyzer
    let selector: any MemorySelector
    let contextFormatter: any MemoryContextFormatter
    var configuration: MemoryEngineConfiguration
    /// Visible-diagnostic sink for semantic embedding failures; defaults to one
    /// redacted ERROR line (see ``MemorySemanticFallbackDiagnostics``). Tests inject
    /// a recorder instead of touching process-global output.
    let semanticFailureReporter: @Sendable (String) -> Void
    /// Write-lock state backing ``transaction(_:)``.
    private var isWriting = false
    private var writeWaiters: [CheckedContinuation<Void, Never>] = []
    /// Recall intents, not a stale graph: a checkpoint replays them over the
    /// newest graph while the persistence lock is held.
    var pendingRecallMaintenance: [PendingRecallMaintenance] = []
    /// Graph before the first pending intent; seeds a transactional persistence
    /// with no durable file yet (the live graph would replay that intent twice).
    var pendingRecallBaseGraph: MemoryGraph?

    private static let defaultSemanticFailureReporter = MemoryEmbeddingFallback.defaultReporter

    public init(
        graph: MemoryGraph = MemoryGraph(),
        lexicalIndex: any MemoryIndex = BM25MemoryIndex(),
        embedder: (any EmbeddingProvider)? = nil,
        persistence: (any MemoryPersistence)? = nil,
        queryAnalyzer: any MemoryQueryAnalyzer = DirectMemoryQueryAnalyzer(),
        selector: any MemorySelector = TopScoreMemorySelector(),
        contextFormatter: any MemoryContextFormatter = BulletMemoryContextFormatter(),
        configuration: MemoryEngineConfiguration = .init(),
        semanticFailureReporter: @escaping @Sendable (String) -> Void = MemoryEngine.defaultSemanticFailureReporter
    ) {
        self.graph = graph
        self.lexicalIndex = lexicalIndex
        self.embedder = embedder
        self.persistence = persistence
        self.queryAnalyzer = queryAnalyzer
        self.selector = selector
        self.contextFormatter = contextFormatter
        self.configuration = configuration
        self.semanticFailureReporter = semanticFailureReporter
    }

    public func snapshot() -> MemoryGraph { graph }

    /// One coherent graph for a read-only store request. `snapshot()` may lag a
    /// graph another process committed, so this reloads the durable graph under
    /// the write lock and replays pending recall maintenance onto the *copy*
    /// only; nothing is persisted and live state is untouched.
    ///
    /// - A non-transactional persistence has no reload boundary; the local graph
    ///   already contains every pending overlay.
    /// - An ordinary reload failure falls back to the local graph; cancellation and
    ///   an unsupported future graph version stay observable.
    func freshSnapshotForReadOnly() async throws -> MemoryGraph {
        try await withWriteLock { () -> MemoryGraph in
            try Task.checkCancellation()
            guard let reloadPersistence = persistence as? any MemoryReadOnlyReloadPersistence
            else { return graph }
            do {
                var fresh = try await reloadPersistence.reloadReadOnly()
                Self.apply(pendingRecallMaintenance, to: &fresh)
                return fresh
            } catch let cancellation as CancellationError {
                throw cancellation
            } catch let persistenceError as MemoryPersistenceError {
                // A future graph version is not a transient failure: masking it
                // would hide the required upgrade signal.
                throw persistenceError
            } catch {
                // Cancellation may surface as another error type.
                try Task.checkCancellation()
                return graph
            }
        }
    }

    // MARK: - Transactions

    /// Runs one serialized read-modify-write against the graph and commits it
    /// only once persistence has accepted it.
    ///
    /// Actor isolation alone is not enough: every persisting mutation awaits and
    /// actors are reentrant, so read-decide-write sequences could interleave and
    /// drop each other. The body is synchronous under an internal mutex, mutates a
    /// private draft, and the draft becomes the live graph only after the save
    /// succeeded; a failed save or a throwing body leaves the graph unchanged.
    ///
    /// Persistence is skipped when the body left the graph unchanged and no recall
    /// maintenance is pending; a pending batch is itself a durability boundary.
    @discardableResult
    public func transaction<T: Sendable>(
        _ body: @Sendable (inout MemoryGraph) throws -> T
    ) async throws -> T {
        try await withWriteLock {
            // The queued continuation does not observe cancellation, so re-check
            // after the lock is held and before body/save; `withWriteLock`'s
            // `defer` still releases the lock when this throws.
            try Task.checkCancellation()
            let pending = pendingRecallMaintenance
            if let transactionalPersistence = persistence as? any MemoryTransactionalPersistence {
                // Reload inside the persistence lock so the body sees the newest
                // cross-process graph; replay pending intents exactly once (a
                // missing file is seeded with the pre-intent base graph).
                let initialGraph = pendingRecallBaseGraph ?? graph
                let committed = try await transactionalPersistence.transaction(initialGraph: initialGraph) { graph in
                    Self.apply(pending, to: &graph)
                    return try body(&graph)
                }
                // Even a no-op body may have observed a newer graph; keep it locally.
                adoptDurable(committed.graph)
                return committed.result
            }

            // No durable reload boundary: `graph` already contains the pending
            // maintenance, and replaying it would apply every recall twice.
            var draft = graph
            let result = try body(&draft)
            // A pending overlay must become durable even if the body is idempotent.
            guard draft != graph || !pending.isEmpty else { return result }
            try await persist(draft)
            adoptDurable(draft)
            return result
        }
    }

    /// Makes a graph that is now durable the live graph and drops every local
    /// pending state that it supersedes.
    func adoptDurable(_ durable: MemoryGraph) {
        graph = durable
        pendingRecallMaintenance.removeAll()
        pendingRecallBaseGraph = nil
    }

    /// Explicit durability boundary for accumulated recall maintenance.
    public func flushRecallMaintenance() async throws {
        try await withWriteLock {
            try await flushPendingRecallMaintenanceLocked()
        }
    }

    /// Serializes `body` against every other transaction on this engine. A plain
    /// `while` loop over a continuation queue: the state is actor-isolated, so a
    /// barging waiter simply re-checks the flag and queues again.
    private func withWriteLock<T>(_ body: () async throws -> T) async throws -> T {
        while isWriting {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                writeWaiters.append(continuation)
            }
        }
        isWriting = true
        defer {
            isWriting = false
            if !writeWaiters.isEmpty {
                writeWaiters.removeFirst().resume()
            }
        }
        return try await body()
    }

    public func forget(id: String) async throws -> EngineMemoryEntry? {
        try await transaction { $0.removeMemory(id: id) }
    }

    /// Automatic recall: retrieve candidates, expand their graph neighborhood and
    /// let the selector pick what to inject. After selection it applies retrieval
    /// maintenance to the live graph and queues the intent for a durable
    /// checkpoint (``flushRecallMaintenance()`` or the checkpoint threshold). For
    /// a lookup that must never mutate or fail on save use
    /// ``searchReadOnlyDetailed(_:scope:graph:limit:)``.
    ///
    /// The caller is taken to use every selected entry, so all of them are
    /// reinforced. A caller that shows only part of the selection goes through
    /// ``recallSelection(_:scope:visibility:)`` and
    /// ``commitRecall(_:scope:recordsWhenStoreFails:delivering:)`` instead.
    ///
    /// `visibility` restricts the recall to the entries one profile owns (see
    /// ``MemoryAuthorScope``); `nil` recalls from the whole graph. Maintenance
    /// only touches the candidates, which all come from the restricted graph.
    public func recallDetailed(
        _ prompt: String,
        scope: EngineMemoryScope = .all,
        visibility: MemoryAuthorScope? = nil
    ) async throws -> MemoryRecallResult {
        let (plan, candidates, selected) = try await retrieveAndSelect(
            prompt,
            scope: scope,
            visibility: visibility
        )
        return try await commitRecall(
            MemoryRecallResult(plan: plan, candidates: candidates, selected: selected),
            scope: scope,
            recordsWhenStoreFails: true,
            delivering: { MemoryRecallDelivery(block: nil, deliveredEntryCount: $0.count) }
        ).recall
    }

    /// The first half of a recall whose text is still to be prepared: the same
    /// retrieval and selection, revalidated against the newest durable graph,
    /// with nothing recorded. It takes no file lock (see
    /// ``freshSnapshotForReadOnly()``), so the caller may then do slow work on
    /// the entries before it commits.
    func recallSelection(
        _ prompt: String,
        scope: EngineMemoryScope = .all,
        visibility: MemoryAuthorScope? = nil
    ) async throws -> MemoryRecallResult {
        let (plan, candidates, selected) = try await retrieveAndSelect(
            prompt,
            scope: scope,
            visibility: visibility
        )
        let valid = Self.revalidate(
            candidates: candidates,
            selected: selected,
            against: try await freshSnapshotForReadOnly(),
            scope: scope
        )
        return MemoryRecallResult(plan: plan, candidates: valid.candidates, selected: valid.selected)
    }

    /// The second half: revalidates `recall`, lets `deliver` build what the
    /// model receives from the surviving selection, and records the maintenance
    /// of the entries whose text is in it, all in one transaction. What is
    /// delivered and what is reinforced therefore always come from the same
    /// state of the graph.
    ///
    /// `deliver` runs while the store's file lock is held: it must be pure and
    /// do no I/O. It may run again on the local graph when the store fails.
    ///
    /// Maintenance is visible in memory at once and recorded as a replayable
    /// intent, so it neither clobbers a concurrent write nor becomes
    /// un-retryable when persistence is down. A concurrent `forget`/archive may
    /// have landed since the selection: the lock re-checks existence, active and
    /// scope and records only the survivors.
    ///
    /// When the store fails the call throws and the intents recorded earlier
    /// stay pending. `recordsWhenStoreFails` also keeps this recall's own intent
    /// for the next durability boundary; a caller that delivers nothing after an
    /// error passes `false`, so entries nobody read are not reinforced.
    func commitRecall(
        _ recall: MemoryRecallResult,
        scope: EngineMemoryScope = .all,
        recordsWhenStoreFails: Bool,
        delivering deliver: @Sendable ([MemoryCandidate]) -> MemoryRecallDelivery
    ) async throws -> (recall: MemoryRecallResult, delivery: MemoryRecallDelivery) {
        let settings = configuration
        let candidates = recall.candidates
        let selected = recall.selected
        let committed = try await withWriteLock { () -> DeliveredRecall in
            // Re-check cancellation after acquiring the lock so a timed-out recall
            // cannot record maintenance for a result never delivered.
            try Task.checkCancellation()

            /// The recall as the local graph has it, with its proposal.
            func localProposal() -> (recall: DeliveredRecall, draft: MemoryGraph, proposal: MaintenanceProposal) {
                let valid = Self.revalidate(
                    candidates: candidates,
                    selected: selected,
                    against: graph,
                    scope: scope
                )
                let delivery = deliver(valid.selected)
                let intent = PendingRecallMaintenance(
                    valid,
                    deliveredEntryCount: delivery.deliveredEntryCount,
                    scope: scope,
                    configuration: settings
                )
                var draft = graph
                Self.apply([intent], to: &draft)
                return (
                    DeliveredRecall(valid: valid, delivery: delivery, intent: intent),
                    draft,
                    proposedMaintenance(adding: intent)
                )
            }

            let recorded = pendingRecallMaintenance
            let shouldCheckpoint = recorded.count + 1 >= settings.recallMaintenanceCheckpointSize

            if let transactionalPersistence = persistence as? any MemoryTransactionalPersistence {
                // Everything below works on private values; engine state is
                // untouched before the durable decision (see
                // `adoptMaintenance(after:...)` for the two failure paths).
                //
                // Last cancellable point before a durable transaction.
                try Task.checkCancellation()
                let committed: (result: DeliveredRecall, graph: MemoryGraph, didChange: Bool)
                do {
                    committed = try await transactionalPersistence.transaction(
                        initialGraph: maintenanceSeedGraph
                    ) { durable in
                        // Inside the persistence lock, before any durable mutation:
                        // aborting here discards the transaction without writing.
                        try Task.checkCancellation()
                        // Below the threshold the durable draft stays untouched so a
                        // recall cannot save every time; only a checkpoint replaces it.
                        // Revalidate against the overlay: the durable graph plus all
                        // local intents.
                        var overlay = durable
                        Self.apply(recorded, to: &overlay)
                        let valid = Self.revalidate(
                            candidates: candidates,
                            selected: selected,
                            against: overlay,
                            scope: scope
                        )
                        let delivery = deliver(valid.selected)
                        let intent = PendingRecallMaintenance(
                            valid,
                            deliveredEntryCount: delivery.deliveredEntryCount,
                            scope: scope,
                            configuration: settings
                        )
                        Self.apply([intent], to: &overlay)
                        if shouldCheckpoint {
                            durable = overlay
                        }
                        return DeliveredRecall(
                            // The entries as this recall leaves them.
                            valid: Self.revalidate(
                                candidates: valid.candidates,
                                selected: valid.selected,
                                against: overlay,
                                scope: scope
                            ),
                            delivery: delivery,
                            intent: intent
                        )
                    }
                } catch {
                    if recordsWhenStoreFails {
                        let local = localProposal()
                        adoptMaintenance(after: error, draftGraph: local.draft, proposal: local.proposal)
                    }
                    throw error
                }
                // A below-threshold transaction does not save but can suspend on the
                // process lock; do not adopt its overlay for a cancelled caller.
                if !committed.didChange {
                    try Task.checkCancellation()
                }
                // Commit point: nothing failable may run from here on.
                if committed.didChange || shouldCheckpoint {
                    // A deleted graph intentionally suppresses a counter-only
                    // publish. That checkpoint still consumes the pending batch.
                    adoptDurable(committed.graph)
                } else {
                    // Newest durable graph without a checkpoint: overlay every
                    // pending intent for local reads and record the proposal.
                    let proposal = proposedMaintenance(adding: committed.result.intent)
                    graph = committed.graph
                    Self.apply(proposal.pending, to: &graph)
                    pendingRecallMaintenance = proposal.pending
                    pendingRecallBaseGraph = proposal.baseGraph
                }
                return committed.result
            }

            let local = localProposal()
            if shouldCheckpoint {
                // Last cancellable point before the durable write.
                try Task.checkCancellation()
                do {
                    try await commitRecallMaintenance(
                        draftGraph: local.draft,
                        pending: local.proposal.pending,
                        baseGraph: local.proposal.baseGraph
                    )
                } catch {
                    if recordsWhenStoreFails {
                        adoptMaintenance(after: error, draftGraph: local.draft, proposal: local.proposal)
                    }
                    throw error
                }
            } else {
                // Below the threshold no persistence boundary exists: this is the
                // last cancellation point before the maintenance becomes visible.
                try Task.checkCancellation()
                graph = local.draft
                pendingRecallMaintenance = local.proposal.pending
                pendingRecallBaseGraph = local.proposal.baseGraph
            }
            return local.recall
        }
        return (
            MemoryRecallResult(
                plan: recall.plan,
                candidates: committed.valid.candidates,
                selected: committed.valid.selected
            ),
            committed.delivery
        )
    }

    /// Returns the exact memory block that can be injected into a model prompt.
    /// An empty string means the analyzer/selector found nothing worth injecting.
    public func context(
        for prompt: String,
        scope: EngineMemoryScope = .all,
        visibility: MemoryAuthorScope? = nil
    ) async throws -> String {
        let result = try await recallDetailed(prompt, scope: scope, visibility: visibility)
        return contextFormatter.format(result.selected)
    }

    func persist(_ graph: MemoryGraph) async throws {
        if let persistence { try await persistence.save(graph) }
    }
}
