//
//  ChatMemoryBrowser.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 14/12/26.
//
//  The project memory of the selected agent as a host browses it: pages of
//  entries, one entry, and the writes the session's grant allows.
//

import Foundation

/// The actions on a memory entry that a session's effective tool grant
/// allows: the one rule of the terminal's `/memory` panel and of every host
/// that browses the project memory (``ChatMemoryBrowser/actions``).
public struct ChatMemoryEntryActions: OptionSet, Sendable, Hashable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// Archive an active entry: `memory.archive`.
    public static let archive = ChatMemoryEntryActions(rawValue: 1 << 0)
    /// Restore an archived entry: `memory.restore`.
    public static let restore = ChatMemoryEntryActions(rawValue: 1 << 1)
    /// Delete an entry, active or archived. The delete has no tool of its
    /// own: it needs both `memory.archive` and `memory.write` (the prudent
    /// reading of the grant: whoever may archive and write may remove).
    public static let delete = ChatMemoryEntryActions(rawValue: 1 << 2)

    /// The actions `allowedToolNames` allows, each tool checked with
    /// `DirectToolExecutor.isAllowed`: an empty set or a read-only grant
    /// allows none.
    public init(allowedToolNames: Set<String>) {
        func allows(_ tool: String) -> Bool {
            DirectToolExecutor.isAllowed(tool, allowedToolNames: allowedToolNames)
        }
        var actions: ChatMemoryEntryActions = []
        if allows("memory.archive") { actions.insert(.archive) }
        if allows("memory.restore") { actions.insert(.restore) }
        if allows("memory.archive"), allows("memory.write") { actions.insert(.delete) }
        self = actions
    }
}

/// One page of the project memory of an agent, or of the entries of it that
/// match a search (``ChatMemoryBrowser/page(offset:limit:matching:)``).
public struct ChatMemoryPage: Sendable, Equatable {
    /// The entries of the page, newest first, archived ones included.
    public let entries: [MemoryEntry]
    /// More entries follow the page: more of the matching ones, for a page
    /// of a search.
    public let hasMore: Bool

    public init(entries: [MemoryEntry], hasMore: Bool) {
        self.entries = entries
        self.hasMore = hasMore
    }
}

/// How many entries the project memory of an agent holds, and how many of
/// them match a search (``ChatMemoryBrowser/count(matching:)``): the counter
/// of a host's list, as the terminal's `/memory` panel shows it
/// (`Matches: N of M`).
public struct ChatMemoryCount: Sendable, Equatable {
    /// The entries of the author, archived ones included.
    public let total: Int
    /// The entries of them that match the search; ``total`` without one.
    public let matching: Int

    public init(total: Int, matching: Int) {
        self.total = total
        self.matching = matching
    }
}

/// The memory of one agent, as a host browses it: the entries the terminal's
/// `/memory` panel lists, a page at a time, and the writes of that panel. The
/// graph is ``graphTarget``: the workspace graph of one working directory, or
/// the Assistant's global graph.
///
/// A browser is fixed when it is created
/// (``ChatSessionController/memoryBrowser()``): the workspace, the author, and
/// the actions the session's grant allowed then. It does not follow the
/// session: a host that writes asks the controller for a new browser right
/// before each write, checks that it addresses the same workspace and author
/// as the entries it shows, and offers only the actions of the new one.
///
/// Everything goes through ``MemoryService`` on ``graphTarget`` as ``author``,
/// as the agent's own
/// `memory.*` tools do: another profile's entry is neither listed nor found
/// nor changed, not even by its ID. Reads never write. The entries come back
/// without their embedding vector (``MemoryEntry/embedding`` is `nil`; the
/// ``MemoryEntry/embeddingModel`` stays): a browser shows it to nobody.
public struct ChatMemoryBrowser: Sendable {
    /// The working directory of the session, standardized.
    public let workspace: URL
    /// The graph the browser reads and writes: the workspace graph of
    /// ``workspace``, or the global graph when the agent is the Assistant.
    public let graphTarget: MemoryGraphTarget
    /// The `name` of the agent profile the browser reads and writes as;
    /// `nil` without a profile, which reads as the fallback author.
    public let author: String?
    /// The author as the memory records it: the trimmed profile name, or
    /// the author of a session without a profile (`Developer`).
    public let authorDisplayName: String
    /// The actions the session's effective tool grant allowed when the
    /// browser was created.
    public let actions: ChatMemoryEntryActions
    private let service: MemoryService

    /// `graphTarget` `nil` addresses the workspace graph of `workspace`.
    package init(
        workspace: URL,
        author: String?,
        actions: ChatMemoryEntryActions,
        graphTarget: MemoryGraphTarget? = nil,
        service: MemoryService = MemoryService()
    ) {
        let workspace = workspace.standardizedFileURL
        let graphTarget = graphTarget ?? .workspace(workspace)
        self.workspace = workspace
        self.graphTarget = graphTarget
        self.author = author
        self.authorDisplayName = MemoryAuthorScope(
            profileName: author,
            graphTarget: graphTarget
        ).author
        self.actions = actions
        self.service = service
    }

    private var target: MemoryGraphTarget {
        graphTarget
    }

    /// The entries of ``author`` after the first `offset`, at most `limit`,
    /// newest first, archived ones included, and whether more follow: one
    /// entry more than the page is read to tell. A negative `offset` reads
    /// from the start; a `limit` below 1 reads no entry and still tells
    /// whether some exist there.
    ///
    /// With a `query` that has words, the page holds only the entries that
    /// match it (``ChatMemorySearchQuery/matches(_:)``), archived ones
    /// included, still newest first: `offset`, `limit` and ``ChatMemoryPage/hasMore``
    /// count the matching entries, not the whole memory. The journal of
    /// ``author`` is read whole to filter it. A `nil` or empty `query` pages
    /// the whole memory, as without one.
    public func page(
        offset: Int,
        limit: Int,
        matching query: ChatMemorySearchQuery? = nil
    ) async throws -> ChatMemoryPage {
        let limit = max(limit, 0)
        if let query, !query.isEmpty {
            let matching = try await service.readEntries(
                target: target,
                author: author,
                includeArchived: true,
                offset: 0,
                limit: .max,
                filter: .none
            )
            .filter { query.matches($0) }
            .dropFirst(max(offset, 0))
            return ChatMemoryPage(
                entries: matching.prefix(limit).map(Self.withoutVector),
                hasMore: matching.count > limit
            )
        }
        let read = try await service.readEntries(
            target: target,
            author: author,
            includeArchived: true,
            offset: max(offset, 0),
            limit: limit == .max ? .max : limit + 1,
            filter: .none
        )
        return ChatMemoryPage(
            entries: read.prefix(limit).map(Self.withoutVector),
            hasMore: read.count > limit
        )
    }

    /// How many entries ``author`` has, archived ones included, and how many
    /// of them match `query` (``ChatMemorySearchQuery/matches(_:)``): the
    /// entries the pages of ``page(offset:limit:matching:)`` with the same
    /// `query` list. The journal of ``author`` is read whole to count it; a
    /// `nil` or empty `query` matches every entry.
    public func count(matching query: ChatMemorySearchQuery? = nil) async throws -> ChatMemoryCount {
        let entries = try await service.readEntries(
            target: target,
            author: author,
            includeArchived: true,
            offset: 0,
            limit: .max,
            filter: .none
        )
        guard let query, !query.isEmpty else {
            return ChatMemoryCount(total: entries.count, matching: entries.count)
        }
        return ChatMemoryCount(total: entries.count, matching: entries.count { query.matches($0) })
    }

    /// The entry `id` as it is now; `nil` when it does not exist, or belongs
    /// to another author.
    public func entry(id: UUID) async throws -> MemoryEntry? {
        try await service.entry(id: id.uuidString, target: target, author: author)
            .map(Self.withoutVector)
    }

    /// Archives (`true`) or restores (`false`) the entry `id`, as
    /// `memory.archive` and `memory.restore` do, and answers it as it is
    /// afterwards. Throws ``MemoryServiceError/entryNotFound(_:)`` for an
    /// entry that is gone or belongs to another author.
    @discardableResult
    public func setArchived(_ isArchived: Bool, id: UUID) async throws -> MemoryEntry {
        Self.withoutVector(
            try await service.setArchived(isArchived, id: id.uuidString, target: target, author: author)
        )
    }

    /// Deletes the entry `id` from the graph, with no way back. Throws
    /// ``MemoryServiceError/entryNotFound(_:)`` for an entry that is gone or
    /// belongs to another author.
    public func delete(id: UUID) async throws {
        try await service.deleteEntry(id: id.uuidString, target: target, author: author)
    }

    /// `entry` without its embedding vector.
    private static func withoutVector(_ entry: MemoryEntry) -> MemoryEntry {
        var entry = entry
        entry.embedding = nil
        return entry
    }
}
