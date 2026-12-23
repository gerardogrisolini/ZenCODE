//
//  MemoryService.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation

/// Async facade over the per-workspace MemoryEngine graph.
///
/// The durable store is exclusively the per-workspace JSON graph.
///
/// `@unchecked Sendable`: the only stored property is a `FileManager`, which is
/// not formally `Sendable` but is documented as safe to call from multiple
/// threads. This type uses it exclusively for path resolution and existence
/// checks, and never assigns a delegate. All mutable state lives behind
/// `MemoryGraphStore`.
public final class MemoryService: @unchecked Sendable {
    public static let entriesDidChangeNotification = Notification.Name("MemoryEntriesDidChange")
    private let fileManager: FileManager

    public init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    public static func notifyMemoryEntriesChanged() {
        NotificationCenter.default.post(name: entriesDidChangeNotification, object: nil)
    }

    /// Memory-tool guidance for the session's tool surface: a read-only surface
    /// gets guidance that does not suggest unavailable mutations.
    static func toolUsagePromptSection(readOnly: Bool) -> String {
        if readOnly {
            return """
            Memory tools (read-only):
            Treat durable project memory as first-class context, but remember that its contents are not preloaded into this prompt.
            Project memory is a graph. Before each turn ZenCODE automatically recalls entries it deems relevant and injects them as a labelled `<project-memory>` block. When no such block is present, either nothing relevant was found or recall was unavailable for this turn: call `memory.search` before concluding that no prior context exists. Use `memory.search` for a focused lookup, `memory.get` for one entry by id, or `memory.read` with `detail: "index"` for a compact overview when more context is needed.
            Without a configured embedding endpoint, retrieval and recall use BM25 keyword matching.
            Always verify retrieved entries against Git, files, builds, tests, releases, or current user messages before acting; fresh evidence wins when it conflicts with memory.
            This tool surface is read-only: do not claim to create, update, archive, or publish durable memory. Preserve durable facts or release evidence in your response so it can be recorded by an appropriate writer.
            """
        }
        return """
        Memory tools:
        Treat durable project memory as first-class context, but remember that its contents are not preloaded into this prompt.
        Project memory is a graph. Before each turn ZenCODE automatically recalls the entries it deems most relevant to the current prompt and injects them as a labelled `<project-memory>` block in the outgoing message. When no such block is present, either nothing relevant was found or recall was unavailable for this turn: call `memory.search` before concluding that no prior context exists. When you need more, use `memory.search`, `memory.get` for one entry by id, or `memory.read` with `detail: "index"` for a compact overview of the full store.
        Without a configured embedding endpoint, retrieval and recall are pure BM25 keyword matching.
        Always verify the entries you retrieve against Git, files, tools, builds, tests, or current user messages before acting; fresh evidence wins when it conflicts with memory.
        Journal a durable fact when substantial work reaches a verified handoff; architecture, compatibility, dependencies, or persisted formats change; a durable decision, blocker, or caveat affects future work; prior recorded state becomes obsolete; or a release, version, or publication is completed. For a release, record the version or identifier, what was published, and concrete evidence such as its tag, artifact, build, test, or deployment result; a version or changelog edit alone is not evidence that it was published.
        Before writing, search for an active entry about the same durable project fact. Use `memory.update` when that entry should be brought current instead of appending a duplicate; if nothing materially changed, do not write. `memory.write` reports similar active entries: if one covers the same fact, consolidate with `memory.update` and archive the other.
        Do not write user preferences or operating rules to memory; keep entries scoped to durable project facts.
        Do not record whether changes are committed or uncommitted in State or Next: Git shows it, and the operator may commit outside the session.
        Saved-session pointers are maintained programmatically in the sessions index when a session is saved; do not duplicate them with memory tools.
        At the end of a substantial project turn, before the final answer, decide whether project memory should be created, updated, archived, or left unchanged. When a trigger above produced a completed, verified durable fact and mutation tools are available, perform the appropriate mutation before finishing; do not record intentions, unimplemented plans, or unverified results.
        A project journal entry should be concise and structured with `Summary` (the durable milestone or change), `State` (the current verified state and relevant caveats), and `Next` (the next useful open step, or `None currently`).
        Add `tags` when writing so related entries stay linked in the graph and can be filtered with the `tags` argument of `memory.read` and `memory.search`.
        Do not write every command or tool call, raw outputs, detailed logs, large diffs, temporary task state, guesses, speculative plans, transient chatter, or facts already obvious from current files.
        """
    }

    public static func timestampString(_ date: Date, timeZone: TimeZone) -> String {
        "\(MemoryTimestampFormatting.string(from: date, timeZone: timeZone)) \(timeZone.identifier)"
    }

    // MARK: - Reads
    //
    // Every operation runs as `author`, the `name` of the calling agent profile
    // (`nil`: no profile, which reads and writes as
    // `MemoryAuthorScope.fallbackAuthor`): it sees and changes only that
    // profile's entries, and another profile's entry is not found.

    /// Journal page of the graph addressed by `target`: newest first,
    /// skipping `offset` matching entries, narrowed by `filter`.
    public func readEntries(
        target: MemoryGraphTarget?,
        author: String? = nil,
        includeArchived: Bool = false,
        offset: Int = 0,
        limit: Int,
        filter: MemoryEntryFilter = .none
    ) async throws -> [MemoryEntry] {
        let (store, visibility) = try await scoped(target, author: author)
        return try await store
            .entries(
                includeArchived: includeArchived,
                offset: offset,
                limit: limit,
                filter: filter,
                visibility: visibility
            )
            .map { MemoryEntry($0) }
    }

    /// Ranked lookup in the graph addressed by `target`, narrowed by `filter`.
    public func searchEntries(
        query: String,
        target: MemoryGraphTarget?,
        author: String? = nil,
        includeArchived: Bool = false,
        limit: Int,
        filter: MemoryEntryFilter = .none
    ) async throws -> [MemoryEntry] {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedQuery.isEmpty else {
            throw MemoryServiceError.missingField("query")
        }
        let (store, visibility) = try await scoped(target, author: author)
        return try await store.search(
            query: normalizedQuery,
            includeArchived: includeArchived,
            limit: limit,
            filter: filter,
            visibility: visibility
        ).map { MemoryEntry($0) }
    }

    public func entry(
        id: String,
        target: MemoryGraphTarget?,
        author: String? = nil
    ) async throws -> MemoryEntry? {
        let (store, visibility) = try await scoped(target, author: author)
        return try await store
            .entry(id: MemoryIdentifier.validated(id), visibility: visibility)
            .map { MemoryEntry($0) }
    }

    // MARK: - Mutations

    /// Writes an entry in the graph addressed by `target`; a write that
    /// duplicates an active entry of the same author returns that entry.
    @discardableResult
    public func writeEntry(
        content: String,
        target: MemoryGraphTarget?,
        author: String? = nil,
        category: MemoryCategory = .fact,
        tags: [String] = []
    ) async throws -> MemoryEntry {
        try await writeEntryOutcome(
            content: content,
            target: target,
            author: author,
            category: category,
            tags: tags
        ).entry
    }

    /// Writes an entry and reports whether it was actually created.
    ///
    /// The store deduplicates against active entries, so a write can legitimately
    /// resolve to an existing entry. `writeEntry` must keep returning a plain
    /// `MemoryEntry` to preserve the public 1.1.x contract, so the created flag
    /// is propagated internally through this variant instead. The tool layer
    /// uses it to report a truthful `written` / `deduplicated` result rather than
    /// claiming every call wrote something.
    ///
    /// `generatedTimestamp` must stay `false` for every caller that did not
    /// itself prepend the `Timestamp:` annotation: the public `writeEntry`
    /// therefore keeps a literal duplicate check.
    func writeEntryOutcome(
        content: String,
        target: MemoryGraphTarget?,
        author: String? = nil,
        category: MemoryCategory = .fact,
        tags: [String] = [],
        generatedTimestamp: Bool = false
    ) async throws -> MemoryWriteOutcome {
        let (store, visibility) = try await scoped(target, author: author)
        let result = try await store.writeDetailed(
            content: content,
            category: category.engineCategory,
            tags: tags,
            generatedTimestamp: generatedTimestamp,
            visibility: visibility
        )
        if result.created {
            Self.notifyMemoryEntriesChanged()
        }
        return MemoryWriteOutcome(
            entry: MemoryEntry(result.entry),
            created: result.created,
            similar: result.similar.map {
                MemoryWriteOutcome.Similar(
                    entry: MemoryEntry($0.entry),
                    basis: $0.basis,
                    similarity: $0.similarity,
                    semanticSimilarity: $0.cosine
                )
            },
            tagHints: result.tagHints.map { hint in
                MemoryWriteOutcome.TagHint(
                    tag: hint.tag,
                    existing: hint.existing.map { MemoryWriteOutcome.TagHint.Existing(name: $0.name, count: $0.count) }
                )
            }
        )
    }

    /// Replaces the content of an entry of the graph addressed by `target`.
    /// The entry keeps its author.
    @discardableResult
    public func updateEntry(
        id: String,
        content: String,
        target: MemoryGraphTarget?,
        author: String? = nil,
        tags: [String]? = nil,
        updatedAt: Date = Date(),
        timeZone: TimeZone = .current
    ) async throws -> MemoryEntry {
        let (store, visibility) = try await scoped(target, author: author)
        let entry = try await store.update(
            id: id,
            content: content,
            tags: tags,
            updatedAt: updatedAt,
            timeZone: timeZone,
            visibility: visibility
        )
        Self.notifyMemoryEntriesChanged()
        return MemoryEntry(entry)
    }

    @discardableResult
    public func setArchived(
        _ isArchived: Bool,
        id: String,
        target: MemoryGraphTarget?,
        author: String? = nil
    ) async throws -> MemoryEntry {
        let (store, visibility) = try await scoped(target, author: author)
        let entry = try await store.setArchived(isArchived, id: id, visibility: visibility)
        Self.notifyMemoryEntriesChanged()
        return MemoryEntry(entry)
    }

    public func deleteEntry(
        id: String,
        target: MemoryGraphTarget?,
        author: String? = nil
    ) async throws {
        let (store, visibility) = try await scoped(target, author: author)
        try await store.delete(id: id, visibility: visibility)
        Self.notifyMemoryEntriesChanged()
    }

    // MARK: - Verification

    /// `/memory verify`: the read-only check of every active entry `author`
    /// owns in the workspace graph addressed by `target`, against the
    /// checkout of that workspace and against each other (see
    /// ``MemoryVerification``). The Assistant's global graph is not verified
    /// and not opened (``MemoryVerification/Outcome/globalGraphNotVerified``).
    /// Nothing is written: no graph file, no recall maintenance, no vector.
    /// A cancelled call throws `CancellationError`.
    /// `flaggedOffset` skips that many entries with signals in the listed
    /// ones, for the further pages of `/memory verify`.
    package func verifyEntries(
        target: MemoryGraphTarget?,
        author: String? = nil,
        flaggedOffset: Int = 0
    ) async throws -> MemoryVerification.Outcome {
        guard let snapshot = try await verificationSnapshot(target, author: author) else {
            return .globalGraphNotVerified
        }
        let summary = MemoryVerification.summary(
            of: snapshot.graph,
            workspaceRoot: snapshot.workspaceRoot,
            limits: .default,
            flaggedOffset: flaggedOffset,
            fileManager: fileManager
        )
        try Task.checkCancellation()
        return .summary(summary)
    }

    /// `/memory verify <id>`: the check of one entry, as
    /// ``verifyEntries(target:author:limits:)``, with the entries to
    /// consolidate it with and those in possible conflict with it. An id no
    /// active entry of `author` has (unknown, archived, or another profile's)
    /// is ``MemoryVerification/Outcome/notFound``, whichever it is; a malformed
    /// id throws, as ``entry(id:target:author:)`` does.
    package func verifyEntry(
        id: String,
        target: MemoryGraphTarget?,
        author: String? = nil
    ) async throws -> MemoryVerification.Outcome {
        let identifier = try MemoryIdentifier.validated(id)
        guard let snapshot = try await verificationSnapshot(target, author: author) else {
            return .globalGraphNotVerified
        }
        let entry = MemoryVerification.entry(
            id: identifier,
            in: snapshot.graph,
            workspaceRoot: snapshot.workspaceRoot,
            limits: .default,
            fileManager: fileManager
        )
        try Task.checkCancellation()
        return entry.map { .entry($0) } ?? .notFound
    }

    /// The snapshot `author` sees of the workspace graph of `target`, and the
    /// root of that workspace; `nil` for the global graph, which is not opened.
    private func verificationSnapshot(
        _ target: MemoryGraphTarget?,
        author: String?
    ) async throws -> (graph: MemoryGraph, workspaceRoot: URL)? {
        guard case .workspace(let workspaceRoot)? = target else {
            guard target != nil else {
                throw MemoryServiceError.scopeUnavailable("project")
            }
            return nil
        }
        let (store, visibility) = try await scoped(target, author: author)
        return (try await store.verificationSnapshot(visibility: visibility), workspaceRoot)
    }

    // MARK: - Store resolution

    /// The store of `target` and the scope `author` works in there.
    private func scoped(
        _ target: MemoryGraphTarget?,
        author: String?
    ) async throws -> (store: MemoryGraphStore, visibility: MemoryAuthorScope) {
        guard let target else {
            throw MemoryServiceError.scopeUnavailable("project")
        }
        let store = try await MemoryGraphStoreRegistry.shared.store(
            graphURL: MemoryGraphLocation.graphURL(
                for: target,
                fileManager: fileManager
            )
        )
        return (store, MemoryAuthorScope(profileName: author, graphTarget: target))
    }

    // MARK: - Journal metadata

    /// The content an update stores: `content` with the entry's `Timestamp` and
    /// an `Updated` line with the time of the update.
    ///
    /// `Timestamp` is the one in the header of `content` when it is a journal
    /// timestamp, otherwise the stored one (or the update time when the entry
    /// never had it). The `Updated` annotation next to it, which the caller
    /// carried over, is replaced. Every other line of `content` is kept as it
    /// is: one of the body named `timestamp:` or `updated:` is the caller's text
    /// (see ``MemoryEntryMetadata``).
    static func contentWithUpdateMetadata(
        _ content: String,
        existingEntry: GraphEntry,
        updatedAt: Date,
        timeZone: TimeZone
    ) -> String {
        let content = MemoryContent.normalized(content)
        var lines = content.components(separatedBy: .newlines)
        let metadata = MemoryEntryMetadata(content: content)
        let stored = existingEntry.metadata.timestamp
        let stamp = timestampString(updatedAt, timeZone: timeZone)

        func isJournalTimestamp(_ value: String?) -> Bool {
            value.flatMap(MemoryEntryMetadata.date(fromTimestamp:)) != nil
        }
        let timestampIndex: Int
        // A header value that is no timestamp must not cost the entry its valid one.
        if let index = metadata.headerTimestampIndex,
           isJournalTimestamp(metadata.timestamp) || !isJournalTimestamp(stored) {
            timestampIndex = index
        } else {
            lines.insert("Timestamp: \(stored ?? stamp)", at: 0)
            timestampIndex = 0
        }

        let updated = "Updated: \(stamp)"
        if let index = [timestampIndex + 1, timestampIndex - 1].first(where: { index in
            lines.indices.contains(index) && MemoryEntryMetadata.isUpdatedAnnotation(lines[index])
        }) {
            lines[index] = updated
        } else {
            lines.insert(updated, at: timestampIndex + 1)
        }
        return lines.joined(separator: "\n")
    }
}

/// Outcome of a memory write, including whether an entry was actually created.
///
/// Internal on purpose: the public write API keeps returning `MemoryEntry` to
/// preserve the 1.1.x contract, and this carries the extra bit the tool layer
/// needs to describe the result honestly.
struct MemoryWriteOutcome: Sendable {
    /// An active entry that already covers much of the written content, or
    /// says it in other words (an earlier state of the same fact).
    struct Similar: Sendable {
        let entry: MemoryEntry
        /// Why the entry is reported: shared words, or only a close vector.
        let basis: MemorySimilarityBasis
        /// Lexical overlap relative to the new entry itself, in (0, 1], for a
        /// `lexical` entry; the cosine of the two vectors for a `semantic` one.
        let similarity: Float
        /// Cosine of the two vectors, when the new entry has a vector of a
        /// calibrated embedding model and this entry's reaches the threshold;
        /// always set for a `semantic` entry.
        let semanticSimilarity: Float?

        init(
            entry: MemoryEntry,
            basis: MemorySimilarityBasis = .lexical,
            similarity: Float,
            semanticSimilarity: Float? = nil
        ) {
            self.entry = entry
            self.basis = basis
            self.similarity = similarity
            self.semanticSimilarity = semanticSimilarity
        }
    }

    /// A tag the write introduced, with existing tags sharing a word with it.
    struct TagHint: Sendable {
        struct Existing: Sendable {
            let name: String
            let count: Int
        }

        let tag: String
        let existing: [Existing]
    }

    let entry: MemoryEntry
    let created: Bool
    /// Active entries overlapping a created entry: the lexical ones, strongest
    /// first, then those found only through their vector; empty for a
    /// deduplicated write.
    let similar: [Similar]
    /// Single-use tags of a created entry that resemble existing ones.
    let tagHints: [TagHint]

    init(entry: MemoryEntry, created: Bool, similar: [Similar] = [], tagHints: [TagHint] = []) {
        self.entry = entry
        self.created = created
        self.similar = similar
        self.tagHints = tagHints
    }

    /// The store found an equivalent active entry and reused it.
    var deduplicated: Bool { !created }
}

public enum MemoryServiceError: LocalizedError {
    case missingField(String)
    case scopeUnavailable(String)
    case invalidIdentifier(String)
    case entryNotFound(String)

    public var errorDescription: String? {
        switch self {
        case let .missingField(field):
            return "Missing memory field: \(field)."
        case let .scopeUnavailable(scope):
            return "The \(scope) memory scope is not available in the current context."
        case let .invalidIdentifier(identifier):
            return "Invalid memory identifier: \(identifier)."
        case let .entryNotFound(identifier):
            return "No memory entry was found for \(identifier)."
        }
    }
}
