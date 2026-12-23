//
//  TerminalMemoryPanelWriteTests+Delete.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 14/12/26.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

extension TerminalMemoryPanelWriteTests {
    // MARK: - Delete

    @Test("D asks for a confirmation with the title, only Y confirms, and N or Esc go back to the detail")
    func deleteNeedsAnExplicitYes() async {
        let notes = Notes()
        let store = MemoryPanelFakeStore(notes.all)
        let rig = await Self.openRig(store)
        await Self.openDetail(rig, at: 1)
        let id = notes.bravo.id.uuidString

        // Y without a confirmation asked for does nothing.
        await Self.send(.confirmDelete, to: rig)
        await Self.send(.cancelDelete, to: rig)
        #expect(rig.controller.pending == nil)

        await Self.send(.delete, to: rig)
        #expect(rig.controller.confirmingID == id)
        #expect(rig.controller.readerMode == .memoryDeleteConfirmation)
        #expect(rig.recorder.text.contains("Delete this entry?"))
        #expect(rig.recorder.text.contains("Bravo note"))
        #expect(rig.recorder.text.contains("ID: \(id)"))
        #expect(rig.recorder.bottomBorder.contains("Y delete · N/Esc cancel"))
        #expect(rig.recorder.modes.last == false)

        // Nothing else acts while the question is open.
        for action in [
            TerminalSubAgentDetailAction.memoryEntry(.archive), .memoryEntry(.restore), .memoryEntry(.delete),
            .confirm, .closeList, .focusNext, .focusPrevious,
        ] {
            await rig.controller.handle(action)
        }
        #expect(rig.controller.confirmingID == id)
        #expect(rig.controller.pending == nil)
        #expect(store.mutations.isEmpty)

        // N goes back to the detail it came from.
        await Self.send(.cancelDelete, to: rig)
        #expect(rig.controller.confirmingID == nil)
        #expect(rig.controller.shownID == id)
        #expect(!rig.recorder.text.contains("Delete this entry?"))
        #expect(rig.controller.readerMode == .memoryDetail([.archive, .delete]))

        // So does an Esc that reaches the panel as the detail's close: the detail stays.
        await Self.send(.delete, to: rig)
        await rig.controller.handle(.close)
        #expect(rig.controller.confirmingID == nil)
        #expect(rig.controller.shownID == id)
        #expect(rig.recorder.closed.isEmpty)
        #expect(store.mutations.isEmpty)
        #expect(store.entry(notes.bravo.id) != nil)
    }

    @Test("A confirmed delete removes the entry by id and the focus goes to the adjacent entry")
    func deleteMovesTheFocusToTheAdjacentEntry() async {
        func deleteEntry(at index: Int, of notes: Notes) async -> (rig: MemoryPanelRig, store: MemoryPanelFakeStore) {
            let store = MemoryPanelFakeStore(notes.all)
            let rig = await Self.openRig(store)
            await Self.openDetail(rig, at: index)
            await Self.send(.delete, to: rig)
            await Self.send(.confirmDelete, to: rig)
            #expect(rig.controller.pending?.write == .delete)
            #expect(rig.recorder.text.contains("Deleting the entry…"))
            await Self.settle(rig)
            return (rig, store)
        }
        let notes = Notes()

        // In the middle: the focus goes to the next entry.
        let middle = await deleteEntry(at: 1, of: notes)
        #expect(middle.store.mutations == ["delete \(notes.bravo.id.uuidString)"])
        #expect(middle.rig.controller.records.map(\.title) == ["Charlie note", "Alpha note"])
        #expect(middle.rig.controller.shownID == nil)
        #expect(Self.focusedIndex(middle.rig.controller) == 1)
        #expect(middle.rig.recorder.modes.last == true)
        #expect(middle.rig.recorder.text.contains("Entry deleted."))
        let rows = middle.rig.recorder.text.split(separator: "\n").map(String.init)
        #expect(rows.first { $0.contains("▸") }?.contains("Alpha note") == true)
        #expect(middle.rig.recorder.closed.isEmpty)

        // The last one: the focus goes to the previous entry.
        let last = await deleteEntry(at: 2, of: notes)
        #expect(last.rig.controller.records.map(\.title) == ["Charlie note", "Bravo note"])
        #expect(Self.focusedIndex(last.rig.controller) == 1)

        // The first one: the next entry is now the first.
        let first = await deleteEntry(at: 0, of: notes)
        #expect(first.rig.controller.records.map(\.title) == ["Bravo note", "Alpha note"])
        #expect(Self.focusedIndex(first.rig.controller) == 0)

        // The panel closes with the last entry, even when it was opened on the list.
        await first.rig.controller.handle(.confirm)
        await Self.send(.delete, to: first.rig)
        await Self.send(.confirmDelete, to: first.rig)
        await Self.settle(first.rig)
        #expect(first.rig.controller.records.count == 1)
        #expect(Self.focusedIndex(first.rig.controller) == 0)
        await first.rig.controller.handle(.confirm)
        await Self.send(.delete, to: first.rig)
        await Self.send(.confirmDelete, to: first.rig)
        await Self.settle(first.rig)
        #expect(first.rig.controller.records.isEmpty)
        #expect(first.rig.recorder.closed == [.dismissed])
        #expect(first.rig.controller.isStopped)
        #expect(first.store.mutations.count == 3)
    }

    @Test("The only entry of a panel opened on its detail closes the panel when deleted")
    func deletingTheOnlyEntryClosesThePanel() async {
        let only = Fixtures.entry("Only note")
        let store = MemoryPanelFakeStore([only])
        let rig = await Self.openRig(store)
        #expect(rig.controller.readerMode == .memoryDetail([.archive, .delete]))

        await Self.send(.delete, to: rig)
        await Self.send(.confirmDelete, to: rig)
        await Self.settle(rig)

        #expect(store.mutations == ["delete \(only.id.uuidString)"])
        #expect(rig.recorder.closed == [.dismissed])
        #expect(rig.controller.isStopped)
        #expect(store.entry(only.id) == nil)
    }

    @Test("A delete refuses an entry that changed since the detail showed it, and shows the new one")
    func deleteRefusesAChangedEntry() async {
        let notes = Notes()
        let store = MemoryPanelFakeStore(notes.all)
        let rig = await Self.openRig(store)
        await Self.openDetail(rig, at: 0)
        let id = notes.charlie.id
        store.changeBeforeNextEntryRead { entries in
            guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
            entries[index].content = "Charlie note edited elsewhere"
            entries[index].isArchived = true
            entries[index].updatedAt = MemoryPanelFixtures.date(21)
        }

        await Self.send(.delete, to: rig)
        await Self.send(.confirmDelete, to: rig)
        await Self.settle(rig)

        #expect(store.mutations.isEmpty)
        #expect(store.entry(id) != nil)
        #expect(rig.controller.status?.kind == .failure)
        #expect(rig.recorder.text.contains("changed since it was shown"))
        #expect(rig.controller.records.first?.title == "Charlie note edited elsewhere")
        #expect(rig.recorder.text.contains("Status: Archived"))
        #expect(rig.controller.confirmingID == nil)
        #expect(rig.controller.shownID == id.uuidString)
        #expect(rig.controller.readerMode == .memoryDetail([.restore, .delete]))

        // Seen again, the entry can be deleted.
        await Self.send(.delete, to: rig)
        await Self.send(.confirmDelete, to: rig)
        await Self.settle(rig)
        #expect(store.mutations == ["delete \(id.uuidString)"])
        #expect(rig.controller.records.map(\.title) == ["Bravo note", "Alpha note"])
    }

    @Test("A delete issued right after a write of the panel is not taken for a change")
    func deleteAfterRestoreIsNotAChange() async {
        let notes = Notes()
        let store = MemoryPanelFakeStore([Fixtures.entry("Charlie note", id: notes.charlie.id, day: 16, archived: true)])
        let rig = await Self.openRig(store)
        let id = notes.charlie.id.uuidString

        await Self.send(.restore, to: rig)
        await Self.settle(rig)
        await Self.send(.delete, to: rig)
        await Self.send(.confirmDelete, to: rig)
        await Self.settle(rig)

        #expect(store.mutations == ["restore \(id)", "delete \(id)"])
        #expect(rig.recorder.closed == [.dismissed])
    }

    // MARK: - The entry is gone

    @Test("An entry deleted elsewhere makes the panel read the entries again")
    func vanishedEntryReadsTheListAgain() async {
        let notes = Notes()
        let store = MemoryPanelFakeStore(notes.all)
        let rig = await Self.openRig(store)
        await Self.openDetail(rig, at: 0)

        store.remove(notes.charlie.id)
        await Self.send(.archive, to: rig)
        await Self.settle(rig)

        #expect(store.mutations.isEmpty)
        #expect(rig.controller.records.map(\.title) == ["Bravo note", "Alpha note"])
        #expect(rig.controller.shownID == nil)
        #expect(Self.focusedIndex(rig.controller) == 0)
        #expect(rig.controller.status?.kind == .failure)
        #expect(rig.recorder.text.contains("The entry no longer exists: the entries were read again."))
        #expect(rig.recorder.modes.last == true)

        // The same for a delete whose entry disappeared after the confirmation was asked.
        await rig.controller.handle(.confirm)
        await Self.send(.delete, to: rig)
        store.remove(notes.bravo.id)
        await Self.send(.confirmDelete, to: rig)
        await Self.settle(rig)
        #expect(store.mutations.isEmpty)
        #expect(rig.controller.records.map(\.title) == ["Alpha note"])
        #expect(rig.recorder.closed.isEmpty)
    }

    @Test("When nothing is left after the read, the panel reports it as an empty read does")
    func vanishedLastEntryReportsNoEntries() async {
        let only = Fixtures.entry("Only note")
        let store = MemoryPanelFakeStore([only])
        let rig = await Self.openRig(store)

        store.remove(only.id)
        await Self.send(.archive, to: rig)
        await Self.settle(rig)

        #expect(rig.recorder.failures == [.noEntries])
        #expect(store.mutations.isEmpty)
    }

    @Test("If the entries cannot be read again, the vanished entry is dropped and the failure is shown")
    func vanishedEntryWithAFailingReread() async {
        let notes = Notes()
        let store = MemoryPanelFakeStore(notes.all)
        let rig = await Self.openRig(store)
        await Self.openDetail(rig, at: 1)

        store.remove(notes.bravo.id)
        store.failReads(with: MemoryPanelReadError(errorDescription: "graph is corrupt"))
        await Self.send(.archive, to: rig)
        await Self.settle(rig)

        #expect(rig.controller.records.map(\.title) == ["Charlie note", "Alpha note"])
        #expect(Self.focusedIndex(rig.controller) == 1)
        #expect(rig.recorder.text.contains("reading the entries again failed: graph is corrupt"))
        #expect(rig.recorder.failures.isEmpty)
    }
}
