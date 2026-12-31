//
//  ZenMarkdownInlineStyle.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Turns the semantic inline model into a displayable AttributedString with
//  the ZenPalette (terminal UI) colors.
//

import Foundation
import SwiftUI
import ZenAppTheme

/// Styling of `ZenMarkdownInline` content.
public enum ZenMarkdownInlineStyle {
    /// Applies fonts and palette colors to `inline`:
    /// strong is bold, emphasis italic, strikethrough struck through, inline
    /// code in `inlineCodeForeground` on `inlineCodeBackground`, and links
    /// (kept clickable through their `.link` attribute) in `markdownLink`. Runs without a dedicated color keep the foreground
    /// style of the enclosing `Text`.
    ///
    /// Inline code loses its `code` intent: SwiftUI draws it in a monospaced
    /// font (Menlo beside Nunito), and only the colors tell it apart.
    public static func styled(_ inline: ZenMarkdownInline, font: Font, palette: ZenPalette) -> AttributedString {
        var result = AttributedString()
        for run in inline.runs {
            var piece = AttributedString(inline[run.range])
            let intent = run.inlinePresentationIntent ?? []
            var runFont = font
            if intent.contains(.stronglyEmphasized) {
                runFont = runFont.bold()
            }
            if intent.contains(.emphasized) {
                runFont = runFont.italic()
            }
            if intent.contains(.code) {
                piece.inlinePresentationIntent = intent.subtracting(.code)
                piece.swiftUI.foregroundColor = palette.inlineCodeForeground
                piece.swiftUI.backgroundColor = palette.inlineCodeBackground
            }
            if intent.contains(.strikethrough) {
                piece.swiftUI.strikethroughStyle = .single
            }
            if run.link != nil {
                piece.swiftUI.foregroundColor = palette.markdownLink
            }
            piece.swiftUI.font = runFont
            result.append(piece)
        }
        return result
    }
}
