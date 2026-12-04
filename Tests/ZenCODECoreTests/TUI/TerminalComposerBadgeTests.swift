//
//  TerminalComposerBadgeTests.swift
//  ZenCODE
//
//  The badges of the composer's top border: the unread shared-chat messages
//  and the unread rows of `/artifacts`, as chips at the right end of the
//  frame, and their degradation on a narrow terminal.
//

import Foundation
import Testing
import ZenCODERuntime
@testable import ZenCODECore

@Suite("Terminal composer badges")
struct TerminalComposerBadgeTests {
    private func border(
        chat: Int,
        artifacts: Int,
        width: Int = 80,
        appearance: TerminalMarkdownPalette.Appearance = .dark
    ) -> String {
        TerminalStatusBar.inputPanelTopBorder(
            width: width,
            badges: TerminalStatusBar.ComposerBadges(
                chatUnread: chat,
                artifactsUnread: artifacts
            ),
            appearance: appearance
        )
    }

    /// The border without its ANSI sequences.
    private func plain(
        chat: Int,
        artifacts: Int,
        width: Int = 80,
        appearance: TerminalMarkdownPalette.Appearance = .dark
    ) -> String {
        TerminalANSIText.stripANSI(border(
            chat: chat,
            artifacts: artifacts,
            width: width,
            appearance: appearance
        ))
    }

    /// The border the tests expect without styles: `╭`, the leading rule, the
    /// chips separated by a rule, one rule before the corner, `╮`.
    private func plainFrame(width: Int, chips: [String]) -> String {
        guard !chips.isEmpty else {
            return "╭" + String(repeating: "─", count: width - 2) + "╮"
        }
        let chipsWidth = chips.reduce(0) { $0 + TerminalTextMetrics.displayWidth($1) }
        let leadingRule = width - 2 - chipsWidth - chips.count
        return "╭"
            + String(repeating: "─", count: leadingRule)
            + chips.joined(separator: "─")
            + "─╮"
    }

    @Test("without a badge the border is the frame it always was")
    func withoutBadgesTheBorderIsUnchanged() {
        let expected = TerminalStyle.Chrome.promptBorder
            + "╭" + String(repeating: "─", count: 78) + "╮"
            + TerminalStyle.reset
        #expect(border(chat: 0, artifacts: 0) == expected)
        #expect(plain(chat: 0, artifacts: 0) == plainFrame(width: 80, chips: []))
    }

    @Test("the Chat badge sits at the right end of the frame")
    func chatBadgeOnly() {
        #expect(plain(chat: 2, artifacts: 0) == plainFrame(width: 80, chips: [" Chat 2 "]))
    }

    @Test("the Artifacts badge comes alone when the chat has nothing unread")
    func artifactsBadgeOnly() {
        #expect(
            TerminalStatusBar.composerBadgeText(
                TerminalStatusBar.ComposerBadge(label: "Artifacts", unreadCount: 4, color: "")
            ) == " Artifacts 4 "
        )
        let stripped = plain(chat: 0, artifacts: 4)
        #expect(stripped == plainFrame(width: 80, chips: [" Artifacts 4 "]))
        #expect(!stripped.contains("Chat"))
    }

    @Test("with both counts Chat comes first, as in the app's toolbar")
    func bothBadgesKeepTheToolbarOrder() throws {
        let stripped = plain(chat: 1, artifacts: 3)
        #expect(
            stripped
                == plainFrame(width: 80, chips: [" Chat 1 ", " Artifacts 3 "])
        )
        let chat = try #require(stripped.range(of: " Chat 1 "))
        let artifacts = try #require(stripped.range(of: " Artifacts 3 "))
        #expect(chat.lowerBound < artifacts.lowerBound)
    }

    @Test("past 99 a badge reads 99+")
    func badgesAreCapped() {
        #expect(plain(chat: 99, artifacts: 0).contains(" Chat 99 "))
        #expect(plain(chat: 100, artifacts: 0).contains(" Chat 99+ "))
        #expect(plain(chat: 0, artifacts: 1000).contains(" Artifacts 99+ "))
        #expect(TerminalStatusBar.composerBadgeText(
            TerminalStatusBar.ComposerBadge(label: "Chat", unreadCount: 100, color: "")
        ) == " Chat 99+ ")
        #expect(TerminalStatusBar.composerBadgeText(
            TerminalStatusBar.ComposerBadge(label: "Chat", unreadCount: 0, color: "")
        ) == nil)
    }

    @Test("the visible width is the box's, with and without the styles", arguments: [20, 27, 40, 80, 120])
    func visibleWidthIsTheBoxWidth(width: Int) {
        for (chat, artifacts) in [(0, 0), (3, 0), (0, 7), (1, 1), (120, 240)] {
            let styled = border(chat: chat, artifacts: artifacts, width: width)
            #expect(TerminalTextMetrics.displayWidth(styled) == width)
            #expect(TerminalTextMetrics.displayWidth(TerminalANSIText.stripANSI(styled)) == width)
        }
    }

    @Test("a narrow border gives up Artifacts first, then Chat, and never breaks")
    func narrowBordersDegrade() {
        // The narrowest border that holds both chips:
        // 2 corners + 1 rule + the chip Chat (8) + 1 rule + the chip Artifacts
        // (13) + 1 rule.
        let narrowestWithBoth = 2 + 1 + 8 + 1 + 13 + 1
        #expect(narrowestWithBoth == 26)
        #expect(keepsBothChips(width: narrowestWithBoth))
        #expect(keepsBothChips(width: narrowestWithBoth - 1) == false)

        // Without room for both, Artifacts goes.
        let chatOnly = plain(chat: 1, artifacts: 1, width: narrowestWithBoth - 1)
        #expect(chatOnly == plainFrame(width: 25, chips: [" Chat 1 "]))
        #expect(!chatOnly.contains("Artifacts"))

        // The narrowest border with the Chat chip alone: 2 corners + 1 rule +
        // the chip + 1 rule.
        #expect(plain(chat: 1, artifacts: 1, width: 12) == "╭─ Chat 1 ─╮")
        // One column less: no chip at all, just the frame.
        #expect(plain(chat: 1, artifacts: 1, width: 11) == "╭─────────╮")
    }

    private func keepsBothChips(width: Int) -> Bool {
        let stripped = plain(chat: 1, artifacts: 1, width: width)
        return stripped.contains(" Chat 1 ") && stripped.contains(" Artifacts 1 ")
    }

    @Test("chips use muted foreground colors without a filled background")
    func chipsUseMutedForeground() {
        let reset = TerminalStyle.reset
        let bold = TerminalStyle.Attribute.bold
        for appearance in [TerminalMarkdownPalette.Appearance.dark, .light] {
            let styled = border(chat: 2, artifacts: 3, appearance: appearance)
            let chatColor = TerminalStyle.SharedChat.palette(for: appearance).title
            let artifactsColor = TerminalStyle.Chrome.composerArtifactsBadge(for: appearance)
            #expect(styled.contains(reset + chatColor + bold + " Chat 2 " + reset))
            #expect(styled.contains(reset + artifactsColor + bold + " Artifacts 3 " + reset))
            #expect(artifactsColor != TerminalStyle.Status.active)
            #expect(!styled.contains("\u{1B}[7m"))
        }
        #expect(
            TerminalStyle.SharedChat.palette(for: .dark).title
                != TerminalStyle.SharedChat.palette(for: .light).title
        )
    }

    @Test("the chips carry no emoji and no wide glyph")
    func chipsArePlainText() {
        let stripped = plain(chat: 12, artifacts: 34)
        let frameGlyphs = CharacterSet(charactersIn: "╭╮─")
        #expect(stripped.unicodeScalars.allSatisfy {
            $0.isASCII || frameGlyphs.contains($0)
        })
        // One column per character: no wide glyph inflates the measured width.
        #expect(TerminalTextMetrics.displayWidth(stripped) == stripped.count)
    }

    @Test("the setter keeps the counts, clamped at zero")
    func composerBadgeStateIsClamped() async {
        let bar = TerminalStatusBar(isEnabled: false) { _ in }
        await bar.setComposerBadges(chatUnread: 3, artifactsUnread: 1)
        #expect(await bar.state.composerBadges == .init(chatUnread: 3, artifactsUnread: 1))

        await bar.setComposerBadges(chatUnread: -2, artifactsUnread: -1)
        #expect(await bar.state.composerBadges == .init(chatUnread: 0, artifactsUnread: 0))
    }

    @Test("the setter draws nothing while the bar is not on screen")
    func composerBadgeSetterWritesNothingWithoutTheBar() async {
        let writes = WriteRecorder()
        let bar = TerminalStatusBar(isEnabled: false) { text in writes.append(text) }
        await bar.setComposerBadges(chatUnread: 5, artifactsUnread: 4)
        #expect(await bar.state.composerBadges == .init(chatUnread: 5, artifactsUnread: 4))
        #expect(writes.texts.isEmpty)
    }
}

/// The writes a `TerminalStatusBar` with an injected sink performed, so a test
/// can assert that a state update draws nothing.
private final class WriteRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    var texts: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func append(_ text: String) {
        lock.lock()
        defer { lock.unlock() }
        storage.append(text)
    }
}
