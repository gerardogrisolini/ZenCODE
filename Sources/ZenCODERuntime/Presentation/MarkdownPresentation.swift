//
//  MarkdownPresentation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/12/26.
//
//  The Markdown presentation rules the terminal UI and the macOS app share:
//  the bullet glyphs of unordered lists and what follows a leading HTML
//  comment. The drawing stays with each front-end.
//

import Foundation

/// Markdown presentation rules shared by the terminal renderer and the app's
/// block builder.
public enum MarkdownPresentation {
    /// Bullet glyphs of unordered lists by nesting depth (the outermost list
    /// first), cycling for deeper levels.
    public static let bulletGlyphs = ["•", "◦", "▪", "‣"]

    /// The Markdown that follows the first comment of an HTML block, or `nil`
    /// when the block does not start with a complete HTML comment (leading
    /// whitespace aside).
    ///
    /// The comment is invisible; what follows it on the same HTML block is
    /// Markdown to render. The result is empty (or blank) when the comment is
    /// all there is.
    public static func contentAfterLeadingHTMLComment(_ rawHTML: String) -> String? {
        guard rawHTML.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<!--"),
              let commentEnd = rawHTML.range(of: "-->") else {
            return nil
        }
        return String(rawHTML[commentEnd.upperBound...])
    }
}
