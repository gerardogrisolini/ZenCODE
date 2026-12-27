//
//  XTermPalette.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/12/26.
//

/// The colors of the product by role, as xterm-256 indices, in a dark and a
/// light theme.
///
/// The terminal UI (`TerminalStyle`) builds its SGR sequences from this table
/// and the macOS app (`ZenPalette`) its SwiftUI colors, so a role has one
/// index for both front-ends. A role exists for every color the terminal UI
/// defines on its own; the ones it derives from another (the active status is
/// the accent, a file path the primary text, ...) are not repeated here.
///
/// Attributes such as bold or dim are not part of a color and stay with the
/// front-end that draws them. The terminal UI varies only the shared chat, the
/// composer badge and the Markdown and code colors with the background; every
/// other role has the same index in both themes, and a front-end that needs
/// more adapts them on top of ``light``.
public struct XTermPalette: Equatable, Sendable {
    // MARK: - Text

    public internal(set) var textPrimary: XTermColor = .indexed(15)
    public internal(set) var textSecondary: XTermColor = .indexed(253)
    public internal(set) var textMuted: XTermColor = .indexed(8)
    public internal(set) var textSubtle: XTermColor = .indexed(250)
    public internal(set) var systemMessage: XTermColor = .indexed(110)
    public internal(set) var operationalMessage: XTermColor = .indexed(75)
    public internal(set) var failureMessage: XTermColor = .indexed(203)

    // MARK: - Accent

    public internal(set) var accent: XTermColor = .indexed(208)
    public internal(set) var accentCount: XTermColor = .indexed(81)

    // MARK: - Status

    public internal(set) var statusQueued: XTermColor = .indexed(3)
    public internal(set) var statusSuccess: XTermColor = .indexed(2)
    public internal(set) var statusFailure: XTermColor = .indexed(1)
    /// The dot of a tool-log record that completed: a desaturated green that
    /// reads on a dark and on a light background.
    package internal(set) var toolLogSucceeded: XTermColor = .indexed(65)
    /// The dot of a tool-log record that ended any other way.
    package internal(set) var toolLogFailed: XTermColor = .indexed(131)

    // MARK: - File changes

    public internal(set) var fileMetadata: XTermColor = .indexed(244)
    public internal(set) var fileAddition: XTermColor = .indexed(114)
    public internal(set) var fileDeletion: XTermColor = .indexed(203)

    // MARK: - Surfaces

    /// The fill of the prompt and of the tool code blocks.
    public internal(set) var surface: XTermColor = .indexed(236)

    // MARK: - Tool

    public internal(set) var toolLabel: XTermColor = .indexed(173)
    public internal(set) var toolValue: XTermColor = .indexed(215)

    // MARK: - Shared chat

    /// A desaturated slate blue, quieter than the orange chrome.
    public internal(set) var chatBorder: XTermColor = .indexed(66)
    public internal(set) var chatTitle: XTermColor = .indexed(66)
    public internal(set) var chatBody: XTermColor = .indexed(253)

    // MARK: - Chrome

    /// A darker orange than the accent, with the same brightness in every terminal.
    public internal(set) var startupLogo: XTermColor = .indexed(130)
    /// A quieter orange than the accent, with contrast on both backgrounds.
    package internal(set) var composerArtifactsBadge: XTermColor = .indexed(137)

    // MARK: - Permission

    public internal(set) var permissionBorder: XTermColor = .indexed(81)
    public internal(set) var permissionChoice: XTermColor = .indexed(81)
    public internal(set) var permissionMetadata: XTermColor = .indexed(244)

    // MARK: - Thinking

    public internal(set) var thinking: XTermColor = .indexed(8)
    /// The headings, links, table headers, and code accents of a reasoning
    /// block: their blue, desaturated to stay quiet beside ``thinking``.
    public internal(set) var thinkingAccent: XTermColor = .indexed(109)
    /// The inline code of a reasoning block, desaturated in the same way.
    public internal(set) var thinkingCode: XTermColor = .indexed(144)

    // MARK: - Markdown

    public internal(set) var markdownBullet: XTermColor = .indexed(244)
    public internal(set) var markdownLink: XTermColor = .indexed(75)
    public internal(set) var markdownQuoteBar: XTermColor = .indexed(108)
    public internal(set) var markdownTableBorder: XTermColor = .indexed(240)
    public internal(set) var markdownTableHeader: XTermColor = .indexed(81)
    public internal(set) var inlineCodeForeground: XTermColor = .indexed(180)
    public internal(set) var inlineCodeBackground: XTermColor = .indexed(236)
    public internal(set) var codeForeground: XTermColor = .indexed(252)
    public internal(set) var codeBackground: XTermColor = .indexed(236)
    public internal(set) var codeHeaderForeground: XTermColor = .indexed(117)
    public internal(set) var codeHeaderBackground: XTermColor = .indexed(238)
    /// Heading colors for levels 1 through 6.
    public internal(set) var headings: [XTermColor] = [81, 75, 111, 111, 110, 109].map { .indexed($0) }
    public internal(set) var syntaxKeyword: XTermColor = .indexed(141)
    public internal(set) var syntaxType: XTermColor = .indexed(81)
    public internal(set) var syntaxString: XTermColor = .indexed(114)
    public internal(set) var syntaxComment: XTermColor = .indexed(244)
    public internal(set) var syntaxNumber: XTermColor = .indexed(215)
    public internal(set) var syntaxAttribute: XTermColor = .indexed(214)
    public internal(set) var syntaxFunction: XTermColor = .indexed(117)
    public internal(set) var syntaxProperty: XTermColor = .indexed(109)
    public internal(set) var diffAddition: XTermColor = .indexed(114)
    public internal(set) var diffRemoval: XTermColor = .indexed(210)
    public internal(set) var diffAdditionBackground: XTermColor = .rgb(red: 30, green: 48, blue: 36)
    public internal(set) var diffRemovalBackground: XTermColor = .rgb(red: 55, green: 32, blue: 35)
    public internal(set) var diffHunk: XTermColor = .indexed(81)
    public internal(set) var diffHeader: XTermColor = .indexed(180)

    /// The property defaults are the dark theme.
    init() {}

    // MARK: - Themes

    /// The dark theme.
    public static let dark = XTermPalette()

    /// The light theme: the dark theme with the shared chat, the composer
    /// badge and the Markdown and code colors that read on a light background.
    public static let light: XTermPalette = {
        var palette = XTermPalette.dark

        palette.chatBorder = .indexed(59)
        palette.chatTitle = .indexed(59)
        palette.chatBody = .indexed(235)
        palette.composerArtifactsBadge = .indexed(94)

        palette.inlineCodeForeground = .indexed(94)
        palette.inlineCodeBackground = .indexed(254)
        palette.codeForeground = .indexed(235)
        palette.codeBackground = .indexed(254)
        palette.codeHeaderForeground = .indexed(25)
        palette.codeHeaderBackground = .indexed(252)
        palette.headings = [25, 31, 61, 61, 60, 59].map { .indexed($0) }
        palette.syntaxKeyword = .indexed(90)
        palette.syntaxType = .indexed(24)
        palette.syntaxString = .indexed(28)
        palette.syntaxComment = .indexed(242)
        palette.syntaxNumber = .indexed(130)
        palette.syntaxAttribute = .indexed(130)
        palette.syntaxFunction = .indexed(25)
        palette.syntaxProperty = .indexed(30)
        palette.diffAddition = .indexed(28)
        palette.diffRemoval = .indexed(124)
        palette.diffAdditionBackground = .indexed(194)
        palette.diffRemovalBackground = .indexed(224)
        palette.diffHunk = .indexed(25)
        palette.diffHeader = .indexed(94)

        return palette
    }()
}
