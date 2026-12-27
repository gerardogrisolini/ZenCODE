//
//  ZenPalette+ThinkingTone.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 14/12/26.
//
//  The palette of the reasoning block.
//

import Foundation
import SwiftUI

extension ZenPalette {
    /// The palette of a reasoning block, as the terminal draws the thinking
    /// (`TerminalStyle.Thinking.mutedAccentCodes(for:)`): the body text in the
    /// muted `thinking` color, the blue accents (headings, links, table
    /// headers, some code tokens) in `thinkingAccent`, inline code in
    /// `thinkingCode`, the quote bar as it is, every other accent in
    /// `thinking`, and no fill behind code.
    public var thinkingTone: ZenPalette {
        var palette = self
        palette.textPrimary = thinking
        palette.textSecondary = thinking
        palette.headings = headings.map { _ in thinkingAccent }
        palette.markdownDim = thinking
        palette.markdownBullet = thinking
        palette.markdownLink = thinkingAccent
        palette.markdownTableBorder = thinking
        palette.markdownTableHeader = thinkingAccent
        palette.inlineCodeForeground = thinkingCode
        palette.inlineCodeBackground = .clear
        palette.codeForeground = thinking
        palette.codeBackground = .clear
        palette.codeHeaderForeground = thinkingAccent
        palette.codeHeaderBackground = .clear
        palette.syntaxKeyword = thinking
        palette.syntaxType = thinkingAccent
        palette.syntaxString = thinking
        palette.syntaxComment = thinking
        palette.syntaxNumber = thinking
        palette.syntaxAttribute = thinking
        palette.syntaxFunction = thinkingAccent
        palette.syntaxProperty = thinkingAccent
        palette.diffAddition = thinking
        palette.diffRemoval = thinking
        palette.diffHunk = thinkingAccent
        palette.diffHeader = thinkingCode
        palette.diffAdditionBackground = .clear
        palette.diffRemovalBackground = .clear
        return palette
    }
}
