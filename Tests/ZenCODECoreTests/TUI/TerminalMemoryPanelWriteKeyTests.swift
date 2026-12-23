//
//  TerminalMemoryPanelWriteKeyTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 14/12/26.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

// MARK: - The keys and the grant

@Suite
struct TerminalMemoryPanelWriteKeyTests {
    private typealias Reader = TerminalInteractiveLineReader
    typealias Controller = TerminalMemoryPanelController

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
