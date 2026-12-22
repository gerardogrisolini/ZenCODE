//
//  TerminalMemoryPanelWriteTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 14/12/26.
//
//  Archive, restore and delete in the detail of the memory panel: the keys and
//  the help that go with the state of the entry and the grant, the delete
//  confirmation, writes that run in the background (one at a time, dropped
//  once the panel closed), concurrent changes (a changed or vanished entry),
//  errors, the focus after a delete, and, on a real graph of an isolated
//  support directory, the whole cycle active → archived → restored → deleted
//  with the panel opened again and the search of the service. Every case draws
//  into a recorder, never a terminal or `~/.zencode`.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

// MARK: - The controller

@Suite
@ChatSessionActor
struct TerminalMemoryPanelWriteTests {
    typealias Controller = TerminalMemoryPanelController
    typealias Fixtures = MemoryPanelFixtures

    /// The three entries of the cases, the newest first.
    struct Notes {
        let charlie = Fixtures.entry("Charlie note", day: 16)
        let bravo = Fixtures.entry("Bravo note", day: 15)
        let alpha = Fixtures.entry("Alpha note", day: 14)

        var all: [MemoryEntry] { [charlie, bravo, alpha] }
    }

    static func focusedIndex(_ controller: Controller) -> Int? {
        guard case let .choosing(_, focused) = controller.panel.mode else { return nil }
        return focused
    }

    /// A panel over `store`, opened with the grant of `grant`. The default
    /// height fits the whole detail of an entry, metadata included, between
    /// the margins of the panel.
    static func openRig(
        _ store: MemoryPanelFakeStore,
        grant: MemoryPanelGrant = MemoryPanelGrant(),
        rows: Int = 18
    ) async -> MemoryPanelRig {
        let rig = MemoryPanelRig(
            rows: rows,
            columns: 100,
            permissions: { grant.read() },
            operations: store.operations
        )
        await rig.load(store.read)
        return rig
    }

    /// Opens the detail of the entry at `index` of the list.
    static func openDetail(_ rig: MemoryPanelRig, at index: Int) async {
        for _ in 0..<index { await rig.controller.handle(.focusNext) }
        await rig.controller.handle(.confirm)
    }

    /// Waits for the write in flight to end.
    static func settle(_ rig: MemoryPanelRig) async {
        await rig.controller.writeTask?.value
    }

    static func send(_ action: TerminalSubAgentDetailAction.MemoryEntryAction, to rig: MemoryPanelRig) async {
        await rig.controller.handle(.memoryEntry(action))
    }

    // MARK: - Without permission

    @Test("Without a grant, or without operations, no key writes anything")
    func readOnlyPanelWritesNothing() async {
        let notes = Notes()
        let store = MemoryPanelFakeStore(notes.all)

        // A grant that allows nothing.
        let none = await Self.openRig(store, grant: MemoryPanelGrant([]))
        await Self.openDetail(none, at: 0)
        // Operations that were never given, whatever the grant says.
        let rig = MemoryPanelRig(columns: 100, permissions: { .all }, operations: nil)
        await rig.load(store.read)
        await Self.openDetail(rig, at: 0)

        for panel in [none, rig] {
            #expect(panel.controller.permitted.isEmpty)
            #expect(panel.controller.readerMode == .detail)
            #expect(panel.recorder.bottomBorder.contains("Esc back"))
            #expect(!panel.recorder.bottomBorder.contains("archive"))
            #expect(!panel.recorder.bottomBorder.contains("delete"))
            let frames = panel.recorder.frames.count
            for action in [
                TerminalSubAgentDetailAction.MemoryEntryAction.archive, .restore, .delete, .confirmDelete, .cancelDelete,
            ] {
                await Self.send(action, to: panel)
            }
            #expect(panel.controller.pending == nil)
            #expect(panel.controller.confirmingID == nil)
            #expect(panel.recorder.frames.count == frames)
        }
        #expect(store.mutations.isEmpty)
    }

    @Test("The keys shown are the ones that apply to the entry and the grant")
    func keysFollowTheEntryAndTheGrant() async {
        let archived = Fixtures.entry("Bravo note", day: 15, archived: true)
        let active = Fixtures.entry("Charlie note", day: 16)
        let store = MemoryPanelFakeStore([active, archived])

        let all = await Self.openRig(store)
        await Self.openDetail(all, at: 0)
        #expect(all.controller.readerMode == .memoryDetail([.archive, .delete]))
        #expect(all.recorder.bottomBorder.contains("A archive · D delete · Esc back"))
        #expect(!all.recorder.bottomBorder.contains("restore"))
        await all.controller.handle(.close)
        await Self.openDetail(all, at: 1)
        #expect(all.controller.readerMode == .memoryDetail([.restore, .delete]))
        #expect(all.recorder.bottomBorder.contains("R restore · D delete · Esc back"))
        #expect(!all.recorder.bottomBorder.contains("A archive"))

        // Only archive is granted: an archived entry has no key but the plain ones.
        let archiveOnly = await Self.openRig(store, grant: MemoryPanelGrant([.archive]))
        await Self.openDetail(archiveOnly, at: 0)
        #expect(archiveOnly.controller.readerMode == .memoryDetail([.archive]))
        #expect(archiveOnly.recorder.bottomBorder.contains("A archive · Esc back"))
        await archiveOnly.controller.handle(.close)
        await Self.openDetail(archiveOnly, at: 1)
        #expect(archiveOnly.controller.readerMode == .detail)
        #expect(!archiveOnly.recorder.bottomBorder.contains("restore"))
        await Self.send(.restore, to: archiveOnly)
        #expect(archiveOnly.controller.pending == nil)
        #expect(store.mutations.isEmpty)
    }

    // MARK: - Archive and restore

    @Test("A runs in the background, keeps the detail open and refreshes its state, metadata, keys and list")
    func archiveAndRestoreKeepTheDetail() async throws {
        let notes = Notes()
        let store = MemoryPanelFakeStore(notes.all)
        let gate = MemoryPanelGate()
        store.holdWrites(on: gate)
        let grant = MemoryPanelGrant()
        let rig = await Self.openRig(store, grant: grant)
        await Self.openDetail(rig, at: 0)
        let id = notes.charlie.id.uuidString
        #expect(rig.recorder.modes == [true, false])
        #expect(grant.reads == 1)

        await Self.send(.archive, to: rig)

        // The write is in flight: its progress is shown, the keys that write are gone, the input is not blocked.
        #expect(rig.controller.pending == Controller.PendingWrite(write: .archive, id: id))
        #expect(rig.recorder.text.contains("Archiving the entry…"))
        #expect(rig.controller.readerMode == .detail)
        #expect(!rig.recorder.bottomBorder.contains("archive"))
        #expect(await memoryPanelEventually { gate.hasStarted })
        let frames = rig.recorder.frames.count
        await rig.controller.handle(.pageDown)
        #expect(rig.recorder.frames.count > frames)

        // A second request, whatever it asks, finds the write in flight and does nothing.
        for action in [
            TerminalSubAgentDetailAction.MemoryEntryAction.archive, .restore, .delete, .confirmDelete,
        ] {
            await Self.send(action, to: rig)
        }
        #expect(rig.controller.confirmingID == nil)
        // Another panel's event, the shared-chat badge, redraws without touching the write.
        rig.recorder.unreadCount = 3
        rig.controller.redraw()
        #expect(rig.recorder.bottomBorder.contains("Chat: 3 new"))
        #expect(rig.recorder.text.contains("Archiving the entry…"))

        gate.open()
        await Self.settle(rig)

        #expect(store.mutations == ["archive \(id)"])
        #expect(rig.controller.pending == nil)
        #expect(rig.controller.shownID == id)
        #expect(rig.controller.records.first?.isArchived == true)
        #expect(rig.controller.readerMode == .memoryDetail([.restore, .delete]))
        #expect(rig.recorder.text.contains("Status: Archived"))
        #expect(rig.recorder.text.contains("Entry 1 of 3 · Archived"))
        #expect(rig.recorder.text.contains("Entry archived."))
        #expect(!rig.recorder.text.contains("Archiving the entry…"))
        #expect(rig.recorder.bottomBorder.contains("R restore · D delete · Esc back"))
        #expect(rig.recorder.closed.isEmpty)
        // The list shows the new state of the entry.
        await rig.controller.handle(.close)
        #expect(rig.recorder.text.contains(MemoryEntry.archivedLabel))

        // R is the mirror of A, on the same detail.
        await rig.controller.handle(.confirm)
        await Self.send(.restore, to: rig)
        #expect(rig.recorder.text.contains("Restoring the entry…"))
        await Self.settle(rig)
        #expect(store.mutations == ["archive \(id)", "restore \(id)"])
        #expect(rig.controller.records.first?.isArchived == false)
        #expect(rig.controller.readerMode == .memoryDetail([.archive, .delete]))
        #expect(rig.recorder.text.contains("Status: Active"))
        #expect(rig.recorder.text.contains("Entry restored."))
        #expect(grant.reads == 3)
    }

    @Test("A write goes to its entry by id even if the operator moves on to another one")
    func writeAddressesTheEntryById() async {
        let notes = Notes()
        let store = MemoryPanelFakeStore(notes.all)
        let gate = MemoryPanelGate()
        store.holdWrites(on: gate)
        let rig = await Self.openRig(store)
        await Self.openDetail(rig, at: 0)
        await Self.send(.archive, to: rig)
        #expect(await memoryPanelEventually { gate.hasStarted })

        // Back to the list and on to the next entry, while the write is in flight: no key writes there.
        await rig.controller.handle(.close)
        await rig.controller.handle(.focusNext)
        await rig.controller.handle(.confirm)
        #expect(rig.controller.shownID == notes.bravo.id.uuidString)
        #expect(rig.controller.readerMode == .detail)

        gate.open()
        await Self.settle(rig)

        #expect(store.mutations == ["archive \(notes.charlie.id.uuidString)"])
        #expect(rig.controller.records.map(\.isArchived) == [true, false, false])
        #expect(rig.controller.shownID == notes.bravo.id.uuidString)
        #expect(rig.controller.readerMode == .memoryDetail([.archive, .delete]))
    }

    @Test("A failed write is shown in the panel, and the keys come back")
    func failedWriteIsShown() async {
        let notes = Notes()
        let store = MemoryPanelFakeStore(notes.all)
        let rig = await Self.openRig(store)
        await Self.openDetail(rig, at: 0)
        store.failNextWrite(with: MemoryPanelReadError(errorDescription: "disk full\n\u{1B}[31mred"))

        await Self.send(.archive, to: rig)
        await Self.settle(rig)

        #expect(rig.controller.status?.kind == .failure)
        #expect(rig.recorder.text.contains("Could not archive the entry: disk full ␛[31mred"))
        #expect(rig.recorder.lastFrame.map(TerminalANSIText.stripANSI).allSatisfy(MemoryPanelFixtures.isSafe))
        #expect(rig.controller.records.first?.isArchived == false)
        #expect(rig.controller.pending == nil)
        #expect(rig.controller.readerMode == .memoryDetail([.archive, .delete]))

        // Moving to another view clears the message.
        await rig.controller.handle(.close)
        #expect(!rig.recorder.text.contains("Could not archive"))
    }

    @Test("The grant is read again right before the write: one withdrawn meanwhile writes nothing")
    func grantIsReadAgainBeforeTheWrite() async {
        let notes = Notes()
        let store = MemoryPanelFakeStore(notes.all)
        let grant = MemoryPanelGrant()
        let rig = await Self.openRig(store, grant: grant)
        await Self.openDetail(rig, at: 0)
        #expect(rig.controller.readerMode == .memoryDetail([.archive, .delete]))

        grant.actions = []
        await Self.send(.archive, to: rig)
        await Self.settle(rig)

        #expect(grant.reads == 2)
        #expect(store.mutations.isEmpty)
        #expect(rig.controller.permitted.isEmpty)
        #expect(rig.controller.readerMode == .detail)
        #expect(rig.recorder.text.contains("Could not archive the entry: the tools of this agent do not allow it."))
        #expect(!rig.recorder.bottomBorder.contains("archive"))
    }

    // MARK: - Closing

    @Test("An answer that comes after the panel closed is dropped")
    func lateAnswerAfterTheCloseIsIgnored() async {
        let only = Fixtures.entry("Only note")
        let store = MemoryPanelFakeStore([only])
        let gate = MemoryPanelGate()
        store.holdWrites(on: gate)
        let rig = await Self.openRig(store)

        await Self.send(.archive, to: rig)
        #expect(await memoryPanelEventually { gate.hasStarted })
        let task = rig.controller.writeTask
        // Another panel replaces this one, or a consent request closes it.
        await rig.controller.close(reason: .replaced)
        let frames = rig.recorder.frames.count
        let modes = rig.recorder.modes
        gate.open()
        await task?.value

        #expect(rig.recorder.closed == [.replaced])
        #expect(rig.recorder.frames.count == frames)
        #expect(rig.recorder.modes == modes)
        #expect(rig.recorder.failures.isEmpty)
        #expect(rig.controller.records.first?.isArchived == false)
        #expect(rig.controller.writeTask == nil)
        // Every key is ignored from now on.
        await Self.send(.archive, to: rig)
        await Self.send(.delete, to: rig)
        #expect(rig.recorder.frames.count == frames)
    }

    @Test("A panel that closes before the delete's read ends never issues the delete")
    func closeDuringTheDeletePreflightDeletesNothing() async {
        let only = Fixtures.entry("Only note")
        let store = MemoryPanelFakeStore([only])
        let gate = MemoryPanelGate()
        store.holdEntryRead(on: gate)
        let rig = await Self.openRig(store)

        await Self.send(.delete, to: rig)
        await Self.send(.confirmDelete, to: rig)
        #expect(await memoryPanelEventually { gate.hasStarted })
        let task = rig.controller.writeTask
        rig.controller.stop()
        gate.open()
        await task?.value

        #expect(store.mutations.isEmpty)
        #expect(store.entry(only.id) != nil)
        #expect(rig.recorder.closed.isEmpty)
    }
}
