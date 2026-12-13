//
//  TerminalMemoryPanelWriteTestSupport.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 14/12/26.
//
//  The fixtures of `TerminalMemoryPanelWriteTests`: the grant the panel asks
//  for, and an in-memory graph the panel writes through, whose hooks hold a
//  write or the read that precedes a delete, fail the next write, or change an
//  entry "from another process" at the worst moment. Nothing here touches a
//  terminal, `~/.zencode` or the clock of the machine.
//

import Foundation
@testable import ZenCODECore
@testable import ZenCODERuntime

extension TerminalMemoryPanelController.Actions {
    /// Every action of an entry.
    static let all: TerminalMemoryPanelController.Actions = [.archive, .restore, .delete]
}

/// The grant of the session as the panel reads it: the test changes it, and
/// counts how many times it was asked.
@ChatSessionActor
final class MemoryPanelGrant {
    var actions: TerminalMemoryPanelController.Actions
    private(set) var reads = 0

    init(_ actions: TerminalMemoryPanelController.Actions = .all) {
        self.actions = actions
    }

    func read() -> TerminalMemoryPanelController.Actions {
        reads += 1
        return actions
    }
}

/// An in-memory graph of entries, newest first, with the same contract as the
/// service the panel writes through: an archive or a restore answers the entry
/// as it is afterwards, a missing entry is `entryNotFound`, and a delete removes
/// the entry.
final class MemoryPanelFakeStore: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [MemoryEntry]
    private var log: [String] = []
    private var writeGate: MemoryPanelGate?
    private var entryGate: MemoryPanelGate?
    private var nextFailure: Error?
    private var readFailure: Error?
    private var changeBeforeEntryRead: (@Sendable (inout [MemoryEntry]) -> Void)?

    init(_ entries: [MemoryEntry]) {
        self.entries = entries
    }

    // MARK: Hooks and inspection

    /// The writes that reached the graph, in order: `archive <id>`, `restore <id>`, `delete <id>`.
    var mutations: [String] { lock.withLock { log } }

    /// Holds every archive and restore until the gate opens.
    func holdWrites(on gate: MemoryPanelGate) { lock.withLock { writeGate = gate } }

    /// Holds the read of an entry (the one a delete makes first) until the gate opens.
    func holdEntryRead(on gate: MemoryPanelGate) { lock.withLock { entryGate = gate } }

    /// The next archive, restore or delete fails with `error`.
    func failNextWrite(with error: Error) { lock.withLock { nextFailure = error } }

    /// Every read of the list fails with `error`.
    func failReads(with error: Error) { lock.withLock { readFailure = error } }

    /// `change` edits the graph, once, right before the next read of an entry.
    func changeBeforeNextEntryRead(_ change: @escaping @Sendable (inout [MemoryEntry]) -> Void) {
        lock.withLock { changeBeforeEntryRead = change }
    }

    /// Another process deletes the entry.
    func remove(_ id: UUID) {
        lock.withLock { entries.removeAll { $0.id == id } }
    }

    /// Another process changes the entry, stamping the change.
    func edit(_ id: UUID, _ change: (inout MemoryEntry) -> Void) {
        lock.withLock {
            guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
            change(&entries[index])
            entries[index].updatedAt = MemoryPanelFixtures.date(21)
        }
    }

    func entry(_ id: UUID) -> MemoryEntry? {
        lock.withLock { entries.first { $0.id == id } }
    }

    // MARK: What the panel uses

    /// The read of the panel.
    var read: @Sendable () async throws -> [MemoryEntry] {
        {
            try self.lock.withLock {
                if let failure = self.readFailure { throw failure }
                return self.entries
            }
        }
    }

    var operations: TerminalMemoryPanelController.Operations {
        .init(
            setArchived: { isArchived, id in try await self.setArchived(isArchived, id: id) },
            entry: { id in await self.readEntry(id) },
            delete: { id in try await self.delete(id) }
        )
    }

    private func setArchived(_ isArchived: Bool, id: UUID) async throws -> MemoryEntry {
        await lock.withLock { writeGate }?.wait()
        return try lock.withLock {
            try failIfAsked()
            guard let index = entries.firstIndex(where: { $0.id == id }) else {
                throw MemoryServiceError.entryNotFound(id.uuidString)
            }
            entries[index].isArchived = isArchived
            entries[index].updatedAt = MemoryPanelFixtures.date(20)
            log.append("\(isArchived ? "archive" : "restore") \(id.uuidString)")
            return entries[index]
        }
    }

    private func readEntry(_ id: UUID) async -> MemoryEntry? {
        await lock.withLock { entryGate }?.wait()
        return lock.withLock {
            if let change = changeBeforeEntryRead {
                changeBeforeEntryRead = nil
                change(&entries)
            }
            // The graph rounds the dates it adopts after a save: what is read
            // back differs from what the write answered by less than a
            // millisecond, which is no change.
            var entry = entries.first { $0.id == id }
            entry?.updatedAt.addTimeInterval(0.0000003)
            return entry
        }
    }

    private func delete(_ id: UUID) async throws {
        try lock.withLock {
            try failIfAsked()
            guard entries.contains(where: { $0.id == id }) else {
                throw MemoryServiceError.entryNotFound(id.uuidString)
            }
            entries.removeAll { $0.id == id }
            log.append("delete \(id.uuidString)")
        }
    }

    /// Must run under the lock.
    private func failIfAsked() throws {
        if let failure = nextFailure {
            nextFailure = nil
            throw failure
        }
    }
}
