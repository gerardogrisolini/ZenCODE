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

// MARK: - The keys and the grant

@Suite
struct TerminalMemoryPanelWriteKeyTests {
    private typealias Reader = TerminalInteractiveLineReader
    private typealias Controller = TerminalMemoryPanelController

    private static func action(_ key: Reader.Key, in mode: Reader.SubAgentDetailMode) -> TerminalSubAgentDetailAction? {
        Reader.subAgentDetailAction(for: key, mode: mode)
    }

    @Test("A, R and D, in either case, act only in the detail of an entry and only if the action applies")
    func lettersFollowTheActionsOfTheDetail() {
        let active = Reader.SubAgentDetailMode.memoryDetail([.archive, .delete])
        for letter in ["a", "A"] { #expect(Self.action(.character(letter), in: active) == .memoryEntry(.archive)) }
        for letter in ["d", "D"] { #expect(Self.action(.character(letter), in: active) == .memoryEntry(.delete)) }
        for letter in ["r", "R", "y", "n", "q", "x"] { #expect(Self.action(.character(letter), in: active) == nil) }

        let archived = Reader.SubAgentDetailMode.memoryDetail([.restore, .delete])
        for letter in ["r", "R"] { #expect(Self.action(.character(letter), in: archived) == .memoryEntry(.restore)) }
        for letter in ["a", "A"] { #expect(Self.action(.character(letter), in: archived) == nil) }

        // The keys of the detail still work.
        #expect(Self.action(.up, in: active) == .scrollUp)
        #expect(Self.action(.pageDown, in: active) == .pageDown)
        #expect(Self.action(.end, in: active) == .bottom)
        #expect(Self.action(.cancel, in: active) == .close)
        #expect(Self.action(.enter, in: active) == nil)

        // No action applies: no letter acts.
        for letter in ["a", "r", "d", "A", "R", "D"] {
            #expect(Self.action(.character(letter), in: .memoryDetail([])) == nil)
        }
    }

    @Test("No other panel binds A, R, D, Y or N")
    func otherPanelsKeepTheirKeys() {
        for mode in [Reader.SubAgentDetailMode.detail, .list, .closed] {
            for letter in ["a", "r", "d", "y", "n", "A", "R", "D", "Y", "N"] {
                #expect(Self.action(.character(letter), in: mode) == nil, "\(letter) in \(mode)")
            }
        }
        #expect(Self.action(.character("q"), in: .list) == .closeList)
        #expect(Self.action(.enter, in: .list) == .confirm)
        #expect(Self.action(.cancel, in: .detail) == .close)
        #expect(
            Reader.panelKeyRoute(for: .character("a"), subAgentDetailMode: .detail, isSharedChatReaderOpen: { false })
                == .swallowedByDetailPanel
        )
        #expect(
            Reader.panelKeyRoute(
                for: .character("a"),
                subAgentDetailMode: .memoryDetail([.archive]),
                isSharedChatReaderOpen: { false }
            ) == .subAgentDetail(.memoryEntry(.archive))
        )
    }

    @Test("The delete confirmation is confirmed by Y alone, cancelled by N and Esc, and swallows every other key")
    func deleteConfirmationKeys() {
        let mode = Reader.SubAgentDetailMode.memoryDeleteConfirmation
        for letter in ["y", "Y"] { #expect(Self.action(.character(letter), in: mode) == .memoryEntry(.confirmDelete)) }
        for letter in ["n", "N"] { #expect(Self.action(.character(letter), in: mode) == .memoryEntry(.cancelDelete)) }
        #expect(Self.action(.cancel, in: mode) == .memoryEntry(.cancelDelete))

        let others: [Reader.Key] = [
            .enter, .newline, .tab, .backspace, .delete, .up, .down, .pageUp, .pageDown, .home, .end,
            .paste("y"), .character(" "), .character("q"), .character("a"), .character("d"), .character("r"),
            .character("yes"), .character("1"), .unknown,
        ]
        for key in others {
            #expect(Self.action(key, in: mode) == nil, "\(key)")
            #expect(
                Reader.panelKeyRoute(for: key, subAgentDetailMode: mode, isSharedChatReaderOpen: { false })
                    == .swallowedByDetailPanel
            )
        }
        // End of input keeps its usual meaning.
        #expect(
            Reader.panelKeyRoute(for: .endOfInput, subAgentDetailMode: mode, isSharedChatReaderOpen: { false })
                == .editor
        )
    }

    @Test("The help shows only the keys that apply, and the memory modes belong to the memory panel alone")
    func helpFollowsTheKeys() {
        #expect(
            Controller.detailHelpText(actions: [.archive, .delete], detailReturnsToList: true)
                == "↑↓ PgUp PgDn Home End scroll · A archive · D delete · Esc back"
        )
        #expect(
            Controller.detailHelpText(actions: [.restore, .delete], detailReturnsToList: false)
                == "↑↓ PgUp PgDn Home End scroll · R restore · D delete · Esc close"
        )
        #expect(
            Controller.detailHelpText(actions: [.archive], detailReturnsToList: false)
                == "↑↓ PgUp PgDn Home End scroll · A archive · Esc close"
        )
        // Without any action it is the help of the other panels.
        #expect(
            Controller.detailHelpText(actions: [], detailReturnsToList: true)
                == Controller.listDetailPanelOverride.helpText
        )
        #expect(
            Controller.detailHelpText(actions: [], detailReturnsToList: false)
                == Controller.detailPanelOverride.helpText
        )
        #expect(Controller.panelModeOverride(for: .memoryDeleteConfirmation)?.helpText == "Y delete · N/Esc cancel")
        #expect(
            Controller.panelModeOverride(for: .memoryDetail([.restore]), detailReturnsToList: true)?.helpText
                == "↑↓ PgUp PgDn Home End scroll · R restore · Esc back"
        )
        #expect(
            TerminalDetailPanel.Kind.memory.panelModeOverride(for: .memoryDetail([.archive]))
                == Controller.panelModeOverride(for: .memoryDetail([.archive]))
        )

        for mode in [Reader.SubAgentDetailMode.memoryDetail(.all), .memoryDeleteConfirmation] {
            #expect(TerminalChat.subAgentPanelModeOverride(for: mode) == nil)
            #expect(TerminalChat.artifactsPanelModeOverride(for: mode) == nil)
            #expect(TerminalChat.toolLogsPanelModeOverride(for: mode) == nil)
        }
    }

    @Test("The panel model ignores the keys of the memory entries")
    func panelModelIgnoresMemoryEntryKeys() {
        var showing = TerminalSubAgentDetailPanel(mode: .showing, availability: .available)
        showing.replace(headerRows: [], bodyRows: (1...40).map { "row \($0)" }, frameRows: 12)
        let before = showing
        var choosing = TerminalSubAgentDetailPanel(
            mode: .choosing(entries: [.init(id: "a", title: "A"), .init(id: "b", title: "B")], focusedIndex: 1),
            availability: .available
        )
        let beforeChoosing = choosing
        for action in [
            TerminalSubAgentDetailAction.MemoryEntryAction.archive, .restore, .delete, .confirmDelete, .cancelDelete,
        ] {
            showing.apply(.memoryEntry(action), frameRows: 12)
            choosing.apply(.memoryEntry(action), frameRows: 12)
        }
        #expect(showing == before)
        #expect(choosing == beforeChoosing)
    }

    @Test("The grant of the session decides the actions: archive, restore, and delete with archive and write")
    func grantDecidesTheActions() {
        func actions(_ names: Set<String>) -> Controller.Actions {
            TerminalChat.memoryEntryActions(allowedToolNames: names)
        }
        let readTools: Set<String> = ["memory.read", "memory.search", "memory.get"]
        let writeTools: Set<String> = ["memory.write", "memory.update", "memory.archive", "memory.restore"]
        #expect(actions(readTools.union(writeTools)) == .all)
        #expect(actions(readTools).isEmpty)
        #expect(actions([]).isEmpty)
        #expect(actions(["files"]).isEmpty)
        #expect(actions(["memory.archive"]) == [.archive])
        #expect(actions(["memory.restore"]) == [.restore])
        // Delete has no tool of its own: it needs both archive and write.
        #expect(actions(["memory.archive", "memory.write"]) == [.archive, .delete])
        #expect(actions(["memory.archive", "memory.restore"]) == [.archive, .restore])
        #expect(actions(["memory.write", "memory.restore"]) == [.restore])
    }

    @Test("A read-only profile has the grant of its read-only tools, so the panel offers no key")
    func readOnlyProfileGetsNoAction() {
        let memoryTools: Set<String> = [
            "memory.read", "memory.search", "memory.get",
            "memory.write", "memory.update", "memory.archive", "memory.restore",
        ]
        let writer = AgentProfile(id: "writer", name: "Writer", role: .generic, tools: ["memory"])
        let reader = AgentProfile(id: "reviewer", name: "Reviewer", readOnly: true, role: .reviewer, tools: ["memory"])

        #expect(TerminalChat.memoryEntryActions(allowedToolNames: writer.resolvedAllowedToolNames(memoryTools)) == .all)
        let granted = reader.resolvedAllowedToolNames(memoryTools)
        #expect(granted.contains("memory.read"))
        #expect(!granted.contains("memory.archive"))
        #expect(TerminalChat.memoryEntryActions(allowedToolNames: granted).isEmpty)
    }
}

// MARK: - The controller

@Suite
@ChatSessionActor
struct TerminalMemoryPanelWriteTests {
    private typealias Controller = TerminalMemoryPanelController
    private typealias Fixtures = MemoryPanelFixtures

    /// The three entries of the cases, the newest first.
    private struct Notes {
        let charlie = Fixtures.entry("Charlie note", day: 16)
        let bravo = Fixtures.entry("Bravo note", day: 15)
        let alpha = Fixtures.entry("Alpha note", day: 14)

        var all: [MemoryEntry] { [charlie, bravo, alpha] }
    }

    private static func focusedIndex(_ controller: Controller) -> Int? {
        guard case let .choosing(_, focused) = controller.panel.mode else { return nil }
        return focused
    }

    /// A panel over `store`, opened with the grant of `grant`. The default
    /// height fits the whole detail of an entry, metadata included, between
    /// the margins of the panel.
    private static func openRig(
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
    private static func openDetail(_ rig: MemoryPanelRig, at index: Int) async {
        for _ in 0..<index { await rig.controller.handle(.focusNext) }
        await rig.controller.handle(.confirm)
    }

    /// Waits for the write in flight to end.
    private static func settle(_ rig: MemoryPanelRig) async {
        await rig.controller.writeTask?.value
    }

    private static func send(_ action: TerminalSubAgentDetailAction.MemoryEntryAction, to rig: MemoryPanelRig) async {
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

// MARK: - A real graph

/// The panel over the real `MemoryService` of an isolated support directory,
/// as `Tester`, with every action granted: each helper opens a panel (a reopening
/// is a new panel over the same graph), presses its keys and checks what the
/// panel shows; the test checks what the service says.
@Suite
struct TerminalMemoryPanelWriteServiceTests {
    private typealias Controller = TerminalMemoryPanelController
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
