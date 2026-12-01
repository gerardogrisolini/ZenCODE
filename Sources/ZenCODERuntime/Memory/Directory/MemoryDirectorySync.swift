//
//  MemoryDirectorySync.swift
//  ZenCODE
//
//  Bridge between the persisted memory graph and the shared, network-free
//  memory directory.
//

import Foundation

/// Replicates the local memory graph into the shared directory and imports the
/// records the other devices wrote there.
///
/// The graph stays the authoritative local store: every mutation is appended to
/// the device log after the graph transaction committed, and opening a graph
/// re-applies the merged logs to it. The directory is therefore a
/// synchronization and backup layer, not a second source of truth, and without
/// a configured directory (`settings.json` → `memory`) nothing here runs.
///
/// Every event carries the instant of the change it describes: an upsert the
/// entry's own `updatedAt`, a delete the moment of the deletion, never earlier
/// than the state it removes. The store's merge and ``apply(_:to:)`` therefore
/// order records by the same clock.
///
/// Vectors are deliberately not replicated: the encoded payload is the entry
/// JSON, which from graph version 4 carries no embedding. An imported entry is
/// BM25-only until the local embedder computes its vector again.
package struct MemoryDirectorySync: Sendable {
    let store: JSONLMemoryStore
    let projectID: String
    let deviceID: String
    /// Local file, next to the graph, where a batch waits when the shared
    /// directory refused it (`nil` keeps no outbox).
    let outboxURL: URL?

    /// Default line count above which the local log is compacted when a session
    /// closes.
    static let defaultCompactionLineThreshold = 1000

    /// Name of the marker file that records which project a graph directory
    /// belongs to in the shared directory.
    ///
    /// The marker lets a later open that has no project of its own — the setup
    /// maintenance flows, which address a graph by its directory — keep
    /// recording deletions and updates in the same device log instead of
    /// resurrecting cleaned entries on the next merge.
    static let projectIDFilename = "memory.project-id"

    /// Name of the outbox file kept next to the graph: the events the shared
    /// directory refused, delivered again on the next append that succeeds, on
    /// the next open and when a session closes.
    static let outboxFilename = "memory.directory-outbox.jsonl"

    // MARK: - Resolution

    /// Task-local override for tests. The double optional keeps the three states
    /// of ``MemoryEmbedding/override``: unbound resolves from the persisted
    /// settings, `.some(nil)` disables the directory, `.some(config)` forces it.
    @TaskLocal static var override: (MemoryDirectoryConfig?)?

    /// Runs `operation` with a forced configuration (`nil` disables the shared
    /// directory) so tests never read or write the real `~/.zencode`.
    static func withConfig<T: Sendable>(
        _ config: MemoryDirectoryConfig?,
        operation: @Sendable () async throws -> T
    ) async rethrows -> T {
        try await $override.withValue(Optional(config)) {
            try await operation()
        }
    }

    /// The sync bridge of the graph at `graphURL`, or `nil` when no shared
    /// directory is configured or the graph has no project.
    ///
    /// `projectID` is evaluated only once a directory is configured: deriving
    /// a workspace's identity runs git, which a disabled feature must never
    /// pay for. When it yields `nil`, the project recorded beside the graph
    /// (``projectIDFilename``) is used.
    static func resolved(
        graphURL: URL,
        projectID: () -> String?,
        fileManager: FileManager = .default
    ) -> MemoryDirectorySync? {
        guard let config = resolvedConfig(fileManager: fileManager),
              let resolvedProjectID = projectID() ?? storedProjectID(forGraphURL: graphURL) else {
            return nil
        }
        return MemoryDirectorySync(
            store: JSONLMemoryStore(config: config),
            projectID: resolvedProjectID,
            deviceID: config.deviceId,
            outboxURL: outboxURL(forGraphURL: graphURL)
        )
    }

    /// The outbox of the graph at `graphURL`.
    static func outboxURL(forGraphURL graphURL: URL) -> URL {
        graphURL
            .deletingLastPathComponent()
            .appendingPathComponent(outboxFilename, isDirectory: false)
    }

    /// Resolves the effective configuration from the task-local override, then
    /// from the persisted settings.
    ///
    /// Under a test harness the resolution stops at the override, exactly like
    /// ``MemoryEmbedding/provider()``: a test must never pick up the developer's
    /// real settings or write into the real support directory.
    static func resolvedConfig(fileManager: FileManager = .default) -> MemoryDirectoryConfig? {
        resolvedConfig(
            isRunningUnderTestHarness: AppStorageDirectory.isRunningUnderTestHarness,
            manifest: { AgentSettingsManifestStore.load() },
            supportDirectory: AppStorageDirectory.appSupportDirectoryURL(fileManager: fileManager),
            fileManager: fileManager
        )
    }

    /// The seam behind ``resolvedConfig(fileManager:)`` with its process-level
    /// inputs injected, so the settings-to-configuration mapping is testable
    /// without a harness, a real manifest or a real support directory.
    static func resolvedConfig(
        isRunningUnderTestHarness: Bool,
        manifest: () -> AgentSettingsManifest?,
        supportDirectory: URL,
        fileManager: FileManager = .default
    ) -> MemoryDirectoryConfig? {
        if let override { return override }
        guard !isRunningUnderTestHarness else { return nil }
        guard let settings = manifest()?.memory,
              let directory = MemoryDirectoryConfig.normalizedDirectory(settings.directory) else {
            return nil
        }
        let deviceID = MemoryDeviceIdentity.resolve(
            configured: settings.deviceId,
            supportDirectory: supportDirectory,
            fileManager: fileManager
        )
        return MemoryDirectoryConfig(directory: directory, deviceId: deviceID)
    }

    // MARK: - Project marker

    /// The project a graph directory was last synchronized with, if any.
    static func storedProjectID(forGraphURL graphURL: URL) -> String? {
        let url = graphURL
            .deletingLastPathComponent()
            .appendingPathComponent(projectIDFilename, isDirectory: false)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return MemoryDirectoryConfig.sanitizedPathComponent(text)
    }

    /// Records the project of this graph beside it, so an open without a
    /// project of its own keeps using the same device log. Best effort.
    func persistProjectID(forGraphURL graphURL: URL) {
        let directory = graphURL.deletingLastPathComponent()
        let url = directory.appendingPathComponent(Self.projectIDFilename, isDirectory: false)
        guard let data = (projectID + "\n").data(using: .utf8) else { return }
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: NSNumber(value: 0o700)]
        )
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o600)],
            ofItemAtPath: url.path
        )
    }

    // MARK: - Opening

    /// Prepares the open of a graph and returns the merged view to apply to
    /// it, or `nil` when the logs cannot be read.
    ///
    /// The outbox is delivered first. The events that still cannot be
    /// delivered are folded into the merged view, so a deletion waiting there
    /// is never undone by an older record of another log. Then the local
    /// entries whose current state no log describes are contributed
    /// (``seedEntries(from:against:)``), and only then are the records of the
    /// other devices applied by the caller.
    func synchronizeOnOpen(localGraph: MemoryGraph) async -> [String: MemoryEvent]? {
        let pending = await deliverOutbox()
        guard var merged = try? await store.loadMergedEvents(for: projectID) else {
            return nil
        }
        for event in pending {
            if let current = merged[event.id], !event.winsOver(current) { continue }
            merged[event.id] = event
        }
        await seedEntries(from: localGraph, against: merged)
        return merged
    }

    /// Writes into the local log every entry of `graph` that the merged view
    /// does not describe in its current state: an entry no log knows, or one
    /// whose `updatedAt` is newer than the winning event of its id.
    ///
    /// It covers the migration of a graph that predates the feature and the
    /// recovery of an upsert or update whose append was lost — a crash between
    /// the graph save and the append, or an outbox lost with its folder. Each
    /// event is timestamped with the entry's own `updatedAt`. An entry imported
    /// from another device carries that device's `updatedAt`, which is exactly
    /// the timestamp of its winning event, so it is never copied into this
    /// log, and a steady-state open writes nothing.
    func seedEntries(from graph: MemoryGraph, against merged: [String: MemoryEvent]) async {
        var events: [MemoryEvent] = []
        for entry in graph.memories.values {
            if let known = merged[entry.id], known.ts >= entry.updatedAt { continue }
            guard let data = Self.encode(entry) else { continue }
            events.append(
                MemoryEvent(
                    op: .upsert,
                    type: .node,
                    id: entry.id,
                    ts: entry.updatedAt,
                    dev: deviceID,
                    data: data
                )
            )
        }
        await deliver(events.sorted { $0.id < $1.id })
    }

    // MARK: - Merging

    /// Applies the winning event of every record to `graph` and reports whether
    /// anything changed.
    ///
    /// Last-write-wins orders an upsert by the entry's `updatedAt` — the
    /// timestamp of its event — and a delete by the timestamp of its event,
    /// comparing both with the local entry's `updatedAt` and breaking an exact
    /// tie with the device identifier. An event of this device never overrides
    /// its own entry, so re-reading the local log cannot drop a locally
    /// computed vector or its retrieval counters.
    @discardableResult
    func apply(_ events: [String: MemoryEvent], to graph: inout MemoryGraph) -> Bool {
        var changed = false
        for (id, event) in events {
            switch event.op {
            case .delete:
                guard let local = graph.memories[id], wins(event, over: local) else { continue }
                graph.removeMemory(id: id)
                changed = true
            case .upsert:
                guard event.type == .node,
                      let data = event.data,
                      let entry = Self.decode(data),
                      entry.id == id else {
                    continue
                }
                guard let local = graph.memories[id] else {
                    graph.addMemory(entry)
                    changed = true
                    continue
                }
                guard wins(event, entry: entry, over: local), !Self.sameRecord(local, entry) else { continue }
                var incoming = entry
                // The payload has no vector, so keep the local one whenever the
                // content it describes did not change.
                if local.content == entry.content,
                   let vector = local.embedding,
                   local.embeddingModel == entry.embeddingModel {
                    incoming.embedding = vector
                }
                graph.addMemory(incoming)
                changed = true
            }
        }
        return changed
    }

    /// Whether `event` is newer than the local entry. At the same instant this
    /// device wins over a remote writer, so its own entries are never replaced
    /// by the copy it wrote to the log.
    private func wins(_ event: MemoryEvent, over local: EngineMemoryEntry) -> Bool {
        if event.ts != local.updatedAt { return event.ts > local.updatedAt }
        return event.dev > deviceID
    }

    /// Whether a remote upsert is newer than the local entry.
    ///
    /// The comparison uses the entry's own `updatedAt`, which is also the
    /// timestamp its event carries, so the record the store's merge chose is
    /// the record compared here. The device identifier only breaks an exact
    /// tie.
    private func wins(
        _ event: MemoryEvent,
        entry: EngineMemoryEntry,
        over local: EngineMemoryEntry
    ) -> Bool {
        if entry.updatedAt != local.updatedAt { return entry.updatedAt > local.updatedAt }
        return event.dev > deviceID
    }

    /// Whether two entries describe the same record, ignoring the local-only
    /// state (vector, retrieval counters, confidence) that the shared directory
    /// neither carries nor should override.
    static func sameRecord(_ lhs: EngineMemoryEntry, _ rhs: EngineMemoryEntry) -> Bool {
        lhs.id == rhs.id
            && lhs.category == rhs.category
            && lhs.content == rhs.content
            && lhs.tags == rhs.tags
            && lhs.createdAt == rhs.createdAt
            && lhs.updatedAt == rhs.updatedAt
            && lhs.active == rhs.active
            && lhs.scope == rhs.scope
            && lhs.source == rhs.source
            && lhs.trust == rhs.trust
            && lhs.strength == rhs.strength
            && lhs.supersededBy == rhs.supersededBy
            && lhs.autoGeneratedTimestamp == rhs.autoGeneratedTimestamp
            && lhs.author == rhs.author
    }

    // MARK: - Recording

    /// Appends the new state of an entry to the local log, timestamped with
    /// the entry's `updatedAt`. Best effort: a failing shared directory never
    /// fails the memory mutation that succeeded.
    func recordUpsert(_ entry: EngineMemoryEntry) async {
        guard let data = Self.encode(entry) else { return }
        await deliver([
            MemoryEvent(
                op: .upsert,
                type: .node,
                id: entry.id,
                ts: entry.updatedAt,
                dev: deviceID,
                data: data
            )
        ])
    }

    /// Appends a tombstone for `entry`, the state just removed, so the deletion
    /// propagates to the other devices.
    func recordDelete(of entry: EngineMemoryEntry, now: Date = Date()) async {
        await deliver([tombstone(id: entry.id, removing: entry.updatedAt, now: now)])
    }

    /// Appends the difference between two graph states in one batch, used after
    /// a cleanup that rewrites many entries at once: an upsert timestamped with
    /// the entry's `updatedAt` for every rewritten entry, a tombstone for every
    /// removed one.
    func recordChanges(from before: MemoryGraph, to after: MemoryGraph) async {
        let now = Date()
        var events: [MemoryEvent] = []
        for (id, entry) in after.memories {
            if let previous = before.memories[id], Self.sameRecord(previous, entry) {
                continue
            }
            guard let data = Self.encode(entry) else { continue }
            events.append(
                MemoryEvent(op: .upsert, type: .node, id: id, ts: entry.updatedAt, dev: deviceID, data: data)
            )
        }
        for (id, previous) in before.memories where after.memories[id] == nil {
            events.append(tombstone(id: id, removing: previous.updatedAt, now: now))
        }
        await deliver(events.sorted { $0.id < $1.id })
    }

    /// A delete event of `id`. It is stamped `now`, or just after `lastChange`
    /// when the state it removes is newer than `now` — an entry imported from a
    /// device whose clock runs ahead — so a deletion always wins over the state
    /// it deletes, in the store's merge and on every device.
    func tombstone(id: String, removing lastChange: Date?, now: Date) -> MemoryEvent {
        MemoryEvent(
            op: .delete,
            type: .node,
            id: id,
            ts: Self.tombstoneTimestamp(now: now, removing: lastChange),
            dev: deviceID
        )
    }

    static func tombstoneTimestamp(now: Date, removing lastChange: Date?) -> Date {
        guard let lastChange, lastChange >= now else { return now }
        return lastChange.addingTimeInterval(0.001)
    }

    /// Delivers the outbox, then compacts the local log when it grew past
    /// `lineThreshold`. Runs when a session closes; the logs of the other
    /// devices are never touched.
    func flush(lineThreshold: Int = MemoryDirectorySync.defaultCompactionLineThreshold) async {
        _ = await deliverOutbox()
        _ = try? await store.compactLocalLog(for: projectID, lineThreshold: lineThreshold)
    }

    // MARK: - Delivery

    /// Appends `events` to the log of this device. When the shared directory
    /// refuses them — an unmounted share, a folder that is not writable at
    /// that moment — they wait in the outbox instead of being lost; after an
    /// append that succeeds, whatever an earlier failure left there is handed
    /// over too. Best effort: never fails the caller.
    func deliver(_ events: [MemoryEvent]) async {
        guard !events.isEmpty else { return }
        do {
            try await store.append(events, for: projectID)
        } catch {
            if let outboxURL {
                try? await store.stash(events, in: outboxURL)
            }
            return
        }
        if let outboxURL, FileManager.default.fileExists(atPath: outboxURL.path) {
            _ = await store.deliverOutbox(at: outboxURL, for: projectID)
        }
    }

    /// Delivers the outbox and returns the events that are still pending.
    func deliverOutbox() async -> [MemoryEvent] {
        guard let outboxURL else { return [] }
        return await store.deliverOutbox(at: outboxURL, for: projectID)
    }

    // MARK: - Graph deletion

    /// The shared directory that holds the records of the graph at
    /// `graphURL`, or `nil` when no directory is configured or the graph was
    /// never synchronized (it has no project marker). Reads no log.
    package static func sharedDirectory(forGraphAt graphURL: URL) -> URL? {
        guard let config = resolvedConfig(),
              storedProjectID(forGraphURL: graphURL) != nil else {
            return nil
        }
        return config.resolvedDirectoryURL
    }

    /// Records in the shared directory that every entry of the graph at
    /// `graphURL` is deleted, before its folder is removed; returns how many
    /// tombstones were written (`0` when the graph is not shared).
    ///
    /// Without it, the records still in the logs would bring the whole graph
    /// back the next time the project opens, here or anywhere else. Every id
    /// whose winning event is an upsert — in the logs or still waiting in the
    /// outbox, which goes away with the folder — gets a tombstone newer than
    /// that event. An entry no log knows was never shared and needs none.
    ///
    /// Throws when the logs cannot be read or the tombstones cannot be
    /// appended: the caller must then keep the folder, because removing it
    /// would not remove the shared records.
    package static func recordDeletion(
        ofGraphAt graphURL: URL,
        now: Date = Date()
    ) async throws -> Int {
        guard let sync = resolved(graphURL: graphURL, projectID: { nil }) else { return 0 }
        let pending = await sync.deliverOutbox()
        var winners = try await sync.store.loadMergedEvents(for: sync.projectID)
        for event in pending {
            if let current = winners[event.id], !event.winsOver(current) { continue }
            winners[event.id] = event
        }
        let events = winners.values
            .filter { $0.op == .upsert }
            .sorted { $0.id < $1.id }
            .map { sync.tombstone(id: $0.id, removing: $0.ts, now: now) }
        guard !events.isEmpty else { return 0 }
        try await sync.store.append(events, for: sync.projectID)
        return events.count
    }

    // MARK: - Payload

    static func encode(_ entry: EngineMemoryEntry) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = MemoryJSONDateCoding.encodingStrategy()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(entry)
    }

    static func decode(_ data: Data) -> EngineMemoryEntry? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = MemoryJSONDateCoding.decodingStrategy()
        return try? decoder.decode(EngineMemoryEntry.self, from: data)
    }
}

// MARK: - Device identity

/// The stable identity of this installation inside the shared directory.
///
/// Setup persists the identifier in `settings.json`. When a manifest has none
/// (an installation that never ran setup, or a hand-written file), the runtime
/// reads — and on first use creates — a private `device-id` file beside the
/// other memory state, so the identifier stays stable across sessions without
/// the runtime rewriting the user's settings.
enum MemoryDeviceIdentity {
    static let filename = "device-id"

    static func fileURL(supportDirectory: URL) -> URL {
        supportDirectory
            .appendingPathComponent(MemoryGraphLocation.directoryName, isDirectory: true)
            .appendingPathComponent(filename, isDirectory: false)
    }

    /// The configured identifier when usable, otherwise the persisted one, and
    /// as a last resort a freshly generated one — which is persisted on a best
    /// effort basis.
    static func resolve(
        configured: String?,
        supportDirectory: URL,
        fileManager: FileManager = .default
    ) -> String {
        if let configured, let sanitized = MemoryDirectoryConfig.sanitizedDeviceId(configured) {
            return sanitized
        }
        let url = fileURL(supportDirectory: supportDirectory)
        if let stored = try? String(contentsOf: url, encoding: .utf8),
           let sanitized = MemoryDirectoryConfig.sanitizedDeviceId(stored) {
            return sanitized
        }
        let generated = MemoryDirectoryConfig.generateDeviceId()
        persist(generated, to: url, fileManager: fileManager)
        return generated
    }

    private static func persist(_ deviceID: String, to url: URL, fileManager: FileManager) {
        let directory = url.deletingLastPathComponent()
        try? fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: NSNumber(value: 0o700)]
        )
        guard let data = (deviceID + "\n").data(using: .utf8) else { return }
        try? data.write(to: url, options: .atomic)
        try? fileManager.setAttributes(
            [.posixPermissions: NSNumber(value: 0o600)],
            ofItemAtPath: url.path
        )
    }
}
