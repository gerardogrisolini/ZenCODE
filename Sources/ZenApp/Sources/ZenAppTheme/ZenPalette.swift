//
//  ZenPalette.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The color palette of the app: the shared xterm-256 role palette
//  (`XTermPalette`, which `TerminalStyle` also uses) as SwiftUI colors, in
//  dark and light variants.
//

import Foundation
import SwiftUI
import ZenCODECore

/// Semantic colors of the app, named after the groups of `TerminalStyle` in
/// `ZenCODECore` so the SwiftUI app and the terminal UI read as one product.
///
/// Both read the colors by role from the shared ``XTermPalette``. Dark values
/// are the terminal palette as it is, except the primary text (see ``dark``).
/// SGR 2 (dim) has no SwiftUI counterpart and is rendered as a 0.5 opacity on
/// the same color.
public struct ZenPalette: Sendable, Equatable {
    // MARK: - Text

    /// Mirrors `TerminalStyle.Text`.
    public internal(set) var textPrimary: Color
    public internal(set) var textSecondary: Color
    public internal(set) var textMuted: Color
    public internal(set) var textSubtle: Color
    public internal(set) var systemMessage: Color
    public internal(set) var operationalMessage: Color
    public internal(set) var failureMessage: Color

    // MARK: - Accent

    /// Mirrors `TerminalStyle.Accent`.
    public internal(set) var accent: Color
    public internal(set) var accentCount: Color

    // MARK: - Status

    /// Mirrors `TerminalStyle.Status`.
    public internal(set) var statusQueued: Color
    public internal(set) var statusActive: Color
    public internal(set) var statusSuccess: Color
    public internal(set) var statusFailure: Color
    public internal(set) var statusInactive: Color

    // MARK: - File changes

    /// Mirrors `TerminalStyle.FileChange`; the hunk marker, which the terminal
    /// UI does not draw, takes the syntax keyword color.
    public internal(set) var fileSummaryHeader: Color
    public internal(set) var fileCount: Color
    public internal(set) var fileMetadata: Color
    public internal(set) var fileHunk: Color
    public internal(set) var fileAddition: Color
    public internal(set) var fileDeletion: Color
    public internal(set) var filePath: Color
    public internal(set) var fileHint: Color

    // MARK: - Surfaces

    /// Mirrors `TerminalStyle.Surface` and `TerminalStyle.Prompt`.
    public internal(set) var surface: Color
    public internal(set) var promptBackground: Color
    public internal(set) var turnSeparator: Color

    // MARK: - Tool

    /// Mirrors `TerminalStyle.Tool`.
    public internal(set) var toolTitle: Color
    public internal(set) var toolLabel: Color
    public internal(set) var toolValue: Color
    public internal(set) var toolParameter: Color
    public internal(set) var toolDuration: Color
    public internal(set) var codeGutter: Color
    public internal(set) var toolCodeBackground: Color

    // MARK: - Shared chat

    /// Mirrors `TerminalStyle.SharedChat` (`darkPalette` / `lightPalette`).
    public internal(set) var chatBorder: Color
    public internal(set) var chatTitle: Color
    public internal(set) var chatBody: Color

    // MARK: - Chrome

    /// Mirrors `TerminalStyle.Chrome`; the dimmed frames (SGR 2) become 0.5 opacity.
    public internal(set) var promptBorder: Color
    public internal(set) var startupLogo: Color
    public internal(set) var suggestion: Color

    // MARK: - Permission

    /// Mirrors `TerminalStyle.Permission`; the dimmed frame (SGR 2) becomes 0.5 opacity.
    public internal(set) var permissionBorder: Color
    public internal(set) var permissionTitle: Color
    public internal(set) var permissionMarker: Color
    public internal(set) var permissionChoice: Color
    public internal(set) var permissionMetadata: Color

    // MARK: - Thinking

    /// Mirrors `TerminalStyle.Thinking`.
    public internal(set) var thinking: Color
    public internal(set) var thinkingAccent: Color
    public internal(set) var thinkingCode: Color

    // MARK: - Markdown

    /// Mirrors `TerminalStyle.Markdown` (the shared styles and
    /// `darkPalette` / `lightPalette`).
    public internal(set) var markdownDim: Color
    public internal(set) var markdownBullet: Color
    public internal(set) var markdownLink: Color
    public internal(set) var markdownQuoteBar: Color
    public internal(set) var markdownTableBorder: Color
    public internal(set) var markdownTableHeader: Color
    public internal(set) var inlineCodeForeground: Color
    public internal(set) var inlineCodeBackground: Color
    public internal(set) var codeForeground: Color
    public internal(set) var codeBackground: Color
    public internal(set) var codeHeaderForeground: Color
    public internal(set) var codeHeaderBackground: Color
    /// Heading colors for levels 1 through 6.
    public internal(set) var headings: [Color]
    public internal(set) var syntaxKeyword: Color
    public internal(set) var syntaxType: Color
    public internal(set) var syntaxString: Color
    public internal(set) var syntaxComment: Color
    public internal(set) var syntaxNumber: Color
    public internal(set) var syntaxAttribute: Color
    public internal(set) var syntaxFunction: Color
    public internal(set) var syntaxProperty: Color
    public internal(set) var diffAddition: Color
    public internal(set) var diffRemoval: Color
    public internal(set) var diffAdditionBackground: Color
    public internal(set) var diffRemovalBackground: Color
    public internal(set) var diffHunk: Color
    public internal(set) var diffHeader: Color

    /// The colors of a shared theme, with the aliases the terminal UI uses
    /// (the active status is the accent, a file path the primary text, ...).
    init(_ roles: XTermPalette) {
        func color(_ value: XTermColor, opacity: Double = 1) -> Color {
            ZenXTerm256.color(value, opacity: opacity)
        }

        textPrimary = color(roles.textPrimary)
        textSecondary = color(roles.textSecondary)
        textMuted = color(roles.textMuted)
        textSubtle = color(roles.textSubtle)
        systemMessage = color(roles.systemMessage)
        operationalMessage = color(roles.operationalMessage)
        failureMessage = color(roles.failureMessage)

        accent = color(roles.accent)
        accentCount = color(roles.accentCount)

        statusQueued = color(roles.statusQueued)
        statusActive = color(roles.accent)
        statusSuccess = color(roles.statusSuccess)
        statusFailure = color(roles.statusFailure)
        statusInactive = color(roles.textMuted)

        fileSummaryHeader = color(roles.accent)
        fileCount = color(roles.accentCount)
        fileMetadata = color(roles.fileMetadata)
        fileHunk = color(roles.syntaxKeyword)
        fileAddition = color(roles.fileAddition)
        fileDeletion = color(roles.fileDeletion)
        filePath = color(roles.textPrimary)
        fileHint = color(roles.textSubtle)

        surface = color(roles.surface)
        promptBackground = color(roles.surface)
        turnSeparator = color(roles.textMuted)

        toolTitle = color(roles.accent)
        toolLabel = color(roles.toolLabel)
        toolValue = color(roles.toolValue)
        toolParameter = color(roles.textSubtle)
        toolDuration = color(roles.textMuted)
        codeGutter = color(roles.textMuted)
        toolCodeBackground = color(roles.surface)

        chatBorder = color(roles.chatBorder)
        chatTitle = color(roles.chatTitle)
        chatBody = color(roles.chatBody)

        promptBorder = color(roles.accent, opacity: 0.5)
        startupLogo = color(roles.startupLogo)
        suggestion = color(roles.textMuted)

        permissionBorder = color(roles.permissionBorder, opacity: 0.5)
        permissionTitle = color(roles.accent)
        permissionMarker = color(roles.accent)
        permissionChoice = color(roles.permissionChoice)
        permissionMetadata = color(roles.permissionMetadata)

        thinking = color(roles.thinking)
        thinkingAccent = color(roles.thinkingAccent)
        thinkingCode = color(roles.thinkingCode)

        markdownDim = color(roles.textMuted)
        markdownBullet = color(roles.markdownBullet)
        markdownLink = color(roles.markdownLink)
        markdownQuoteBar = color(roles.markdownQuoteBar)
        markdownTableBorder = color(roles.markdownTableBorder)
        markdownTableHeader = color(roles.markdownTableHeader)
        inlineCodeForeground = color(roles.inlineCodeForeground)
        inlineCodeBackground = color(roles.inlineCodeBackground)
        codeForeground = color(roles.codeForeground)
        codeBackground = color(roles.codeBackground)
        codeHeaderForeground = color(roles.codeHeaderForeground)
        codeHeaderBackground = color(roles.codeHeaderBackground)
        headings = roles.headings.map { color($0) }
        syntaxKeyword = color(roles.syntaxKeyword)
        syntaxType = color(roles.syntaxType)
        syntaxString = color(roles.syntaxString)
        syntaxComment = color(roles.syntaxComment)
        syntaxNumber = color(roles.syntaxNumber)
        syntaxAttribute = color(roles.syntaxAttribute)
        syntaxFunction = color(roles.syntaxFunction)
        syntaxProperty = color(roles.syntaxProperty)
        diffAddition = color(roles.diffAddition)
        diffRemoval = color(roles.diffRemoval)
        diffAdditionBackground = color(roles.diffAdditionBackground)
        diffRemovalBackground = color(roles.diffRemovalBackground)
        diffHunk = color(roles.diffHunk)
        diffHeader = color(roles.diffHeader)
    }

    // MARK: - Variants

    /// The dark palette: the terminal UI's dark theme, role for role, except the
    /// primary text. In the terminal the prose has the text color of its
    /// profile, a light gray, and index 15 is the profile's own white; the pure
    /// white of the xterm table glares and makes the strokes look heavier.
    public static let dark: ZenPalette = {
        var palette = ZenPalette(.dark)
        palette.textPrimary = ZenXTerm256.color(254)
        palette.filePath = ZenXTerm256.color(254)
        return palette
    }()

    /// The light palette: the terminal UI's light theme with, on top of it,
    /// the app's own variants: darker text and lighter surfaces readable on a
    /// light window, and darker Markdown and code accents. The overrides below
    /// are deliberate departures from the terminal UI and stay in the app;
    /// every other role comes from the shared theme.
    public static let light: ZenPalette = {
        var palette = ZenPalette(.light)

        // Text and surfaces, adapted to a light background.
        palette.textPrimary = ZenXTerm256.color(235)
        palette.textSecondary = ZenXTerm256.color(238)
        palette.textMuted = ZenXTerm256.color(240)
        palette.textSubtle = ZenXTerm256.color(238)
        palette.systemMessage = ZenXTerm256.color(60)
        palette.operationalMessage = ZenXTerm256.color(25)
        palette.failureMessage = ZenXTerm256.color(124)
        palette.filePath = ZenXTerm256.color(235)
        // Text and status colors need at least 4.5:1 on the light surfaces;
        // the brighter terminal colors remain unchanged in the dark palette.
        palette.accent = ZenXTerm256.color(94)
        palette.accentCount = ZenXTerm256.color(25)
        palette.statusQueued = ZenXTerm256.color(94)
        palette.statusActive = palette.accent
        palette.statusSuccess = ZenXTerm256.color(22)
        palette.statusFailure = ZenXTerm256.color(124)
        palette.statusInactive = palette.textMuted
        palette.fileSummaryHeader = palette.accent
        palette.fileCount = palette.accentCount
        palette.fileMetadata = palette.textMuted
        palette.fileAddition = palette.statusSuccess
        palette.fileDeletion = palette.statusFailure
        palette.toolTitle = palette.accent
        palette.toolLabel = ZenXTerm256.color(60)
        palette.toolValue = palette.accent
        palette.toolDuration = palette.textMuted
        palette.codeGutter = palette.textMuted
        palette.permissionTitle = palette.accent
        palette.permissionMarker = palette.accent
        palette.permissionChoice = palette.accentCount
        palette.permissionMetadata = palette.textMuted
        palette.thinking = palette.textMuted
        palette.thinkingAccent = ZenXTerm256.color(24)  // 109
        palette.thinkingCode = ZenXTerm256.color(94)  // 144
        palette.suggestion = palette.textMuted
        // `TerminalStyle` aliases these to `Text.subtle`, which is 238 here.
        palette.fileHint = palette.textSubtle
        palette.toolParameter = palette.textSubtle
        palette.surface = ZenXTerm256.color(254)
        palette.promptBackground = ZenXTerm256.color(254)
        palette.toolCodeBackground = ZenXTerm256.color(254)

        // The shared chat and the Markdown and code colors are the terminal
        // UI's light theme, except for these readable text variants; the
        // terminal UI's value is in the comment.
        palette.markdownDim = palette.textMuted  // 8
        palette.markdownBullet = palette.textMuted  // 244
        palette.markdownLink = ZenXTerm256.color(25)  // 75
        palette.markdownTableHeader = palette.accentCount  // 81
        palette.codeHeaderForeground = ZenXTerm256.color(235)  // 25
        palette.headings = [25, 25, 60, 60, 60, 59].map { ZenXTerm256.color($0) }  // 25, 31, 61, 61, 60, 59
        palette.syntaxString = ZenXTerm256.color(22)  // 28
        palette.syntaxComment = palette.textMuted  // 242
        palette.syntaxNumber = ZenXTerm256.color(94)  // 130
        palette.syntaxAttribute = ZenXTerm256.color(94)  // 130
        palette.syntaxProperty = ZenXTerm256.color(24)  // 30
        palette.diffAddition = palette.statusSuccess  // 28
        // The hunk header follows the count accent, as the app's links do.
        palette.diffHunk = palette.accentCount  // 25

        return palette
    }()

    /// The palette matching a SwiftUI color scheme.
    public static func forColorScheme(_ scheme: ColorScheme) -> ZenPalette {
        switch scheme {
        case .light:
            return .light
        case .dark:
            return .dark
        @unknown default:
            return .dark
        }
    }
}

extension EnvironmentValues {
    private struct ZenPaletteOverrideKey: EnvironmentKey {
        static let defaultValue: ZenPalette? = nil
    }

    /// The palette for the current color scheme, read with
    /// `@Environment(\.zenPalette)`. Setting it (`.environment(\.zenPalette,
    /// palette)`) replaces the palette of the views below, as a reasoning
    /// block does with ``ZenPalette/thinkingTone``.
    public var zenPalette: ZenPalette {
        get { self[ZenPaletteOverrideKey.self] ?? ZenPalette.forColorScheme(colorScheme) }
        set { self[ZenPaletteOverrideKey.self] = newValue }
    }
}
