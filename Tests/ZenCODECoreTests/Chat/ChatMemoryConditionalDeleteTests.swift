//
//  ChatMemoryConditionalDeleteTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 14/12/26.
//
//  The rules the terminal's `/memory` panel and the app's memory sidebar share
//  before they delete an entry: the revision an entry is compared by, and the
//  delete that goes through only while the entry is still the one shown
//  (`deleted`, `changed`, `gone`, and `interrupted`). The graph case runs on a
//  throwaway support directory and workspace (`ChatFixture`), never on
//  `~/.zencode`.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct ChatMemoryConditionalDeleteTests {
    private static let author = "Developer"

    // MARK: - The revision

    @Test("A revision is the same entry, within a millisecond, with the same state and content")
    func revisionRule() {
        let shown = MemoryEntry(content: "Summary: Note", updatedAt: Date(timeIntervalSince1970: 1_700_000_000))
        let base = MemoryEntryRevision(shown)
        func revision(_ change: (inout MemoryEntry) -> Void) -> MemoryEntryRevision {
            var entry = shown
            change(&entry)
            return MemoryEntryRevision(entry)
        }

        // The graph rounds the dates it adopts after a save: that is no change.
        #expect(base.isSame(as: revision { $0.updatedAt.addTimeInterval(0.0005) }))
        // Nothing else of the entry counts.
        #expect(base.isSame(as: revision { $0.tags = ["other"]; $0.accessCount = 3 }))

        #expect(!base.isSame(as: revision { $0.updatedAt.addTimeInterval(0.002) }))
        #expect(!base.isSame(as: revision { $0.isArchived = true }))
        #expect(!base.isSame(as: revision { $0.content = "Summary: Note, edited" }))
        #expect(!base.isSame(as: MemoryEntryRevision(MemoryEntry(content: shown.content, updatedAt: shown.updatedAt))))
    }

    // MARK: - The flow

    private actor Calls {
        private(set) var names: [String] = []
        func record(_ name: String) { names.append(name) }
    }

    private struct ReadFailure: Error {}

    private static func flow(
        _ shown: MemoryEntry,
        read: @escaping @Sendable () async throws -> MemoryEntry?,
        delete: @escaping @Sendable () async throws -> Void = {},
        proceed: @escaping @Sendable () async -> Bool = { true }
    ) async throws -> (outcome: ChatMemoryDeleteOutcome, calls: [String]) {
        let calls = Calls()
        let outcome = try await MemoryEntryRevision(shown).deleteIfCurrent(
            read: {
                await calls.record("read")
                return try await read()
            },
            delete: {
                await calls.record("delete")
                try await delete()
            },
            proceed: {
                await calls.record("proceed")
                return await proceed()
            }
        )
        return (outcome, await calls.names)
    }

    @Test("The delete reads, asks, compares, and only then deletes an entry that is still the one shown")
    func scriptedOutcomes() async throws {
        let shown = MemoryEntry(content: "Summary: Note", updatedAt: Date(timeIntervalSince1970: 1_700_000_000))
        var edited = shown
        edited.content = "Summary: Note, edited"

        let deleted = try await Self.flow(shown, read: { shown })
        #expect(deleted.outcome == .deleted)
        #expect(deleted.calls == ["read", "proceed", "delete"])

        let changed = try await Self.flow(shown, read: { [edited] in edited })
        #expect(changed.outcome == .changed(edited))
        #expect(changed.calls == ["read", "proceed"])

        let gone = try await Self.flow(shown, read: { nil })
        #expect(gone.outcome == .gone)
        #expect(gone.calls == ["read"])

        let interrupted = try await Self.flow(shown, read: { shown }, proceed: { false })
        #expect(interrupted.outcome == .interrupted)
        #expect(interrupted.calls == ["read", "proceed"])

        // An entry that vanishes while it is read or deleted is gone, not a failure.
        let id = shown.id.uuidString
        let readVanished = try await Self.flow(shown, read: { throw MemoryServiceError.entryNotFound(id) })
        #expect(readVanished.outcome == .gone)
        let deleteVanished = try await Self.flow(
            shown, read: { shown }, delete: { throw MemoryServiceError.entryNotFound(id) }
        )
        #expect(deleteVanished.outcome == .gone)

        // Any other failure is the caller's, and nothing is deleted after a failed read.
        await #expect(throws: ReadFailure.self) {
            _ = try await Self.flow(shown, read: { throw ReadFailure() })
        }
    }

    // MARK: - The browser

    @Test("On the real graph, an answered entry is deleted, an edited or foreign one is kept")
    func browserOutcomes() async throws {
        try await ChatFixture.run { fixture in
            let workspaceRootURL = fixture.workspace.standardizedFileURL
            let service = MemoryService()
            let browser = ChatMemoryBrowser(workspace: fixture.workspace, author: Self.author, actions: [.delete])
            func write(_ summary: String, as author: String = Self.author) async throws -> MemoryEntry {
                try await service.writeEntry(
                    content: "Summary: \(summary)\nState: Distinct body of \(summary)", workspaceRootURL: workspaceRootURL, author: author
                )
            }

            // The entry a write answered counts as shown, the graph's rounding aside.
            let archived = try await write("Archived decision")
            let answered = try await browser.setArchived(true, id: archived.id)
            #expect(try await browser.delete(ifUnchanged: answered) == .deleted)
            #expect(try await browser.entry(id: archived.id) == nil)

            // Changed elsewhere: answered as it is now, and kept.
            let edited = try await write("Edited decision")
            let beforeContent = try #require(try await browser.entry(id: edited.id))
            try await service.updateEntry(
                id: edited.id.uuidString,
                content: "Summary: Edited decision\nState: Another distinct body",
                workspaceRootURL: workspaceRootURL,
                author: Self.author
            )
            let afterContent = try #require(try await browser.entry(id: edited.id))
            #expect(afterContent.content != beforeContent.content)
            #expect(try await browser.delete(ifUnchanged: beforeContent) == .changed(afterContent))
            #expect(try await browser.entry(id: edited.id) == afterContent)

            // Another author's entry is gone for this browser, and survives for its author.
            let foreign = try await write("Foreign decision", as: "Reviewer")
            #expect(try await browser.delete(ifUnchanged: foreign) == .gone)
            #expect(try await service.entry(id: foreign.id.uuidString, workspaceRootURL: workspaceRootURL, author: "Reviewer") != nil)
        }
    }
}
