//
//  TerminalMarkdownPalette.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

/// ANSI colors shared by Markdown and code-block rendering.
///
/// Palette detection deliberately reads only process environment metadata. It
/// never asks the terminal for a color or emits an OSC query, so construction is
/// safe on redirected output and cannot block waiting for a TTY response.
package struct TerminalMarkdownPalette: Equatable, Sendable {
    package enum Appearance: Equatable, Sendable {
        case dark
        case light
    }

    package let appearance: Appearance
    package let inlineCodeForeground: String
    package let inlineCodeBackground: String
    package let codeForeground: String
    package let codeBackground: String
    package let codeHeaderForeground: String
    package let codeHeaderBackground: String
    package let headingStyles: [String]
    package let syntaxKeyword: String
    package let syntaxType: String
    package let syntaxString: String
    package let syntaxComment: String
    package let syntaxNumber: String
    package let syntaxAttribute: String
    package let syntaxFunction: String
    package let syntaxProperty: String
    package let diffAddition: String
    package let diffRemoval: String
    package let diffAdditionBackground: String
    package let diffRemovalBackground: String
    package let diffHunk: String
    package let diffHeader: String

    package static let dark = TerminalStyle.Markdown.darkPalette
    static let light = TerminalStyle.Markdown.lightPalette

    /// Process-wide palette selected once from startup environment metadata.
    /// Explicit `current(environment:)` calls remain available for tests and
    /// hosts that need deterministic injection.
    package static let detected = TerminalMarkdownPalette.current()

    /// Production palette. The environment read is non-interactive and does
    /// not touch terminal input/output.
    static func current(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> TerminalMarkdownPalette {
        palette(for: appearance(environment: environment))
    }

    /// Injection point used by deterministic tests and hosts that already know
    /// their terminal theme.
    static func palette(for appearance: Appearance) -> TerminalMarkdownPalette {
        switch appearance {
        case .dark:
            return .dark
        case .light:
            return .light
        }
    }

    /// Reads the conventional `COLORFGBG` background component. Only the final
    /// component is authoritative; malformed or unsupported values fall back to
    /// dark. Standard and xterm-256 indices are classified by perceived RGB
    /// brightness, avoiding the common mistake of treating bright black (8) as
    /// a light background merely because its numeric index is above 7.
    static func appearance(environment: [String: String]) -> Appearance {
        guard let value = environment["COLORFGBG"] else {
            return .dark
        }
        let components = value.split(separator: ";", omittingEmptySubsequences: false)
        guard let finalComponent = components.last else {
            return .dark
        }
        let token = finalComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let background = Int(token),
              let (red, green, blue) = xtermRGB(for: background) else {
            return .dark
        }
        let perceivedBrightness = 299 * red + 587 * green + 114 * blue
        return perceivedBrightness > 128_000 ? .light : .dark
    }

    /// The sixteen system colors as the common VGA defaults. They only classify
    /// a `COLORFGBG` background by brightness, so they differ on purpose from
    /// the xterm values of ``XTermColor``, which the app draws: standard yellow
    /// and cyan stay dark backgrounds.
    private static let systemColors: [(Int, Int, Int)] = [
        (0, 0, 0), (128, 0, 0), (0, 128, 0), (128, 128, 0),
        (0, 0, 128), (128, 0, 128), (0, 128, 128), (192, 192, 192),
        (128, 128, 128), (255, 0, 0), (0, 255, 0), (255, 255, 0),
        (0, 0, 255), (255, 0, 255), (0, 255, 255), (255, 255, 255)
    ]

    private static func xtermRGB(for index: Int) -> (Int, Int, Int)? {
        guard (0...255).contains(index) else {
            return nil
        }
        if index < systemColors.count {
            return systemColors[index]
        }
        let components = XTermColor.components(ofIndex: index)
        return (components.red, components.green, components.blue)
    }
}
