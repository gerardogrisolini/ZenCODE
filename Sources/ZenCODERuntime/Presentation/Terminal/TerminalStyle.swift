//
//  TerminalStyle.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 01/08/26.
//

/// Central source of ANSI styling used by the terminal UI.
///
/// Only Select Graphic Rendition (SGR) sequences belong here. Terminal control
/// commands for cursor movement, line clearing, scroll regions, and input
/// protocols remain next to the code that performs those operations.
///
/// The colors come from the shared ``XTermPalette``; this type adds the
/// attributes (bold, dim) and writes the SGR parameters.
package enum TerminalStyle {
    /// The dark theme of the shared palette. The terminal UI follows the
    /// background only in the shared chat, the composer badge and the Markdown
    /// palettes, which pick their theme explicitly; every other role has the
    /// same index in both themes.
    private static let colors = XTermPalette.dark

    package static let reset = sequence(0)

    package enum Attribute {
        package static let bold = TerminalStyle.sequence(1)
        package static let italic = TerminalStyle.sequence(3)
        package static let strikethrough = TerminalStyle.sequence(9)
    }

    package enum Text {
        package static let primary = TerminalStyle.foreground(TerminalStyle.colors.textPrimary)
        package static let secondary = TerminalStyle.foreground(TerminalStyle.colors.textSecondary)
        package static let muted = TerminalStyle.foreground(TerminalStyle.colors.textMuted)
        static let subtle = TerminalStyle.foreground(TerminalStyle.colors.textSubtle)
        package static let systemMessage = TerminalStyle.foreground(TerminalStyle.colors.systemMessage)
        package static let operationalMessage = TerminalStyle.foreground(TerminalStyle.colors.operationalMessage)
        package static let failureMessage = TerminalStyle.foreground(TerminalStyle.colors.failureMessage)
    }

    package enum Accent {
        package static let primary = TerminalStyle.foreground(TerminalStyle.colors.accent)
        static let count = TerminalStyle.foreground(TerminalStyle.colors.accentCount)
    }

    package enum Status {
        static let queued = TerminalStyle.foreground(TerminalStyle.colors.statusQueued)
        package static let active = Accent.primary
        static let success = TerminalStyle.foreground(TerminalStyle.colors.statusSuccess)
        package static let failure = TerminalStyle.foreground(TerminalStyle.colors.statusFailure)
        static let inactive = Text.muted

        /// The colors of the one-column dot that opens a tool-log record's
        /// title (`TerminalToolLogRecord.succeededMarker`): a desaturated
        /// green for a call that completed, a desaturated red for one that
        /// ended any other way. Both are xterm-256 colors that read on a dark
        /// and on a light background and stay quieter than the vivid emoji
        /// circles the list used to draw.
        package static let toolLogSucceeded = TerminalStyle.foreground(TerminalStyle.colors.toolLogSucceeded)
        package static let toolLogFailed = TerminalStyle.foreground(TerminalStyle.colors.toolLogFailed)
    }

    package enum FileChange {
        // Dimmed frame in the gray of the macOS app's card border, clearing
        // inherited bold before SGR 2, like the prompt and consent frames.
        package static let border = TerminalStyle.foreground(TerminalStyle.colors.textMuted, attributes: 22, 2)
        package static let summaryHeader = Accent.primary
        package static let count = Accent.count
        package static let metadata = TerminalStyle.foreground(TerminalStyle.colors.fileMetadata)
        package static let addition = TerminalStyle.foreground(TerminalStyle.colors.fileAddition)
        package static let deletion = TerminalStyle.foreground(TerminalStyle.colors.fileDeletion)
        package static let path = Text.primary
        package static let binary = metadata
        package static let hint = Text.subtle
    }

    enum Surface {
        static let darkBackground = TerminalStyle.background(TerminalStyle.colors.surface)
    }

    package enum Tool {
        package static let title = Accent.primary
        package static let label = TerminalStyle.foreground(TerminalStyle.colors.toolLabel)
        package static let value = TerminalStyle.foreground(TerminalStyle.colors.toolValue)
        package static let parameter = Text.subtle
        package static let duration = Text.muted
        package static let codeGutter = Text.muted
        package static let codeBackground = Surface.darkBackground
    }

    package enum SharedChat {
        package struct Palette: Equatable, Sendable {
            package let border: String
            package let title: String
            package let body: String
        }

        /// A desaturated slate blue keeps the reader visually distinct from the
        /// orange application chrome without competing for attention: transient
        /// agent-to-agent traffic stays visible but quieter than system
        /// messages. The frame and its key hints share the title's colour;
        /// `22` in the border sequence explicitly disables the title's bold
        /// attribute.
        static let darkPalette = palette(from: .dark)
        static let lightPalette = palette(from: .light)

        private static func palette(from colors: XTermPalette) -> Palette {
            Palette(
                border: TerminalStyle.foreground(colors.chatBorder, attributes: 22),
                title: TerminalStyle.foreground(colors.chatTitle, attributes: 1),
                body: TerminalStyle.foreground(colors.chatBody)
            )
        }

        package static func palette(for appearance: TerminalMarkdownPalette.Appearance) -> Palette {
            switch appearance {
            case .dark:
                return darkPalette
            case .light:
                return lightPalette
            }
        }
    }

    package enum Chrome {
        // Dim the prompt/status frame, clearing inherited bold before SGR 2.
        package static let promptBorder = TerminalStyle.foreground(TerminalStyle.colors.accent, attributes: 22, 2)
        // Command menus share the prompt's dimmed frame; only the frame is
        // dimmed, the menu content keeps its full intensity.
        package static let border = promptBorder
        // A darker orange (xterm-256 130) without SGR 2, so the logo's
        // brightness does not depend on how each terminal renders faint text;
        // SGR 22 still clears inherited bold.
        package static let startupLogo = TerminalStyle.foreground(TerminalStyle.colors.startupLogo, attributes: 22)
        package static let suggestion = Text.muted

        // A quieter orange than the active accent, with contrast on both backgrounds.
        package static func composerArtifactsBadge(for appearance: TerminalMarkdownPalette.Appearance) -> String {
            TerminalStyle.foreground(TerminalStyle.theme(for: appearance).composerArtifactsBadge)
        }
    }

    package enum Permission {
        // Dimmed frame in the same light blue as the choice keys, clearing
        // inherited bold before SGR 2, so the consent card reads translucent
        // next to the prompt frame.
        package static let border = TerminalStyle.foreground(TerminalStyle.colors.permissionBorder, attributes: 22, 2)
        // The title embedded in the top border matches the command marker's
        // orange at full intensity; SGR 22 clears the frame's dim attribute.
        package static let title = TerminalStyle.foreground(TerminalStyle.colors.accent, attributes: 22)
        // The command marker keeps the full identity orange to stay prominent.
        package static let marker = Accent.primary
        package static let choice = TerminalStyle.foreground(TerminalStyle.colors.permissionChoice)
        package static let emphasizedChoice = TerminalStyle.foreground(TerminalStyle.colors.permissionChoice, attributes: 1)
        package static let metadata = TerminalStyle.foreground(TerminalStyle.colors.permissionMetadata)
    }

    package enum Prompt {
        package static let background = Surface.darkBackground
        package static let turnSeparator = Text.muted
    }

    package enum Thinking {
        package static let title = TerminalStyle.sequence(bodyCode)
        /// The SGR code of the thinking color, for sequences that combine it
        /// with other attributes. The role must be one of the ANSI colors,
        /// which take a single code (``TerminalStyle/foregroundCode(_:)``).
        package static let bodyCode = TerminalStyle.foregroundCode(TerminalStyle.colors.thinking)
        package static let body = TerminalStyle.sequence(bodyCode)

        /// The SGR parameters of the desaturated accent that replaces the
        /// xterm-256 `color` while rendering a thinking stream, or `nil` when
        /// the body color should be used. The macOS app makes the same choice
        /// by role (`ZenPalette.thinkingTone`).
        package static func mutedAccentCodes(for color: Int) -> [Int]? {
            switch color {
            case 81, 75, 111, 110, 109, 117:
                return TerminalStyle.foregroundCodes(TerminalStyle.colors.thinkingAccent)
            case 180, 222, 144:
                return TerminalStyle.foregroundCodes(TerminalStyle.colors.thinkingCode)
            case 108:
                return TerminalStyle.foregroundCodes(TerminalStyle.colors.markdownQuoteBar)
            default:
                return nil
            }
        }
    }

    package enum Markdown {
        package static let dim = Text.muted
        package static let bullet = TerminalStyle.foreground(TerminalStyle.colors.markdownBullet)
        package static let link = TerminalStyle.foreground(TerminalStyle.colors.markdownLink)
        package static let quoteBar = TerminalStyle.foreground(TerminalStyle.colors.markdownQuoteBar)
        package static let tableBorder = TerminalStyle.foreground(TerminalStyle.colors.markdownTableBorder)
        package static let tableHeader = TerminalStyle.foreground(TerminalStyle.colors.markdownTableHeader, attributes: 1)

        /// The heading levels drawn in bold; the deeper ones are plain.
        private static let boldHeadingLevels = 3

        static let darkPalette = palette(from: .dark, appearance: .dark)
        static let lightPalette = palette(from: .light, appearance: .light)

        private static func palette(
            from colors: XTermPalette,
            appearance: TerminalMarkdownPalette.Appearance
        ) -> TerminalMarkdownPalette {
            TerminalMarkdownPalette(
                appearance: appearance,
                inlineCodeForeground: TerminalStyle.foreground(colors.inlineCodeForeground),
                inlineCodeBackground: TerminalStyle.background(colors.inlineCodeBackground),
                codeForeground: TerminalStyle.foreground(colors.codeForeground),
                codeBackground: TerminalStyle.background(colors.codeBackground),
                codeHeaderForeground: TerminalStyle.foreground(colors.codeHeaderForeground, attributes: 1),
                codeHeaderBackground: TerminalStyle.background(colors.codeHeaderBackground),
                headingStyles: colors.headings.enumerated().map { level, color in
                    level < boldHeadingLevels
                        ? TerminalStyle.foreground(color, attributes: 1)
                        : TerminalStyle.foreground(color)
                },
                syntaxKeyword: TerminalStyle.foreground(colors.syntaxKeyword),
                syntaxType: TerminalStyle.foreground(colors.syntaxType),
                syntaxString: TerminalStyle.foreground(colors.syntaxString),
                syntaxComment: TerminalStyle.foreground(colors.syntaxComment),
                syntaxNumber: TerminalStyle.foreground(colors.syntaxNumber),
                syntaxAttribute: TerminalStyle.foreground(colors.syntaxAttribute),
                syntaxFunction: TerminalStyle.foreground(colors.syntaxFunction),
                syntaxProperty: TerminalStyle.foreground(colors.syntaxProperty),
                diffAddition: TerminalStyle.foreground(colors.diffAddition),
                diffRemoval: TerminalStyle.foreground(colors.diffRemoval),
                diffAdditionBackground: TerminalStyle.background(colors.diffAdditionBackground),
                diffRemovalBackground: TerminalStyle.background(colors.diffRemovalBackground),
                diffHunk: TerminalStyle.foreground(colors.diffHunk, attributes: 1),
                diffHeader: TerminalStyle.foreground(colors.diffHeader)
            )
        }
    }

    /// The shared palette theme that matches a terminal background.
    private static func theme(for appearance: TerminalMarkdownPalette.Appearance) -> XTermPalette {
        switch appearance {
        case .dark:
            return .dark
        case .light:
            return .light
        }
    }

    /// The sequence that selects `color` as the foreground, after `attributes`.
    static func foreground(_ color: XTermColor, attributes: Int...) -> String {
        sequence(codes: attributes + foregroundCodes(color))
    }

    /// The sequence that selects `color` as the background.
    static func background(_ color: XTermColor) -> String {
        sequence(codes: backgroundCodes(color))
    }

    /// The SGR parameters that select `color` as the foreground. The ANSI
    /// colors (indices `0...15`) use their own codes (`30...37`, `90...97`), so
    /// the terminal draws them with its theme.
    static func foregroundCodes(_ color: XTermColor) -> [Int] {
        colorCodes(color, ansi: 30, brightAnsi: 90, extended: 38)
    }

    /// The one SGR code that selects `color` as the foreground, for a style
    /// that is built from a list of single codes. Only an ANSI color (indices
    /// `0...15`) has one: any other color takes several parameters
    /// (`38;5;N`, `38;2;R;G;B`), and a role that relies on a single code must
    /// not be given one.
    static func foregroundCode(_ color: XTermColor) -> Int {
        let codes = foregroundCodes(color)
        precondition(
            codes.count == 1,
            "\(color) is not an ANSI color: its foreground takes \(codes.count) SGR parameters"
        )
        return codes[0]
    }

    /// The SGR parameters that select `color` as the background.
    static func backgroundCodes(_ color: XTermColor) -> [Int] {
        colorCodes(color, ansi: 40, brightAnsi: 100, extended: 48)
    }

    private static func colorCodes(_ color: XTermColor, ansi: Int, brightAnsi: Int, extended: Int) -> [Int] {
        switch color {
        case .indexed(let index) where (0..<8).contains(index):
            return [ansi + index]
        case .indexed(let index) where (8..<16).contains(index):
            return [brightAnsi + index - 8]
        case .indexed(let index):
            return [extended, 5, index]
        case .rgb(let red, let green, let blue):
            return [extended, 2, red, green, blue]
        }
    }

    static func sequence(_ codes: Int...) -> String {
        sequence(codes: codes)
    }

    package static func sequence(codes: [Int]) -> String {
        "\u{1B}[\(codes.map(String.init).joined(separator: ";"))m"
    }
}
