//
//  TerminalMemoryPanelControllerTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 14/12/26.
//
//  The memory panel: the list of the entries newest first, the detail of an
//  entry with its whole content and its metadata, archived entries, the
//  keyboard, the asynchronous and cancellable read, the viewport, and the read
//  of the workspace graph it is meant for. Every case draws into a recorder and
//  reads a throwaway graph, never a terminal or `~/.zencode`.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
@ChatSessionActor
struct TerminalMemoryPanelControllerTests {
    private typealias Controller = TerminalMemoryPanelController
    private typealias Fixtures = MemoryPanelFixtures

    private static func focusedIndex(_ controller: Controller) -> Int? {
        guard case let .choosing(_, focused) = controller.panel.mode else { return nil }
        return focused
    }

    /// The three entries of the list tests, the newest first.
    private static var threeEntries: [MemoryEntry] {
        [
            Fixtures.entry("Charlie note", day: 16),
            Fixtures.entry("Bravo note", day: 15),
            Fixtures.entry("Alpha note", day: 14),
        ]
    }

    // MARK: - Empty, failing and single reads

    @Test("An empty graph reports no entries while the panel still shows the loading row")
    func emptyReadReportsNoEntries() async {
        let rig = MemoryPanelRig()
        await rig.load([])

        #expect(rig.recorder.failures == [.noEntries])
        #expect(rig.recorder.modes.isEmpty)
        #expect(rig.recorder.closed.isEmpty)
        #expect(rig.controller.records.isEmpty)
        #expect(rig.recorder.text.contains(Controller.loadingRow))
        #expect(rig.recorder.frames.allSatisfy { $0.count == 14 })
    }

    @Test("A read that throws reports its description on one line, free of control characters")
    func failingReadIsReportedAsUnreadable() async {
        let rig = MemoryPanelRig()
        await rig.load { throw MemoryPanelReadError(errorDescription: "boom\n\u{1B}[31mred") }

        #expect(rig.recorder.failures == [.unreadable("boom ␛[31mred")])
        #expect(rig.recorder.modes.isEmpty)
        #expect(rig.controller.records.isEmpty)
    }

    @Test("A single entry opens directly in its detail, and Esc closes the panel")
    func singleEntryOpensInItsDetail() async {
        let rig = MemoryPanelRig()
        await rig.load([Fixtures.entry("Only note")])

        #expect(rig.recorder.modes == [false])
        #expect(!rig.controller.returnsToList)
        #expect(rig.controller.shownIndex == 0)
        #expect(rig.controller.panel.mode == .showing)
        #expect(rig.recorder.text.contains("Only note"))
        #expect(rig.recorder.text.contains("Entry 1 of 1"))
        #expect(rig.recorder.text.contains("Status: Active"))
        #expect(rig.recorder.bottomBorder.contains("Esc close"))

        let frames = rig.recorder.frames.count
        await rig.controller.handle(.confirm)
        await rig.controller.handle(.closeList)
        await rig.controller.handle(.focusNext)
        #expect(rig.recorder.closed.isEmpty)
        #expect(rig.recorder.frames.count == frames)

        await rig.controller.handle(.close)
        #expect(rig.recorder.closed == [.dismissed])
        #expect(rig.controller.isStopped)
        #expect(rig.recorder.modes == [false])
    }

    // MARK: - List and navigation

    @Test("The list keeps the order of the read and opens focused on the newest entry")
    func listOpensOnTheNewestEntry() async throws {
        let rig = MemoryPanelRig()
        await rig.load(Self.threeEntries)

        #expect(rig.recorder.modes == [true])
        #expect(rig.controller.returnsToList)
        #expect(rig.controller.shownIndex == nil)
        #expect(rig.controller.records.map(\.title) == ["Charlie note", "Bravo note", "Alpha note"])
        #expect(Self.focusedIndex(rig.controller) == 0)

        let rows = rig.recorder.text.split(separator: "\n").map(String.init)
        let focused = rows.first { $0.contains("▸") }
        #expect(focused?.contains("Charlie note") == true)
        #expect(rows.firstIndex { $0.contains("Charlie note") } ?? .max < rows.firstIndex { $0.contains("Bravo note") } ?? 0)
        // Each entry is a block: its summary, then its time and category below it.
        let bravo = try #require(rows.firstIndex { $0.contains("Bravo note") })
        #expect(rows[bravo + 1].contains("2026-11-15 10:00 · fact"))
        #expect(rig.recorder.bottomBorder.contains("Enter open"))
    }

    @Test("Enter opens the focused entry, Esc goes back to it, and Esc or q close the list")
    func enterEscAndTheFocusOfTheList() async {
        let rig = MemoryPanelRig()
        await rig.load(Self.threeEntries)

        // The focus stops at both ends: it never wraps, and nothing is drawn for it.
        let frames = rig.recorder.frames.count
        await rig.controller.handle(.focusPrevious)
        #expect(Self.focusedIndex(rig.controller) == 0)
        #expect(rig.recorder.frames.count == frames)
        await rig.controller.handle(.scrollDown)
        await rig.controller.handle(.focusNext)
        #expect(Self.focusedIndex(rig.controller) == 2)
        await rig.controller.handle(.focusNext)
        #expect(Self.focusedIndex(rig.controller) == 2)
        await rig.controller.handle(.focusPrevious)
        #expect(Self.focusedIndex(rig.controller) == 1)

        // Keys of the detail do nothing in the list.
        let listFrames = rig.recorder.frames.count
        await rig.controller.handle(.pageDown)
        await rig.controller.handle(.top)
        #expect(rig.recorder.frames.count == listFrames)

        await rig.controller.handle(.confirm)
        #expect(rig.controller.shownIndex == 1)
        #expect(rig.recorder.modes == [true, false])
        #expect(rig.recorder.text.contains("Bravo note"))
        #expect(rig.recorder.text.contains("Entry 2 of 3"))
        #expect(rig.recorder.bottomBorder.contains("Esc back"))

        // The `q` typed ahead of the switch reaches the detail and is ignored.
        await rig.controller.handle(.closeList)
        #expect(rig.recorder.closed.isEmpty)

        await rig.controller.handle(.close)
        #expect(rig.recorder.closed.isEmpty)
        #expect(rig.controller.shownIndex == nil)
        #expect(Self.focusedIndex(rig.controller) == 1)
        #expect(rig.recorder.modes == [true, false, true])
        #expect(rig.recorder.bottomBorder.contains("Esc close"))

        await rig.controller.handle(.close)
        #expect(rig.recorder.closed == [.dismissed])
    }

    @Test("q closes the list")
    func qClosesTheList() async {
        let rig = MemoryPanelRig()
        await rig.load(Self.threeEntries)

        await rig.controller.handle(.closeList)

        #expect(rig.recorder.closed == [.dismissed])
        #expect(rig.controller.isStopped)
    }

    // MARK: - Archived entries

    @Test("The list draws a dot and the summary, then the time, category and tags of each entry")
    func archivedEntriesAreFlaggedInTheList() {
        let records = [
            Controller.Record(Fixtures.entry("Alpha note", tags: ["tui", "memory"]), timeZone: Fixtures.utc),
            Controller.Record(Fixtures.entry("Bravo note", archived: true, category: .preference), timeZone: Fixtures.utc),
        ]

        let plain = Controller.choiceEntries(records, standardErrorIsTerminal: false)
        #expect(plain[0].title == "● Alpha note")
        #expect(plain[0].details == ["2026-11-14 10:00 · fact · tui, memory"])
        // Without colors the dot cannot tell the states apart: the label does.
        #expect(plain[1].title == "● Bravo note")
        #expect(plain[1].details == ["2026-11-14 10:00 · preference · \(MemoryEntry.archivedLabel)"])
    }

    @Test("The list shows the whole summary, which only the panel cuts at its width")
    func theListKeepsTheWholeSummary() async throws {
        let summary = "Summary: " + (1...30).map { "word\($0)" }.joined(separator: " ")
        let record = Controller.Record(Fixtures.entry(summary + "\nState: kept out of the list"), timeZone: Fixtures.utc)

        // The title of the detail stays the entry's short title.
        #expect(record.title.count == 80)
        #expect(record.title.hasSuffix("..."))
        let entry = try #require(Controller.choiceEntries([record], standardErrorIsTerminal: false).first)
        #expect(entry.title == "● " + String(summary.dropFirst("Summary: ".count)))
        #expect(record.summary.hasSuffix("word30"))

        // A wide panel draws far more of it than the 80 columns of the title.
        let rig = MemoryPanelRig(columns: 200)
        await rig.load([
            Fixtures.entry(summary, day: 15),
            Fixtures.entry("Short note"),
        ])
        #expect(rig.recorder.text.contains("word25 word26"))
        // A row wider than the panel ends with one ellipsis, not two.
        let cut = try #require(rig.recorder.text.split(separator: "\n").first { $0.contains("word25") })
        #expect(cut.contains("... │"))
        #expect(!cut.contains("…"))
    }

    @Test("On a terminal the dot is orange for an active entry and grey for an archived one, muted whole")
    func archivedEntriesAreMutedOnATerminal() {
        let records = [
            Controller.Record(Fixtures.entry("Alpha note"), timeZone: Fixtures.utc),
            Controller.Record(Fixtures.entry("Bravo note", archived: true), timeZone: Fixtures.utc),
        ]
        let reset = TerminalStyle.reset, muted = TerminalStyle.Text.muted
        let marker = Controller.entryMarker

        let entries = Controller.choiceEntries(records, standardErrorIsTerminal: true)

        #expect(entries[0].title == reset + TerminalStyle.Status.active + marker + reset + " Alpha note")
        #expect(entries[1].title == reset + muted + marker + reset + " " + muted + "Bravo note" + reset)
        #expect(entries.allSatisfy { !$0.title.contains(MemoryEntry.archivedLabel) })
        #expect(entries[0].details == [muted + "2026-11-14 10:00 · fact" + reset])
        #expect(entries[1].details == [muted + "2026-11-14 10:00 · fact" + reset])
    }

    @Test("The detail of an archived entry says so in its header and its metadata")
    func archivedEntriesAreFlaggedInTheirDetail() {
        let active = Controller.Record(Fixtures.entry("Alpha note"), timeZone: Fixtures.utc)
        let archived = Controller.Record(Fixtures.entry("Bravo note", archived: true), timeZone: Fixtures.utc)

        #expect(Controller.headerRows(active, position: 1, count: 3, width: 40, standardErrorIsTerminal: false)
            == ["Alpha note", "Entry 1 of 3"])
        #expect(Controller.headerRows(archived, position: 2, count: 3, width: 40, standardErrorIsTerminal: false)
            == ["Bravo note", "Entry 2 of 3 · Archived"])
        #expect(Controller.bodyRows(archived, width: 40, standardErrorIsTerminal: false).contains("Status: Archived"))
        #expect(Controller.bodyRows(active, width: 40, standardErrorIsTerminal: false).contains("Status: Active"))

        let styled = Controller.headerRows(archived, position: 2, count: 3, width: 40, standardErrorIsTerminal: true)
        #expect(styled.allSatisfy { $0.hasPrefix(TerminalStyle.Text.muted) })
    }

    // MARK: - Detail

    @Test("The detail shows the metadata above the whole multi-line content, wrapped and scrollable")
    func multilineContentIsWrappedAndScrollable() async throws {
        let content = """
        Summary: first line of the note

        State:
         - alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu nu xi omicron
         - second item
        Next: None currently
        """
        let entry = Fixtures.entry(
            content,
            category: .correction,
            tags: ["tui", "memory"],
            source: "tests",
            author: "Developer"
        )
        let rig = MemoryPanelRig(rows: 14, columns: 48)
        await rig.load([entry])

        let record = try #require(rig.controller.records.first)
        let rows = Controller.bodyRows(record, width: 44, standardErrorIsTerminal: false)
        #expect(rows.allSatisfy { TerminalANSIText.visibleWidth($0) <= 44 })
        #expect(rows.prefix(3) == [
            "ID: \(entry.id.uuidString)",
            "Status: Active",
            "Category: correction",
        ])
        #expect(rows.contains("Author: Developer"))
        #expect(rows.contains("Tags: tui, memory"))
        #expect(rows.contains("Source: tests"))
        #expect(rows.contains("Created: 2026-11-14 10:00 \(Fixtures.utc.identifier)"))
        #expect(rows.contains("Updated: 2026-11-14 11:00 \(Fixtures.utc.identifier)"))

        // The content follows one blank row; every line is kept, in order, and
        // the blank line of the content stays blank.
        let contentStart = try #require(rows.firstIndex(of: "")) + 1
        let contentRows = Array(rows[contentStart...])
        #expect(contentRows.first == "Summary: first line of the note")
        #expect(contentRows[1] == "")
        #expect(contentRows.joined() == record.content.replacingOccurrences(of: "\n", with: ""))
        #expect(contentRows.contains { $0.hasPrefix(" - alpha") })

        // The panel scrolls over all of it: the first rows, then the last.
        #expect(rig.controller.panel.bodyRows == rows)
        await rig.controller.handle(.bottom)
        #expect(rig.recorder.text.contains("Next: None currently"))
        #expect(rig.recorder.bottomBorder.contains("/\(rows.count)"))
        await rig.controller.handle(.top)
        #expect(rig.recorder.text.contains("ID: \(entry.id.uuidString)"))
        #expect(!rig.recorder.text.contains("Next: None currently"))
        await rig.controller.handle(.pageDown)
        await rig.controller.handle(.scrollUp)
        #expect(rig.controller.panel.scrollOffset > 0)
        #expect(!rig.controller.panel.isFollowing)
    }

    @Test("A blank content says so, and the metadata are still shown")
    func blankContentHasAPlaceholder() throws {
        let record = Controller.Record(Fixtures.entry("   \n  "), timeZone: Fixtures.utc)

        let rows = Controller.bodyRows(record, width: 40, standardErrorIsTerminal: false)

        #expect(rows.last == Controller.noContentRow)
        #expect(rows.contains("Status: Active"))
    }

    @Test("The embedding vector is never drawn, nor kept by the panel")
    func vectorsAreExcluded() async {
        let entry = Fixtures.entry(
            "Vector note",
            embedding: [0.123456, 0.654321, 0.111222],
            embeddingModel: "text-embedding-test"
        )
        let rig = MemoryPanelRig(rows: 40, columns: 100)
        await rig.load([entry])

        let everything = rig.recorder.frames.map { $0.joined(separator: "\n") }.joined(separator: "\n")
        for fragment in ["0.123456", "0.654321", "0.111222", "[0.1"] {
            #expect(!everything.contains(fragment))
        }
        #expect(rig.recorder.text.contains("Embedding model: text-embedding-test"))
        #expect(rig.recorder.text.contains("Vector note"))
    }

    @Test("Control characters of an entry never reach a row")
    func controlCharactersAreSanitized() throws {
        let entry = Fixtures.entry(
            "Title\u{1B}[2J\nbody \u{1B}]52;c;AAAA\u{07} \u{1B}[31mred\u{9B}1m bidi\u{202E}x\u{2028}y",
            category: .entity,
            tags: ["t\u{1B}[1", "line\nbreak"],
            source: "s\u{07}rc",
            author: "bad\u{1B}[2Jname"
        )
        let record = Controller.Record(entry, timeZone: Fixtures.utc)

        let rows = Controller.choiceEntries([record], standardErrorIsTerminal: false).flatMap { [$0.title] + $0.details }
            + Controller.headerRows(record, position: 1, count: 1, width: 30, standardErrorIsTerminal: false)
            + Controller.bodyRows(record, width: 30, standardErrorIsTerminal: false)

        #expect(rows.allSatisfy(Fixtures.isSafe))
        let text = rows.joined(separator: "\n")
        #expect(text.contains("␛"))
        // The replacements are inert text, so a row may wrap inside one of them:
        // they are checked on the content, which the rows only wrap.
        #expect(record.content.contains("<C1-9B>"))
        #expect(record.content.contains("<U+202E>"))
        #expect(record.content.contains("<LS>"))
        #expect(record.content.contains("␛]52;c;AAAA␇"))
        #expect(record.fields.contains(.init(label: "Author", value: "bad␛[2Jname")))
        #expect(record.fields.contains(.init(label: "Tags", value: "t␛[1, line break")))
        #expect(record.fields.contains(.init(label: "Source", value: "s␇rc")))
    }

    @Test("A very long entry keeps its whole content past the limit of the chat sanitizer")
    func longContentKeepsItsSuffix() throws {
        let limit = AgentSharedChat.maximumMessageLength

        // The control character after the limit is sanitized, and nothing is cut.
        let head = String(repeating: "x", count: limit * 2)
        let long = Controller.Record(Fixtures.entry(head + "\u{1B}[31mFINAL-SUFFIX"), timeZone: Fixtures.utc)
        #expect(long.content == head + "␛[31mFINAL-SUFFIX")
        #expect(!long.content.contains("…"))

        // A control character right after a block boundary is sanitized too.
        let edge = String(repeating: "y", count: limit) + "\u{1B}tail"
        #expect(Controller.safeText(edge) == String(repeating: "y", count: limit) + "␛tail")

        // Four-byte scalars fill the byte limit of a block exactly.
        let wide = String(repeating: "🧠", count: limit + 1_000) + "END"
        let wideRecord = Controller.Record(Fixtures.entry(wide), timeZone: Fixtures.utc)
        #expect(wideRecord.content == wide)
        #expect(wideRecord.content.unicodeScalars.count == limit + 1_000 + 3)

        // Nothing of it is lost once it is wrapped to the panel.
        let rows = Controller.bodyRows(long, width: 40, standardErrorIsTerminal: false)
        #expect(rows.allSatisfy { TerminalANSIText.visibleWidth($0) <= 40 })
        let contentStart = try #require(rows.firstIndex(of: "")) + 1
        #expect(rows[contentStart...].joined() == long.content)
    }

    @Test("A text sanitized in one block is the one the chat sanitizer gives")
    func safeTextMatchesTheChatSanitizerBelowItsLimit() {
        let text = "a\tb\u{1B}[0m\r\nc\u{7F}\u{85}d\u{200B}e"

        #expect(Controller.safeText(text) == SharedChatMentionParser.terminalSafeText(text))
        #expect(Controller.safeLine("  a \n\t b  ") == "a b")
        #expect(Controller.safeText("") == "")
    }

    // MARK: - Loading, keyboard and stop

    @Test("While loading only Esc and q act, and they cancel the read", arguments: [
        TerminalSubAgentDetailAction.close,
        TerminalSubAgentDetailAction.closeList,
    ])
    func loadingActsOnlyOnTheCloseKeys(closing action: TerminalSubAgentDetailAction) async {
        let rig = MemoryPanelRig()
        let probe = MemoryPanelCancellationProbe()
        let second = MemoryPanelCancellationProbe()
        rig.controller.load(probe.read)
        rig.controller.load(second.read)

        #expect(rig.controller.isLoading)
        #expect(rig.recorder.text.contains(Controller.loadingRow))
        #expect(rig.recorder.bottomBorder.contains("Esc close"))
        let frames = rig.recorder.frames.count
        for ignored in [
            TerminalSubAgentDetailAction.focusNext, .focusPrevious, .confirm,
            .scrollDown, .scrollUp, .pageDown, .pageUp, .top, .bottom,
        ] {
            await rig.controller.handle(ignored)
        }
        #expect(rig.recorder.frames.count == frames)
        #expect(rig.recorder.closed.isEmpty)

        await rig.controller.handle(action)

        #expect(rig.recorder.closed == [.dismissed])
        #expect(rig.controller.isStopped)
        #expect(await memoryPanelEventually { probe.wasCancelled })
        #expect(!second.hasStarted)
        #expect(rig.hub.cancellationCount == 1)
    }

    @Test("After stop the controller calls nothing, not even for a read still in flight")
    func stopDropsTheResultOfARunningRead() async {
        let rig = MemoryPanelRig()
        let gate = MemoryPanelGate()
        rig.controller.load {
            await gate.wait()
            return [Fixtures.entry("Late note"), Fixtures.entry("Later note")]
        }
        let task = rig.controller.loadTask
        #expect(await memoryPanelEventually { gate.hasStarted })

        rig.controller.stop()
        rig.controller.stop()
        #expect(rig.hub.cancellationCount == 1)
        let frames = rig.recorder.frames.count
        gate.open()
        await task?.value

        #expect(rig.recorder.frames.count == frames)
        #expect(rig.recorder.modes.isEmpty)
        #expect(rig.recorder.failures.isEmpty)
        #expect(rig.recorder.closed.isEmpty)
        #expect(rig.controller.records.isEmpty)
        #expect(!rig.controller.isLoading)

        await rig.controller.handle(.close)
        rig.controller.open([Fixtures.entry("Another note")])
        rig.controller.load { [Fixtures.entry("Another note")] }
        rig.controller.redraw()
        await rig.controller.close(reason: .sessionEnded)
        #expect(rig.recorder.frames.count == frames)
        #expect(rig.recorder.closed.isEmpty)
        #expect(rig.controller.loadTask == nil)
        #expect(rig.controller.records.isEmpty)
    }

    @Test("A read of the entries is applied once, and a second load while one runs is ignored")
    func aSecondLoadIsIgnoredWhileOneRuns() async {
        let rig = MemoryPanelRig()
        let gate = MemoryPanelGate()
        let second = MemoryPanelCancellationProbe()
        rig.controller.load {
            await gate.wait()
            return [Fixtures.entry("First note")]
        }
        let task = rig.controller.loadTask
        rig.controller.load(second.read)
        gate.open()
        await task?.value

        #expect(rig.recorder.modes == [false])
        #expect(rig.controller.records.map(\.title) == ["First note"])
        #expect(!second.hasStarted)
    }

    // MARK: - Viewport

    @Test("A resize signal draws the panel again for the new viewport, and the width renders the detail again")
    func resizeRedrawsThePanel() async {
        let rig = MemoryPanelRig()
        await rig.load([Fixtures.entry("Resizable note")])
        #expect(rig.controller.detailRenderCount == 1)

        rig.controller.redraw()
        rig.controller.redraw()
        #expect(rig.controller.detailRenderCount == 1)

        rig.recorder.viewport = (rows: 20, columns: 80)
        rig.hub.fire()
        #expect(await memoryPanelEventually {
            rig.recorder.lastFrame.count == 20
                && rig.recorder.lastFrame.allSatisfy { TerminalANSIText.visibleWidth($0) == 80 }
        })
        #expect(rig.controller.detailRenderCount == 2)

        // The panel closes itself once the screen fell back to append-only output.
        rig.recorder.isCancelled = true
        rig.hub.fire()
        #expect(await memoryPanelEventually { rig.recorder.closed == [.layoutUnavailable] })
        #expect(rig.controller.isStopped)
        #expect(rig.hub.cancellationCount == 1)
    }

    @Test("The poll notices a new viewport without any resize signal")
    func pollRedrawsThePanel() async {
        let rig = MemoryPanelRig(pollInterval: .milliseconds(5))
        await rig.load(Self.threeEntries)

        rig.recorder.viewport = (rows: 18, columns: 70)

        #expect(await memoryPanelEventually {
            rig.recorder.lastFrame.count == 18
                && rig.recorder.lastFrame.allSatisfy { TerminalANSIText.visibleWidth($0) == 70 }
        })
        rig.controller.stop()
    }

    @Test("The bottom border carries the unread shared-chat badge")
    func borderCarriesTheUnreadBadge() async {
        let rig = MemoryPanelRig(columns: 100)
        await rig.load(Self.threeEntries)
        #expect(!rig.recorder.bottomBorder.contains("Chat:"))

        rig.recorder.unreadCount = 2
        rig.controller.redraw()

        #expect(rig.recorder.bottomBorder.contains("Chat: 2 new"))
        #expect(rig.recorder.bottomBorder.contains("Esc close"))
    }

    // MARK: - Help

    @Test("The help is static and the same as the other panels' lists and details")
    func helpIsStaticAndReusable() {
        #expect(Controller.modeText == "Memory")
        #expect(Controller.panelModeOverride(for: .closed) == nil)
        #expect(Controller.panelModeOverride(for: .list)?.helpText == "↑↓ choose · Enter open · Esc close")
        #expect(Controller.panelModeOverride(for: .detail)?.helpText == "↑↓ PgUp PgDn Home End scroll · Esc close")
        #expect(
            Controller.panelModeOverride(for: .detail, detailReturnsToList: true)?.helpText
                == "↑↓ PgUp PgDn Home End scroll · Esc back"
        )
        #expect(Controller.loadingHelpText == "Esc close")
        for mode in [TerminalInteractiveLineReader.SubAgentDetailMode.list, .detail] {
            for returns in [false, true] {
                #expect(
                    Controller.panelModeOverride(for: mode, detailReturnsToList: returns)?.helpText
                        == TerminalChat.toolLogsPanelModeOverride(for: mode, detailReturnsToList: returns)?.helpText
                )
            }
        }
    }

    // MARK: - The read of the workspace

    @Test("The read loads the workspace graph of the author with its archived entries, and nothing else")
    nonisolated func memoryReadLoadsTheWorkspaceOfTheAuthor() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        let url = workspace.workspaceURL.standardizedFileURL

        try await workspace.withIsolatedSupport {
            let service = MemoryService()
            let target = MemoryGraphTarget.workspace(url)
            let first = try await service.writeEntry(
                content: "Summary: first note of the author", target: target, author: "Tester"
            )
            let second = try await service.writeEntry(
                content: "Summary: second note, archived later", target: target, author: "Tester"
            )
            try await service.setArchived(true, id: second.id.uuidString, target: target, author: "Tester")
            try await service.writeEntry(
                content: "Summary: a note of another author", target: target, author: "Other"
            )

            let read = TerminalMemoryPanelController.memoryRead(service: service, workspace: url, author: "Tester")
            let entries = try await read()
            #expect(Set(entries.map(\.id)) == [first.id, second.id])
            #expect(entries.first { $0.id == second.id }?.isArchived == true)
            #expect(entries.first { $0.id == first.id }?.isArchived == false)

            // Another author sees none of them.
            let otherAuthor = TerminalMemoryPanelController.memoryRead(
                service: service, workspace: url, author: "Nobody"
            )
            #expect(try await otherAuthor().isEmpty)

            // The panel takes the read as it is.
            let opened = await Self.openPanel(reading: read)
            #expect(opened.count == 2)
            #expect(opened.archivedCount == 1)
            #expect(opened.modes == [true])
            #expect(opened.showsArchivedIndicator)
        }
    }

    /// What a panel shows after it loaded `read`.
    private static func openPanel(
        reading read: @escaping @Sendable () async throws -> [MemoryEntry]
    ) async -> (count: Int, archivedCount: Int, modes: [Bool], showsArchivedIndicator: Bool) {
        let rig = MemoryPanelRig(columns: 100)
        await rig.load(read)
        defer { rig.controller.stop() }
        return (
            rig.controller.records.count,
            rig.controller.records.filter(\.isArchived).count,
            rig.recorder.modes,
            rig.recorder.text.contains(MemoryEntry.archivedLabel)
        )
    }
}
