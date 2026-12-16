//
//  ChatMemoryConditionalDelete.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 14/12/26.
//
//  The delete of a memory entry that a host shows: it goes through only if the
//  entry, read again right before, is still the one shown. The rule of the
//  terminal's `/memory` panel and of every host that browses the project
//  memory. The re-read narrows the window in which a host deletes an entry that
//  changed after the operator saw it; it does not close it (see
//  ``MemoryEntryRevision/deleteIfCurrent(read:delete:proceed:)``).
//

import Foundation

/// What a delete conditioned on the revision of an entry came to
/// (``ChatMemoryBrowser/delete(ifUnchanged:proceed:)``).
public enum ChatMemoryDeleteOutcome: Sendable, Equatable {
    /// A fresh read still found the entry as it was shown, and it was deleted.
    case deleted
    /// The entry changed since it was shown: here it is as it is now, and
    /// nothing was deleted.
    case changed(MemoryEntry)
    /// The entry does not exist (any more), or belongs to another author:
    /// nothing was deleted.
    case gone
    /// The caller's check said to stop once the entry was read: nothing was
    /// compared or deleted.
    case interrupted
}

/// What tells that a memory entry is still the one a host showed: its
/// identifier, its last change, its state, and its content. The content is the
/// entry's own, not the text a host drew from it.
package struct MemoryEntryRevision: Sendable, Equatable {
    package let id: UUID
    package let updatedAt: Date
    package let isArchived: Bool
    package let content: String

    package init(_ entry: MemoryEntry) {
        id = entry.id
        updatedAt = entry.updatedAt
        isArchived = entry.isArchived
        content = entry.content
    }

    /// Whether `other` is the same entry in the same revision: the same last
    /// change, state, and content. The last change is compared to the
    /// millisecond: the graph rounds the dates it adopts after a save, so the
    /// entry a write answered and the one read back later may differ in the
    /// last digits without any change having happened. `==` compares exactly.
    package func isSame(as other: MemoryEntryRevision) -> Bool {
        id == other.id && abs(updatedAt.timeIntervalSince(other.updatedAt)) < 0.001
            && isArchived == other.isArchived && content == other.content
    }

    /// Deletes the entry if a fresh read still finds this revision: reads it
    /// through `read`; an entry that does not exist is
    /// ``ChatMemoryDeleteOutcome/gone``; then asks `proceed`, and `false` ends
    /// with ``ChatMemoryDeleteOutcome/interrupted``; an entry that is not this
    /// revision is ``ChatMemoryDeleteOutcome/changed(_:)`` and nothing is
    /// deleted; otherwise `delete` runs. An
    /// ``MemoryServiceError/entryNotFound(_:)`` thrown by `read` or `delete` is
    /// ``ChatMemoryDeleteOutcome/gone`` as well; any other error is thrown.
    ///
    /// This is not an atomic compare-and-delete: the read, the comparison, and
    /// the `delete` are separate steps, so a change made by another writer
    /// after the read is not noticed and the entry is deleted as it is then.
    package func deleteIfCurrent(
        read: @Sendable () async throws -> MemoryEntry?,
        delete: @Sendable () async throws -> Void,
        proceed: @Sendable () async -> Bool = { true }
    ) async throws -> ChatMemoryDeleteOutcome {
        do {
            guard let current = try await read() else { return .gone }
            guard await proceed() else { return .interrupted }
            guard MemoryEntryRevision(current).isSame(as: self) else { return .changed(current) }
            try await delete()
            return .deleted
        } catch MemoryServiceError.entryNotFound(_) {
            return .gone
        }
    }
}

extension ChatMemoryBrowser {
    /// Deletes the entry `shown` from the graph, with no way back, if a fresh
    /// read of it finds it as it was shown (same last change to the
    /// millisecond, same state, same content): the entry is read again, the
    /// copy read is compared with `shown`, and only then deleted. An entry that
    /// changed is answered as it is now and not deleted; one that is gone, or
    /// belongs to another author, is ``ChatMemoryDeleteOutcome/gone``.
    ///
    /// The check is not atomic with the delete: the read, the comparison, and
    /// the delete are separate steps, so an entry changed by another writer
    /// after the read is still deleted. The check narrows that window; it
    /// does not close it.
    ///
    /// `proceed` runs once the entry is read, before it is compared and
    /// deleted: a host whose view moved on meanwhile answers `false`, and
    /// nothing is deleted (``ChatMemoryDeleteOutcome/interrupted``). Like
    /// ``delete(id:)``, it does not check ``actions``: the host does, right
    /// before.
    public func delete(
        ifUnchanged shown: MemoryEntry,
        proceed: @Sendable () async -> Bool = { true }
    ) async throws -> ChatMemoryDeleteOutcome {
        try await MemoryEntryRevision(shown).deleteIfCurrent(
            read: { try await self.entry(id: shown.id) },
            delete: { try await self.delete(id: shown.id) },
            proceed: proceed
        )
    }
}
