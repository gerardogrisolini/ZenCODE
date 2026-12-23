//
//  ZenMemorySidebarModel+Writing.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 14/12/26.
//

import Foundation
import Observation
import ZenCODECore

extension ZenMemorySidebarModel {
    // MARK: - Writing

    /// Archives the active entry `id`.
    public func archive(_ id: UUID) {
        startWrite(.archive, id: id)
    }

    /// Restores the archived entry `id`.
    public func restore(_ id: UUID) {
        startWrite(.restore, id: id)
    }

    /// Deletes the entry `id` as the list shows it now, with no way back; the
    /// operator confirmed it.
    public func delete(_ id: UUID) {
        startWrite(.delete, id: id)
    }

    private func startWrite(_ kind: Write.Kind, id: UUID) {
        guard write == nil, let listed = browser,
              let shown = entries.first(where: { $0.id == id }) else { return }
        write = Write(entryID: id, kind: kind)
        status = nil
        let scope = scopeGeneration
        Task { [weak self] in
            await self?.perform(kind, on: shown, listed: listed, scope: scope)
            self?.write = nil
        }
    }

    private func perform(
        _ kind: Write.Kind,
        on shown: MemoryEntry,
        listed: ChatMemoryBrowser,
        scope: Int
    ) async {
        let current = await readBrowser()
        guard scope == scopeGeneration else { return }
        guard let current, Self.isSameScope(current, listed) else {
            await reload(status: Status(entryID: nil, isFailure: true, text: Self.scopeChangedMessage))
            return
        }
        browser = current
        actions = current.actions
        guard current.actions.contains(kind.requiredAction) else {
            status = Status(entryID: shown.id, isFailure: true, text: Self.notAllowedMessage)
            return
        }
        do {
            switch kind {
            case .archive, .restore:
                let entry = try await current.setArchived(kind == .archive, id: shown.id)
                guard scope == scopeGeneration else { return }
                replace(entry)
                status = Status(
                    entryID: shown.id,
                    isFailure: false,
                    text: kind == .archive ? "Archived." : "Restored."
                )
            case .delete:
                let outcome = try await current.delete(ifUnchanged: shown) {
                    await self.scopeGeneration == scope
                }
                guard scope == scopeGeneration else { return }
                switch outcome {
                case .deleted:
                    entries.removeAll { $0.id == shown.id }
                    // The entry was listed, so it matched ``listedSearch``.
                    count = count.map {
                        ChatMemoryCount(total: max(0, $0.total - 1), matching: max(0, $0.matching - 1))
                    }
                case let .changed(now):
                    replace(now)
                    status = Status(entryID: shown.id, isFailure: true, text: Self.changedMessage)
                case .gone:
                    await entryIsGone(shown.id)
                case .interrupted:
                    break
                }
            }
        } catch MemoryServiceError.entryNotFound(_) {
            guard scope == scopeGeneration else { return }
            await entryIsGone(shown.id)
        } catch {
            guard scope == scopeGeneration else { return }
            status = Status(entryID: shown.id, isFailure: true, text: error.localizedDescription)
        }
    }

    /// The entry `id` is not in the memory any more: it leaves the list,
    /// which is read again.
    private func entryIsGone(_ id: UUID) async {
        entries.removeAll { $0.id == id }
        await reload(status: Status(entryID: nil, isFailure: true, text: Self.goneMessage))
    }

    /// Puts `entry` in place of the row with its id, if the list has one.
    private func replace(_ entry: MemoryEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index] = entry
    }

    // MARK: - Rules

    /// What a read of the list from its start answers: the entries listed,
    /// each once, the ``count`` read with them, and whether more follow.
    struct Listing: Sendable {
        let entries: [MemoryEntry]
        let count: ChatMemoryCount
        let hasMore: Bool
    }

    /// Reads the list from its start for `search`. Without text it is the
    /// first `limit` entries of the memory, newest first, with a page's
    /// ``Listing/hasMore`` and the count of the memory
    /// (`ChatMemoryBrowser.page(offset:limit:matching:)` and
    /// `count(matching:)`). With text it is one call of
    /// `ChatMemoryBrowser.search(_:)`: the entries `memory.search` finds, by
    /// relevance, in one answer (no more follow, whatever the `limit`), counted
    /// as the found ones of all the entries of the memory.
    nonisolated static func read(
        _ browser: ChatMemoryBrowser,
        search: ChatMemorySearchQuery,
        limit: Int
    ) async throws -> Listing {
        guard !search.isEmpty else {
            let page = try await browser.page(offset: 0, limit: limit)
            let count = try await browser.count()
            return Listing(entries: unique(page.entries), count: count, hasMore: page.hasMore)
        }
        let result = try await browser.search(search)
        return Listing(
            entries: unique(result.entries),
            count: ChatMemoryCount(total: result.total, matching: result.entries.count),
            hasMore: false
        )
    }

    /// Whether `current` addresses the workspace and the author `listed`
    /// does: a write goes through it only then.
    nonisolated static func isSameScope(_ current: ChatMemoryBrowser, _ listed: ChatMemoryBrowser) -> Bool {
        current.workspace == listed.workspace && current.author == listed.author
    }

    /// `entries` with each id once, in their order.
    nonisolated static func unique(_ entries: [MemoryEntry]) -> [MemoryEntry] {
        var seen = Set<UUID>()
        return entries.filter { seen.insert($0.id).inserted }
    }
}
