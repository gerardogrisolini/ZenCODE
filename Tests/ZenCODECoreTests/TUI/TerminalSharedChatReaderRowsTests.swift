//
//  TerminalSharedChatReaderRowsTests.swift
//  ZenCODE
//
//  The rows the shared-chat reader claims in the bottom layout: none while it
//  is closed — no compact dock any more — its header, body and footer while it
//  is open, and the mode-row fallback at the minimum heights.
//

import Foundation
import Testing
@testable import ZenCODECore
import ZenCODERuntime

@Suite("Terminal shared-chat reader rows")
struct TerminalSharedChatReaderRowsTests {
    @Test("a closed reader claims no row, whatever it retains")
    func closedReaderClaimsNoRow() {
        #expect(
            TerminalStatusBar.sharedChatReaderReservedRows(
                isOpen: false,
                availableRows: 20,
                dockRowCount: 6
            ) == 0
        )
        #expect(
            TerminalStatusBar.sharedChatReaderReservedRows(
                isOpen: false,
                availableRows: 0,
                dockRowCount: 6
            ) == 0
        )
    }

    @Test("a closed reader leaves no fallback in the mode row")
    func closedReaderHasNoModeRowBadge() {
        #expect(
            TerminalStatusBar.sharedChatReaderModeRowBadge(
                reservedRows: 0,
                isOpen: false,
                messageCount: 4
            ) == nil
        )
    }

    @Test("an open reader keeps header, body and footer")
    func openReaderRowsAreUnchanged() {
        // Header and footer around the body of the selected message.
        #expect(
            TerminalStatusBar.sharedChatReaderReservedRows(
                isOpen: true,
                availableRows: 20,
                dockRowCount: 5
            ) == 7
        )
        // At most eight rows.
        #expect(
            TerminalStatusBar.sharedChatReaderReservedRows(
                isOpen: true,
                availableRows: 40,
                dockRowCount: 20
            ) == 8
        )
        // The budget wins over the body.
        #expect(
            TerminalStatusBar.sharedChatReaderReservedRows(
                isOpen: true,
                availableRows: 4,
                dockRowCount: 9
            ) == 4
        )
        // No room for the frame: the header alone.
        #expect(
            TerminalStatusBar.sharedChatReaderReservedRows(
                isOpen: true,
                availableRows: 2,
                dockRowCount: 5
            ) == 1
        )
        // The minimum heights: the mode row carries the open state instead.
        #expect(
            TerminalStatusBar.sharedChatReaderReservedRows(
                isOpen: true,
                availableRows: 0,
                dockRowCount: 5
            ) == 0
        )
    }

    @Test("the mode row carries an open reader that cannot be given a row")
    func modeRowFallbackIsTheOpenState() {
        #expect(
            TerminalStatusBar.sharedChatReaderModeRowBadge(
                reservedRows: 0,
                isOpen: true,
                messageCount: 3
            ) == "Chat · Ctrl+Y close"
        )
        #expect(
            TerminalStatusBar.sharedChatReaderModeRowBadge(
                reservedRows: 0,
                isOpen: true,
                messageCount: 0
            ) == "Chat: 0 messages · Ctrl+Y close"
        )
        // An open reader with its own rows has nothing in the mode row.
        #expect(
            TerminalStatusBar.sharedChatReaderModeRowBadge(
                reservedRows: 4,
                isOpen: true,
                messageCount: 3
            ) == nil
        )
    }

    @Test("the reader header keeps the position without the unread count")
    func readerHeaderOmitsUnreadCount() {
        var dock = TerminalSharedChatReaderDock()
        #expect(TerminalStatusBar.sharedChatReaderHeaderText(dock) == "Chat · 0 messages")
        dock.entries = [
            TerminalSharedChatReaderEntry(id: UUID(), route: "one", text: "first"),
            TerminalSharedChatReaderEntry(id: UUID(), route: "two", text: "second"),
            TerminalSharedChatReaderEntry(id: UUID(), route: "three", text: "third")
        ]
        dock.selectedIndex = 1
        dock.unreadCount = 2
        #expect(TerminalStatusBar.sharedChatReaderHeaderText(dock) == "Chat · 2/3")
        dock.unreadCount = 0
        #expect(TerminalStatusBar.sharedChatReaderHeaderText(dock) == "Chat · 2/3")
    }

    @Test("the reader's key hints take the border colour, not the body's")
    func footerHintsUseTheBorderColour() {
        let hints = "↑/↓ scroll · ←/→ message · Home/End first/last"
        let boxWidth = 80
        let rule = String(repeating: "─", count: boxWidth - TerminalTextMetrics.displayWidth(hints) - 5)
        for appearance in [TerminalMarkdownPalette.Appearance.dark, .light] {
            let palette = TerminalStyle.SharedChat.palette(for: appearance)
            let footer = TerminalStatusBar.sharedChatReaderFooterLine(boxWidth: boxWidth, palette: palette)
            #expect(footer == "\(palette.border)╰─ \(hints) \(rule)╯\(TerminalStyle.reset)")
            #expect(!footer.contains(palette.body))
        }
    }

    @Test("the reader's frame and key hints take the title's colour, without its bold")
    func frameUsesTheTitleColour() {
        for appearance in [TerminalMarkdownPalette.Appearance.dark, .light] {
            let palette = TerminalStyle.SharedChat.palette(for: appearance)
            #expect(palette.title.hasPrefix("\u{1B}[1;"))
            #expect(palette.border == palette.title.replacingOccurrences(of: "\u{1B}[1;", with: "\u{1B}[22;"))
        }
    }

    @Test("the dock exists only while the reader is open")
    func theDockExistsOnlyWhileOpen() async {
        let bar = TerminalStatusBar(isEnabled: false) { _ in }
        #expect(await bar.state.sharedChatReaderDock == nil)

        await bar.setSharedChatReader(entries: [], unreadCount: 0)
        #expect(await bar.state.sharedChatReaderDock != nil)

        await bar.removeSharedChatReader()
        #expect(await bar.state.sharedChatReaderDock == nil)
    }

    @Test("an open empty reader stays open with its header")
    func anEmptyOpenReaderStays() async {
        let bar = TerminalStatusBar(isEnabled: false) { _ in }
        await bar.setSharedChatReader(entries: [], unreadCount: 0)
        #expect(await bar.state.sharedChatReaderDock?.entries.isEmpty == true)
    }

    @Test("removing the reader is owned by the observation that installed it")
    func removalIsOwnedByTheObservation() async {
        let bar = TerminalStatusBar(isEnabled: false) { _ in }
        let observation = UUID()
        await bar.setSharedChatReader(entries: [], unreadCount: 0, observationID: observation)
        await bar.removeSharedChatReader(ownedBy: UUID())
        #expect(await bar.state.sharedChatReaderDock != nil)
        await bar.removeSharedChatReader(ownedBy: observation)
        #expect(await bar.state.sharedChatReaderDock == nil)
    }

    @Test("the FIFO reconciliation closes the reader of its own observation")
    func theFIFOReconciliationClosesTheReader() async {
        let bar = TerminalStatusBar(isEnabled: false) { _ in }
        let observation = UUID()
        await bar.setSharedChatReader(entries: [], unreadCount: 0, observationID: observation)
        // A stale notification of another observation leaves it open.
        await bar.closeSharedChatReader(ownedBy: UUID())
        #expect(await bar.state.sharedChatReaderDock != nil)
        await bar.closeSharedChatReader(ownedBy: observation)
        #expect(await bar.state.sharedChatReaderDock == nil)
    }
}
