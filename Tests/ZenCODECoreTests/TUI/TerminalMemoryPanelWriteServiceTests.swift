//
//  TerminalMemoryPanelWriteServiceTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 14/12/26.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

// MARK: - A real graph

/// The panel over the real `MemoryService` of an isolated support directory,
/// as `Tester`, with every action granted: each helper opens a panel (a reopening
/// is a new panel over the same graph), presses its keys and checks what the
/// panel shows; the test checks what the service says.
@Suite
struct TerminalMemoryPanelWriteServiceTests {
    typealias Controller = TerminalMemoryPanelController
    private static let author = "Tester"

    @ChatSessionActor
    private static func openPanel(in workspace: URL) async -> MemoryPanelRig {
        let rig = MemoryPanelRig(
            rows: 16,
            columns: 100,
            permissions: { .all },
            operations: Controller.memoryOperations(workspace: workspace, author: author)
        )
        await rig.load(Controller.memoryRead(workspace: workspace, author: author))
        return rig
    }

    /// Opens the detail of the entry `id` in a panel that just opened.
    @ChatSessionActor
    private static func show(_ id: UUID, in rig: MemoryPanelRig) async {
        if rig.controller.shownID == nil {
            let index = rig.controller.records.firstIndex { $0.id == id.uuidString }
            #expect(index != nil)
            for _ in 0..<(index ?? 0) { await rig.controller.handle(.focusNext) }
            await rig.controller.handle(.confirm)
        }
        #expect(rig.controller.shownID == id.uuidString)
    }

    /// Presses a key of the entry's actions and waits for the write it starts.
    @ChatSessionActor
    private static func press(
        _ action: TerminalSubAgentDetailAction.MemoryEntryAction,
        in rig: MemoryPanelRig
    ) async {
        await rig.controller.handle(.memoryEntry(action))
        await rig.controller.writeTask?.value
    }

    @ChatSessionActor
    private static func archive(_ id: UUID, in workspace: URL) async {
        let rig = await openPanel(in: workspace)
        defer { rig.controller.stop() }
        await show(id, in: rig)
        #expect(rig.controller.readerMode == .memoryDetail([.archive, .delete]))

        await press(.archive, in: rig)

        // The detail stays open on the same entry, archived, with the keys of an archived entry.
        #expect(rig.controller.shownID == id.uuidString)
        #expect(rig.controller.records.first { $0.id == id.uuidString }?.isArchived == true)
        #expect(rig.recorder.text.contains("Status: Archived"))
        #expect(rig.recorder.text.contains("Entry archived."))
        #expect(rig.recorder.bottomBorder.contains("R restore · D delete"))
    }

    @ChatSessionActor
    private static func expectArchivedOnReopen(_ id: UUID, in workspace: URL) async {
        let rig = await openPanel(in: workspace)
        defer { rig.controller.stop() }
        #expect(rig.controller.records.first { $0.id == id.uuidString }?.isArchived == true)
        #expect(rig.recorder.text.contains(MemoryEntry.archivedLabel))
    }

    @ChatSessionActor
    private static func restore(_ id: UUID, in workspace: URL) async {
        let rig = await openPanel(in: workspace)
        defer { rig.controller.stop() }
        await show(id, in: rig)
        #expect(rig.controller.readerMode == .memoryDetail([.restore, .delete]))

        await press(.restore, in: rig)

        #expect(rig.controller.records.first { $0.id == id.uuidString }?.isArchived == false)
        #expect(rig.recorder.text.contains("Status: Active"))
        #expect(rig.recorder.text.contains("Entry restored."))
        #expect(rig.recorder.bottomBorder.contains("A archive · D delete"))
    }

    /// `D` then `N`, which keeps the entry in the graph, then `D` and `Y`.
    @ChatSessionActor
    private static func cancelThenDelete(_ id: UUID, in workspace: URL) async throws {
        let rig = await openPanel(in: workspace)
        defer { rig.controller.stop() }
        await show(id, in: rig)

        await press(.delete, in: rig)
        #expect(rig.controller.readerMode == .memoryDeleteConfirmation)
        await press(.cancelDelete, in: rig)
        #expect(rig.controller.shownID == id.uuidString)
        let kept = try await MemoryService().entry(
            id: id.uuidString,
            target: .workspace(workspace),
            author: author
        )
        #expect(kept != nil)

        await press(.delete, in: rig)
        await press(.confirmDelete, in: rig)
        #expect(!rig.controller.records.contains { $0.id == id.uuidString })
        #expect(rig.controller.shownID == nil)
        #expect(rig.recorder.text.contains("Entry deleted."))
    }

    /// Archive, restore and delete in one panel, with no reopening in between.
    /// `graphURL` is the graph to forget (so that the next read comes from the
    /// disk) after the restore, if any.
    @ChatSessionActor
    private static func archiveRestoreDelete(_ id: UUID, in workspace: URL, forgetting graphURL: URL?) async {
        let rig = await openPanel(in: workspace)
        defer { rig.controller.stop() }
        await show(id, in: rig)

        await press(.archive, in: rig)
        await press(.restore, in: rig)
        if let graphURL { await MemoryGraphStoreRegistry.shared.remove(graphURL: graphURL) }
        await press(.delete, in: rig)
        await press(.confirmDelete, in: rig)

        // The date the graph gives back is no change: the entry was deleted.
        #expect(!rig.recorder.text.contains("changed since it was shown"))
        #expect(!rig.controller.records.contains { $0.id == id.uuidString })
        #expect(rig.recorder.text.contains("Entry deleted."))
    }

    @Test("The whole cycle on a real graph: active, archived, restored, deleted, reopened and searched")
    func fullCycleOnTheRealGraph() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        let url = workspace.workspaceURL.standardizedFileURL

        try await workspace.withIsolatedSupport {
            let service = MemoryService()
            let target = MemoryGraphTarget.workspace(url)
            let graphURL = workspace.graphURL()
            func write(_ summary: String, as author: String) async throws -> MemoryEntry {
                try await service.writeEntry(content: "Summary: \(summary)", target: target, author: author)
            }
            func found(_ query: String, archived: Bool = false) async throws -> Set<UUID> {
                try await Set(
                    service.searchEntries(
                        query: query,
                        target: target,
                        author: Self.author,
                        includeArchived: archived,
                        limit: 10
                    ).map(\.id)
                )
            }
            func stored(_ entry: MemoryEntry, as author: String = Self.author) async throws -> MemoryEntry? {
                try await service.entry(id: entry.id.uuidString, target: target, author: author)
            }

            let older = try await write("older zebrafish note", as: Self.author)
            let newer = try await write("newer axolotl note", as: Self.author)
            let spareA = try await write("spare cuttlefish note", as: Self.author)
            let spareB = try await write("spare pangolin note", as: Self.author)
            let foreign = try await write("axolotl note of another author", as: "Other")
            #expect(try await found("axolotl") == [newer.id])

            // Active → archived: the entry leaves the search, and stays in the graph.
            await Self.archive(newer.id, in: url)
            #expect(try await stored(newer)?.isArchived == true)
            #expect(try await found("axolotl").isEmpty)
            #expect(try await found("axolotl", archived: true) == [newer.id])

            // Reopened, from the disk too: archived.
            await MemoryGraphStoreRegistry.shared.remove(graphURL: graphURL)
            let onDisk = try await MemoryGraphStore.open(graphURL: graphURL)
            #expect(try await onDisk.entry(id: newer.id.uuidString)?.active == false)
            await Self.expectArchivedOnReopen(newer.id, in: url)

            // Archived → restored: back in the search.
            await Self.restore(newer.id, in: url)
            #expect(try await stored(newer)?.isArchived == false)
            #expect(try await found("axolotl") == [newer.id])

            // A delete that is cancelled keeps the entry, one that is confirmed removes it.
            try await Self.cancelThenDelete(newer.id, in: url)
            #expect(try await stored(newer) == nil)
            #expect(try await found("axolotl", archived: true).isEmpty)
            #expect(try await found("zebrafish") == [older.id])

            // Delete right after a restore, in the panel that wrote it, and again once the graph
            // was reopened from the disk in between: the date it gives back is no change.
            await Self.archiveRestoreDelete(spareA.id, in: url, forgetting: nil)
            #expect(try await stored(spareA) == nil)
            await Self.archiveRestoreDelete(spareB.id, in: url, forgetting: graphURL)
            #expect(try await stored(spareB) == nil)
            #expect(try await stored(older)?.isArchived == false)

            // The entry of another author is out of reach of the panel of this one.
            let operations = Controller.memoryOperations(workspace: url, author: Self.author)
            #expect(try await operations.entry(foreign.id) == nil)
            await #expect(throws: MemoryServiceError.self) {
                _ = try await operations.setArchived(true, foreign.id)
            }
            await #expect(throws: MemoryServiceError.self) {
                try await operations.delete(foreign.id)
            }
            let untouched = try await stored(foreign, as: "Other")
            #expect(untouched?.isArchived == false)
        }
    }
}
