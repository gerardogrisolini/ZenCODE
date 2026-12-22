//
//  TerminalArtifactsWholeFileKeyTests.swift
//  ZenCODECoreTests
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

// MARK: - The keys and the help

@Suite
struct TerminalArtifactsWholeFileKeyTests {
    private typealias Reader = TerminalInteractiveLineReader

    private static let wholeFileMode = Reader.SubAgentDetailMode.artifactDetail(showsWholeFile: false)

    @Test("F, in either case, switches the view only in the detail of a file that can show its whole file")
    func theKeyActsOnlyInTheDetailOfAFileThatCanShowItsWholeFile() {
        for mode in [Self.wholeFileMode, .artifactDetail(showsWholeFile: true)] {
            #expect(Reader.subAgentDetailAction(for: .character("f"), mode: mode) == .toggleWholeFile)
            #expect(Reader.subAgentDetailAction(for: .character("F"), mode: mode) == .toggleWholeFile)
            #expect(
                Reader.panelKeyRoute(for: .character("f"), subAgentDetailMode: mode, isSharedChatReaderOpen: { false })
                    == .subAgentDetail(.toggleWholeFile)
            )
        }

        // The other modes swallow it, with the draft behind the panel untouched.
        for mode: Reader.SubAgentDetailMode in [.list, .detail, .memoryDetail([.archive]), .memoryDeleteConfirmation] {
            #expect(Reader.subAgentDetailAction(for: .character("f"), mode: mode) == nil, "\(mode)")
            #expect(Reader.subAgentDetailAction(for: .character("F"), mode: mode) == nil, "\(mode)")
        }
        #expect(
            Reader.panelKeyRoute(for: .character("f"), subAgentDetailMode: .detail, isSharedChatReaderOpen: { false })
                == .swallowedByDetailPanel
        )
        // The `/memory` list types it into its search instead.
        #expect(
            Reader.subAgentDetailAction(
                for: .character("f"),
                mode: .memoryList(isEditingSearch: false, isFiltered: false)
            ) == .memorySearch(.input("f"))
        )
    }

    @Test("The detail of a file that can show its whole file keeps the keys of the plain detail")
    func theDetailKeepsTheKeysOfThePlainDetail() {
        let mode = Self.wholeFileMode
        #expect(Reader.subAgentDetailAction(for: .up, mode: mode) == .scrollUp)
        #expect(Reader.subAgentDetailAction(for: .down, mode: mode) == .scrollDown)
        #expect(Reader.subAgentDetailAction(for: .pageUp, mode: mode) == .pageUp)
        #expect(Reader.subAgentDetailAction(for: .pageDown, mode: mode) == .pageDown)
        #expect(Reader.subAgentDetailAction(for: .home, mode: mode) == .top)
        #expect(Reader.subAgentDetailAction(for: .end, mode: mode) == .bottom)
        #expect(Reader.subAgentDetailAction(for: .cancel, mode: mode) == .close)
        // Enter and `q` belong to the list, and the detail swallows them.
        for key: Reader.Key in [.enter, .newline, .character("q"), .character("a"), .character("d")] {
            #expect(Reader.subAgentDetailAction(for: key, mode: mode) == nil, "\(key)")
            #expect(
                Reader.panelKeyRoute(for: key, subAgentDetailMode: mode, isSharedChatReaderOpen: { false })
                    == .swallowedByDetailPanel
            )
        }
        #expect(
            Reader.panelKeyRoute(for: .endOfInput, subAgentDetailMode: mode, isSharedChatReaderOpen: { false })
                == .editor
        )
    }

    @Test("The bottom border offers the view F switches to, and Esc goes back or closes")
    func theHelpOffersTheViewTheKeySwitchesTo() {
        func help(showsWholeFile: Bool, returnsToList: Bool) -> String? {
            TerminalChat.artifactsPanelModeOverride(
                for: .artifactDetail(showsWholeFile: showsWholeFile),
                detailReturnsToList: returnsToList
            )?.helpText
        }
        #expect(help(showsWholeFile: false, returnsToList: true)
            == "↑↓ PgUp PgDn Home End scroll · F whole file · Esc back")
        #expect(help(showsWholeFile: true, returnsToList: true)
            == "↑↓ PgUp PgDn Home End scroll · F changes · Esc back")
        #expect(help(showsWholeFile: false, returnsToList: false)
            == "↑↓ PgUp PgDn Home End scroll · F whole file · Esc close")
        #expect(help(showsWholeFile: true, returnsToList: false)
            == "↑↓ PgUp PgDn Home End scroll · F changes · Esc close")

        // The plain detail of a file without a whole-file view has no such key.
        #expect(TerminalChat.artifactsPanelModeOverride(for: .detail, detailReturnsToList: true)?.helpText
            == "↑↓ PgUp PgDn Home End scroll · Esc back")

        // The other panels have nothing to say of it.
        let mode = Self.wholeFileMode
        #expect(TerminalChat.subAgentPanelModeOverride(for: mode) == nil)
        #expect(TerminalChat.toolLogsPanelModeOverride(for: mode) == nil)
        #expect(TerminalMemoryPanelController.panelModeOverride(for: mode) == nil)
    }
}
