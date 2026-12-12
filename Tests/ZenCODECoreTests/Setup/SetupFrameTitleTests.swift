//
//  SetupFrameTitleTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Synchronization
import Testing
import ZenCODERuntime
@testable import ZenCODECore

/// The label the setup draws in the top border of its menus and prompts: the
/// border itself, the body title rule, and the scopes that set the label.
@Suite
struct SetupFrameTitleTests {
    private static let border = TerminalStyle.Chrome.border
    private static let reset = TerminalStyle.reset

    private static func plainBorder(columns: Int) -> String {
        border + "╭" + String(repeating: "─", count: columns - 2) + "╮" + reset
    }

    private static func plainBottomBorder(columns: Int) -> String {
        border + "╰" + String(repeating: "─", count: columns - 2) + "╯" + reset
    }

    private static let singleKeys = "↑/↓ move · Enter select · Esc/Q cancel"

    // MARK: Top border

    @Test(arguments: [6, 7, 20, 40, 120])
    func aTitledBorderIsExactlyAsWideAsTheFrame(columns: Int) {
        let line = TerminalPrimaryScreen.menuTopBorder(title: "Data", columns: columns)

        #expect(TerminalANSIText.visibleWidth(line) == columns)
        #expect(line.hasPrefix(Self.border + "╭─ "))
        #expect(line.hasSuffix("╮" + Self.reset))
    }

    @Test
    func theTitleIsFollowedByARuleUpToTheCorner() {
        let line = TerminalPrimaryScreen.menuTopBorder(title: "ZenCODE setup", columns: 40)

        #expect(line == Self.border + "╭─ ZenCODE setup " + String(repeating: "─", count: 22) + "╮" + Self.reset)
    }

    @Test
    func theTitleHasTheColourOfTheBorderAndNothingElse() {
        let line = TerminalPrimaryScreen.menuTopBorder(title: "ZenCODE setup", columns: 40)
        let text = line
            .replacingOccurrences(of: Self.border, with: "")
            .replacingOccurrences(of: Self.reset, with: "")

        // One colour at the start and one reset at the end: no bold, no other
        // colour around the title.
        #expect(!text.contains("\u{1B}"))
        #expect(line.hasPrefix(Self.border))
        #expect(line.hasSuffix(Self.reset))
    }

    @Test
    func aLongTitleIsCutToFitTheFrame() {
        let title = String(repeating: "Providers and models ", count: 6)
        let line = TerminalPrimaryScreen.menuTopBorder(title: title, columns: 30)

        #expect(TerminalANSIText.visibleWidth(line) == 30)
        #expect(line.contains("..."))
        #expect(!line.contains(title))
        // The label takes the room the corners and the spaces leave: no rule.
        #expect(line.hasSuffix(" ╮" + Self.reset))
    }

    @Test(arguments: [nil, "", "   ", "\n"] as [String?])
    func withoutATitleTheBorderIsThePlainOne(title: String?) {
        #expect(TerminalPrimaryScreen.menuTopBorder(title: title, columns: 40) == Self.plainBorder(columns: 40))
    }

    @Test(arguments: [2, 3, 4, 5])
    func aFrameTooNarrowForALabelKeepsThePlainBorder(columns: Int) {
        let line = TerminalPrimaryScreen.menuTopBorder(title: "Data management", columns: columns)

        #expect(line == Self.plainBorder(columns: columns))
        #expect(TerminalANSIText.visibleWidth(line) == columns)
    }

    @Test
    func theScreenDrawsTheFrameTitleInTheTopBorderInsteadOfInTheBody() {
        let framed = Self.render(title: "Data management", frameTitle: "Data management")
        let plain = Self.render(title: "Data management", frameTitle: nil)

        #expect(framed.contains(Self.border + "╭─ Data management ─"))
        // The title is in the border only, once.
        #expect(framed.components(separatedBy: "Data management").count == 2)
        #expect(plain.contains(Self.plainBorder(columns: 50)))
        #expect(!plain.contains("╭─ Data management"))
        #expect(plain.components(separatedBy: "Data management").count == 2)
    }

    @Test
    func theScreenDrawsTheKeyHelpOfAFramedMenuInTheBottomBorder() {
        let framed = Self.render(title: "Data management", frameTitle: "Data management")
        let plain = Self.render(title: "Data management", frameTitle: nil)

        #expect(framed.contains(TerminalPrimaryScreen.menuBottomBorder(keys: Self.singleKeys, columns: 50)))
        // The key help is in the bottom border only, once.
        #expect(framed.components(separatedBy: Self.singleKeys).count == 2)
        // Without a frame title it stays in the body, above a plain border.
        #expect(plain.contains(Self.plainBottomBorder(columns: 50)))
        #expect(plain.contains(Self.border + "│" + Self.reset + " " + Self.singleKeys))
        #expect(plain.components(separatedBy: Self.singleKeys).count == 2)
    }

    @Test
    func theFirstLineOfAFramedMenuIsBlank() throws {
        let framed = Self.drawnLines(Self.render(title: "Data management", frameTitle: "Data management"))
        let plain = Self.drawnLines(Self.render(title: "Data management", frameTitle: nil))
        let blank = Self.border + "│" + Self.reset + " " + String(repeating: " ", count: 46) + " " + Self.border + "│" + Self.reset

        let top = try #require(framed.firstIndex { $0.hasPrefix(Self.border + "╭─ Data management") })
        #expect(framed[top + 1].hasPrefix(blank))
        #expect(framed[top + 2].contains("Export backup"))
        let plainTop = try #require(plain.firstIndex { $0.hasPrefix(Self.plainBorder(columns: 50)) })
        #expect(plain[plainTop + 1].contains("Data management"))
    }

    /// What a standalone screen 50 columns wide writes for one menu.
    private static func render(title: String, frameTitle: String?) -> String {
        let chunks = Mutex<[String]>([])
        let screen = TerminalPrimaryScreen(reports: .shared, resizeGeneration: { 0 }) { text in
            chunks.withLock { $0.append(text) }
        }
        let id = screen.beginModal()
        screen.resizeStandalone(.init(rows: 24, columns: 50))
        screen.updateModal(id, value: .init(
            title: title,
            help: [],
            lines: [.init(text: "> Export backup", itemIndex: 0), .init(text: "  Import backup", itemIndex: 1)],
            focusedIndex: 0,
            frameTitle: frameTitle,
            keys: [singleKeys]
        ))
        return chunks.withLock { $0.joined() }
    }

    /// The lines `output` draws, in order: each follows an erase-line
    /// sequence, and the cursor move to the next line is left out.
    private static func drawnLines(_ output: String) -> [String] {
        output.components(separatedBy: "\u{1B}[2K").dropFirst().map {
            $0.replacingOccurrences(of: #"\x{1B}\[\d+;\d+H[\s\S]*$"#, with: "", options: .regularExpression)
        }
    }

    // MARK: Bottom border

    @Test(arguments: [6, 7, 20, 40, 120])
    func aBottomBorderWithKeysIsExactlyAsWideAsTheFrame(columns: Int) {
        let line = TerminalPrimaryScreen.menuBottomBorder(keys: Self.singleKeys, columns: columns)

        #expect(TerminalANSIText.visibleWidth(line) == columns)
        #expect(line.hasPrefix(Self.border + "╰"))
        #expect(line.hasSuffix(" ─╯" + Self.reset))
    }

    @Test
    func theKeysSitOnTheRightAfterARule() {
        let line = TerminalPrimaryScreen.menuBottomBorder(keys: Self.singleKeys, columns: 60)

        #expect(line == Self.border + "╰" + String(repeating: "─", count: 17) + " " + Self.singleKeys + " ─╯" + Self.reset)
        let text = line
            .replacingOccurrences(of: Self.border, with: "")
            .replacingOccurrences(of: Self.reset, with: "")
        #expect(!text.contains("\u{1B}"))
    }

    @Test
    func longKeysAreCutToFitTheFrame() {
        let keys = "↑/↓ move · Tab table · Space/X toggle · A all · N none · Enter confirm · Esc/Q cancel"
        let line = TerminalPrimaryScreen.menuBottomBorder(keys: keys, columns: 40)

        #expect(TerminalANSIText.visibleWidth(line) == 40)
        #expect(line.contains("..."))
        #expect(!line.contains(keys))
        #expect(line.hasPrefix(Self.border + "╰ "))
    }

    @Test(arguments: [nil, "", "   ", "\n"] as [String?])
    func withoutKeysTheBottomBorderIsThePlainOne(keys: String?) {
        #expect(TerminalPrimaryScreen.menuBottomBorder(keys: keys, columns: 40) == Self.plainBottomBorder(columns: 40))
    }

    @Test(arguments: [2, 3, 4, 5])
    func aFrameTooNarrowForKeysKeepsThePlainBottomBorder(columns: Int) {
        let line = TerminalPrimaryScreen.menuBottomBorder(keys: Self.singleKeys, columns: columns)

        #expect(line == Self.plainBottomBorder(columns: columns))
        #expect(TerminalANSIText.visibleWidth(line) == columns)
    }

    // MARK: Title line of the body

    @Test
    func withoutAFrameTitleTheBodyKeepsItsTitleAndSeparator() {
        #expect(
            TerminalPrimaryScreen.menuFixedLines(title: "Menu", help: ["keys"], frameTitle: nil)
                == ["Menu", "keys", ""]
        )
        #expect(
            TerminalPrimaryScreen.menuFixedLines(title: "", help: [], frameTitle: nil)
                == ["", ""]
        )
        #expect(
            TerminalPrimaryScreen.menuFixedLines(title: "Menu", help: ["keys"], frameTitle: "  ")
                == ["Menu", "keys", ""]
        )
        // The key help of a menu follows the help, as before.
        #expect(
            TerminalPrimaryScreen.menuFixedLines(title: "Menu", help: [], keys: ["keys"], frameTitle: nil)
                == ["Menu", "keys", ""]
        )
        #expect(
            TerminalPrimaryScreen.menuFixedLines(title: "Menu", help: ["note"], keys: ["keys"], frameTitle: " ")
                == ["Menu", "note", "keys", ""]
        )
    }

    @Test
    func aTitleEqualToTheFrameTitleIsNotRepeated() {
        #expect(
            TerminalPrimaryScreen.menuFixedLines(title: "Data management", help: [], keys: ["keys"], frameTitle: "Data management")
                == [""]
        )
        #expect(
            TerminalPrimaryScreen.menuFixedLines(title: " Data management ", help: ["note"], frameTitle: "Data management")
                == ["", "note", ""]
        )
    }

    @Test
    func aDifferentTitleStaysInTheBody() {
        #expect(
            TerminalPrimaryScreen.menuFixedLines(title: "Clean memory: graphs", help: [], keys: ["keys"], frameTitle: "Clean memory")
                == ["", "Clean memory: graphs", ""]
        )
        #expect(
            TerminalPrimaryScreen.menuFixedLines(title: "Role", help: [], frameTitle: "Agents")
                == ["", "Role", ""]
        )
    }

    @Test
    func aFramedBodyAlwaysOpensWithABlankLineAndLeavesTheKeysToTheBorder() {
        #expect(
            TerminalPrimaryScreen.menuFixedLines(title: "", help: [], keys: ["keys"], frameTitle: "Quick setup")
                == [""]
        )
        #expect(
            TerminalPrimaryScreen.menuFixedLines(title: "", help: ["note"], frameTitle: "Quick setup")
                == ["", "note", ""]
        )
        // Nothing else above the items: the blank line alone, no separator.
        #expect(
            TerminalPrimaryScreen.menuFixedLines(title: "", help: [], frameTitle: "Quick setup")
                == [""]
        )
        #expect(
            TerminalPrimaryScreen.menuFixedLines(title: "Quick setup", help: [], frameTitle: "Quick setup")
                == [""]
        )
    }

    // MARK: Scopes

    @Test
    func theFrameTitleIsScopedToItsBody() throws {
        #expect(TerminalMenuFrame.title == nil)

        ZenCODESetupRunner.inSetupFrame("Outer") {
            #expect(TerminalMenuFrame.title == "Outer")
            ZenCODESetupRunner.inSetupFrame("Inner") {
                #expect(TerminalMenuFrame.title == "Inner")
            }
            #expect(TerminalMenuFrame.title == "Outer")
        }
        #expect(TerminalMenuFrame.title == nil)
    }

    @Test
    func theAsynchronousScopeCarriesTheFrameTitleAcrossSuspensions() async {
        await ZenCODESetupRunner.inSetupFrame("Outer") {
            await Task.yield()
            #expect(TerminalMenuFrame.title == "Outer")
        }
        #expect(TerminalMenuFrame.title == nil)
    }

    @Test
    func theEntryOfAMenuSetsItsTitleAsFrameTitle() {
        let items = ZenCODESetupRunner.dataManagementMenuItems()
        let expected = items.first { $0.value == .importBackup }?.title
        var seen: String?

        ZenCODESetupRunner.inSetupFrame(for: ZenCODESetupRunner.DataManagementAction.importBackup, in: items) {
            seen = TerminalMenuFrame.title
        }

        #expect(expected != nil)
        #expect(seen == expected)
    }

    // MARK: Setup flows

    @Test
    func aSetupSectionIsConfiguredInsideItsOwnFrame() async throws {
        let sections: [SetupSection] = [.providersAndModels, .agents, .telegram, .dataManagement]
        for section in sections {
            var session = SetupSession(originalManifest: nil)
            var seen: String?
            var called = false

            try await ZenCODESetupRunner.runSetupSection(
                section,
                session: &session,
                write: { _ in },
                configure: { _, manifest, profiles in
                    called = true
                    seen = TerminalMenuFrame.title
                    return SetupSectionConfigurationResult(manifest: manifest, agentProfiles: profiles)
                }
            )

            #expect(called)
            #expect(seen == section.title)
        }
        #expect(TerminalMenuFrame.title == nil)
    }

    @Test
    func theStepsOfQuickSetupRunInsideTheQuickSetupFrame() async throws {
        var session = SetupSession(originalManifest: nil)
        var seen: String?

        let outcome = try await ZenCODESetupRunner.runQuickSetup(
            session: &session,
            write: { _ in },
            configureProviders: { _ in
                seen = TerminalMenuFrame.title
                throw ZenCODESetupError.cancelled
            }
        )

        #expect(outcome == .providersCancelled)
        #expect(seen == ZenCODESetupRunner.quickSetupTitle)
    }

    @Test
    func anActionOfDataManagementRunsInsideTheFrameOfItsEntry() async throws {
        let expected = ZenCODESetupRunner.dataManagementMenuItems()
            .first { $0.value == .importBackup }?.title
        var menuTitles: [String?] = []
        var importTitle: String?
        var pending: [ZenCODESetupRunner.DataManagementAction?] = [.importBackup, nil]

        // The injected import answers `false`, so nothing is replaced and no
        // file is touched.
        let outcome = try await ZenCODESetupRunner.inSetupFrame(SetupSection.dataManagement.title) {
            try await ZenCODESetupRunner.runDataManagementMenu(
                write: { _ in },
                promptAction: {
                    menuTitles.append(TerminalMenuFrame.title)
                    return pending.removeFirst()
                },
                importBackup: {
                    importTitle = TerminalMenuFrame.title
                    return false
                }
            )
        }

        #expect(outcome == .back)
        #expect(expected != nil)
        #expect(importTitle == expected)
        // The menu is shown again in its own scope, not in the one of the
        // action it ran.
        #expect(menuTitles == [SetupSection.dataManagement.title, SetupSection.dataManagement.title])
    }
}
