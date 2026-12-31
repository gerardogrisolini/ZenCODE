//
//  TerminalStatusBar+InputPanelRendering.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 28/05/26.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Dispatch
import Foundation
#if canImport(os)
import os
#endif
import ZenCODERuntime

extension TerminalStatusBar {
    func inputPanelRenderSequenceLocked(state: inout State) -> String {
        guard let inputPanelState = state.inputPanelState else {
            return ""
        }

        let reservedRows = reservedBottomRowsLocked(state: &state)
        let topRow = max(1, state.row - reservedRows + 1) + sharedChatReaderReservedRowsLocked(state: &state)
        let boxWidth = statusBoxWidthLocked(state: &state)
        let orange = TerminalStyle.Chrome.promptBorder
        let dim = TerminalStyle.Chrome.suggestion
        let reset = TerminalStyle.reset
        let horizontalRule = String(repeating: "─", count: max(0, boxWidth - 2))
        let contentWidth = statusBoxContentWidthLocked(state: &state)
        let inputRows = inputPanelDisplayRowsLocked(
            state: &state,
            text: inputPanelState.text,
            cursorIndex: inputPanelState.cursorIndex
        )
        let suggestionRows = inputPanelSuggestionRowsLocked(
            state: &state,
            lines: inputPanelState.suggestionLines,
            selectedIndex: inputPanelState.suggestionSelectedIndex
        )
        let modeLine = Self.padded(
            Self.inputPanelModeLineText(
                modeText: inputPanelState.modeText,
                helpText: inputPanelState.helpText,
                compactHelpText: inputPanelState.compactHelpText,
                sharedChatBadge: sharedChatReaderModeRowBadgeLocked(state: &state),
                prioritizesModeText: inputPanelState.prioritizesModeText,
                width: contentWidth
            ),
            width: contentWidth
        )

        let inputSequence = inputRows.enumerated().map { offset, inputRow in
            [
                "\u{1B}[\(topRow + offset + 1);1H",
                "\u{1B}[2K",
                orange,
                "│",
                reset,
                " ",
                inputRow,
                " ",
                orange,
                "│",
                reset
            ].joined()
        }.joined()
        let suggestionSequence = suggestionRows.enumerated().map { offset, suggestionRow in
            [
                "\u{1B}[\(topRow + inputRows.count + offset + 1);1H",
                "\u{1B}[2K",
                orange,
                "│",
                reset,
                " ",
                dim,
                suggestionRow,
                reset,
                " ",
                orange,
                "│",
                reset
            ].joined()
        }.joined()
        let modeRow = topRow + inputRows.count + suggestionRows.count + 1
        let parts = [
            "\u{1B}7",
            "\u{1B}[\(topRow);1H",
            "\u{1B}[2K",
            Self.inputPanelTopBorder(width: boxWidth, badges: state.composerBadges),
            inputSequence,
            suggestionSequence,
            "\u{1B}[\(modeRow);1H",
            "\u{1B}[2K",
            orange,
            "│",
            reset,
            " ",
            dim,
            modeLine,
            reset,
            " ",
            orange,
            "│",
            reset,
            "\u{1B}[\(modeRow + 1);1H",
            "\u{1B}[2K",
            orange,
            "├",
            horizontalRule,
            "┤",
            reset,
            "\u{1B}8"
        ]
        return parts.joined()
    }

    static func inputPanelModeLineText(
        modeText: String,
        helpText: String,
        compactHelpText: String?,
        sharedChatBadge: String? = nil,
        prioritizesModeText: Bool = false,
        width: Int
    ) -> String {
        // Normally chat leads because this badge is the last indicator when an
        // open reader cannot fit. During the picker the selected accent takes
        // priority: with zero suggestion rows the mode text is its only visible
        // location.
        let modeAndBadge: String
        if let sharedChatBadge {
            modeAndBadge = prioritizesModeText
                ? "\(modeText) · \(sharedChatBadge)"
                : "\(sharedChatBadge) · \(modeText)"
        } else {
            modeAndBadge = modeText
        }
        let fullText = "\(modeAndBadge) · \(helpText)"
        guard visibleCharacterCount(fullText) > width,
              let compactHelpText else {
            return fit(fullText, width: width)
        }
        return fit("\(modeAndBadge) · \(compactHelpText)", width: width)
    }

    /// The most the Chat badge counts: a larger number reads `99+`, as in the
    /// macOS toolbar. The Artifacts badge has no limit.
    static let composerChatBadgeLimit = 99

    /// The top border of the input panel, exactly `width` columns wide, with
    /// the unread counters of the shared chat and of the artifacts as badges
    /// at its right end.
    ///
    /// Without a count the border is the plain frame, as it always was. With
    /// counts it reads `╭──────── Chat 2 ─ Artifacts 4 ─╮`: each chip is
    /// ` Chat 2 ` with the label and the count the macOS toolbar shows, in
    /// bold foreground on the neutral terminal background, in the colour of
    /// what it counts — the shared-chat palette's title for Chat and a muted
    /// orange for Artifacts. A Chat count above ``composerChatBadgeLimit`` reads
    /// `99+`, while the Artifacts count has no limit. Zero hides its chip,
    /// and a border that would not fit loses the Artifacts chip first and then
    /// the Chat one. The frame keeps both corners, the rule before the first
    /// chip and the one before the right corner, and never abbreviates a label.
    static func inputPanelTopBorder(width: Int, badges: ComposerBadges) -> String {
        let boxWidth = max(2, width)
        let appearance = TerminalMarkdownPalette.detected.appearance
        var chips = [
            ComposerBadge(
                label: "Chat",
                unreadCount: badges.chatUnread,
                color: TerminalStyle.SharedChat.palette(for: appearance).title,
                countLimit: composerChatBadgeLimit
            ),
            ComposerBadge(
                label: "Artifacts",
                unreadCount: badges.artifactsUnread,
                color: TerminalStyle.Chrome.composerArtifactsBadge(for: appearance)
            )
        ].filter { $0.unreadCount > 0 }
        while !chips.isEmpty, !inputPanelTopBorderFits(width: boxWidth, badges: chips) {
            chips.removeLast()
        }
        return composedTopBorder(width: boxWidth, badges: chips)
    }

    /// The chip of a badge: ` Chat 2 `, or ` Chat 99+ ` past the badge's
    /// ``ComposerBadge/countLimit``; `nil` at zero, when the badge is hidden.
    /// The spaces are part of the chip.
    static func composerBadgeText(_ badge: ComposerBadge) -> String? {
        guard badge.unreadCount > 0 else { return nil }
        let count = if let limit = badge.countLimit, badge.unreadCount > limit {
            "\(limit)+"
        } else {
            "\(badge.unreadCount)"
        }
        return " \(badge.label) \(count) "
    }

    /// Whether a top border of `width` columns holds `badges` with a rule
    /// before the first chip, one between two chips, and one before the right
    /// corner.
    static func inputPanelTopBorderFits(width: Int, badges: [ComposerBadge]) -> Bool {
        guard !badges.isEmpty else { return width >= 2 }
        return width >= composedTopBorderWidth(badges: badges)
    }

    /// The narrowest top border that holds `badges`.
    static func composedTopBorderWidth(badges: [ComposerBadge]) -> Int {
        let chipsWidth = badges.compactMap(composerBadgeText).reduce(0) { width, chip in
            width + TerminalTextMetrics.displayWidth(chip)
        }
        // The two corners, the rule before the first chip, and one rule after
        // each chip (between two chips, and before the right corner).
        return 2 + 1 + chipsWidth + badges.count
    }

    /// `╭──── <chip> ─ <chip> ─╮`: the frame in the composer's colour with
    /// `badges` at its right end.
    static func composedTopBorder(width: Int, badges: [ComposerBadge]) -> String {
        let frame = TerminalStyle.Chrome.promptBorder
        let reset = TerminalStyle.reset
        let chips = badges.compactMap { badge in
            composerBadgeText(badge).map { (text: $0, color: badge.color) }
        }
        guard !chips.isEmpty else {
            return frame + "╭" + String(repeating: "─", count: max(0, width - 2)) + "╮" + reset
        }
        let chipsWidth = chips.reduce(0) { width, chip in
            width + TerminalTextMetrics.displayWidth(chip.text)
        }
        let leadingRule = width - 2 - chipsWidth - chips.count
        var border = frame + "╭" + String(repeating: "─", count: max(0, leadingRule))
        for (index, chip) in chips.enumerated() {
            if index > 0 {
                border += frame + "─"
            }
            border += reset
                + chip.color
                + TerminalStyle.Attribute.bold
                + chip.text
                + reset
                + frame
        }
        border += "─" + "╮" + reset
        return border
    }
}
