//
//  ZenMarkdownTone.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 14/12/26.
//
//  The tone of a Markdown text of the transcript, and the palette of the
//  reasoning block.
//

import Foundation
import SwiftUI

/// The tone of a Markdown text of the transcript.
public enum ZenMarkdownTone: Sendable, Hashable {
    /// A response, a notice: the colors of the palette as they are.
    case body
    /// The reasoning of the model: muted colors and italic text, with the
    /// same Markdown emphasis as body text.
    case thinking
}

extension EnvironmentValues {
    /// The tone of the Markdown rendered under this environment, read with
    /// `@Environment(\.zenMarkdownTone)`. Defaults to ``ZenMarkdownTone/body``.
    @Entry public var zenMarkdownTone: ZenMarkdownTone = .body
}

extension ZenPalette {
    /// The palette of a reasoning block: the body text and every Markdown
    /// accent in the muted `thinking` color, with no fill behind code, as the
    /// terminal draws the thinking (`TerminalStyle.Thinking`).
    public var thinkingTone: ZenPalette {
        var palette = self
        palette.textPrimary = thinking
        palette.textSecondary = thinking
        palette.headings = headings.map { _ in thinking }
        palette.markdownDim = thinking
        palette.markdownBullet = thinking
        palette.markdownLink = thinking
        palette.markdownQuoteBar = thinking
        palette.markdownTableBorder = thinking
        palette.markdownTableHeader = thinking
        palette.inlineCodeForeground = thinking
        palette.inlineCodeBackground = .clear
        palette.codeForeground = thinking
        palette.codeBackground = .clear
        palette.codeHeaderForeground = thinking
        palette.codeHeaderBackground = .clear
        palette.syntaxKeyword = thinking
        palette.syntaxType = thinking
        palette.syntaxString = thinking
        palette.syntaxComment = thinking
        palette.syntaxNumber = thinking
        palette.syntaxAttribute = thinking
        palette.syntaxFunction = thinking
        palette.syntaxProperty = thinking
        palette.diffAddition = thinking
        palette.diffRemoval = thinking
        palette.diffHunk = thinking
        palette.diffHeader = thinking
        palette.diffAdditionBackground = .clear
        palette.diffRemovalBackground = .clear
        return palette
    }
}
