//
//  ZenFonts.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Shared fonts of the ZenCODE app.
//

import Foundation
import SwiftUI

/// The fonts of the app: every view takes its font from here, so a size
/// changes in one place.
///
/// The conversation has one size, ``size``, for everything it shows: prompts,
/// answers with their headings, reasoning, code, tool calls, cards, labels,
/// the composer, and the status line. The app has one family too, the system
/// font, and no monospaced one: code, diffs, and tool output included.
/// ``small`` is for the secondary lines of the sidebars, the popovers, and the
/// dialogs, never for the conversation, and is the smallest text of the app.
public enum ZenFonts {
    /// The size of the text, in points.
    public static let size: CGFloat = 13
    /// The size of ``small``, in points.
    public static let smallSize: CGFloat = 12
    /// The height of a line of ``text``, in points.
    public static let lineHeight: CGFloat = 16

    /// The text.
    public static let text: Font = .system(size: size)
    /// Code, diffs, and tool output: ``text`` with digits of one width, so the
    /// line numbers line up.
    public static let code: Font = text.monospacedDigit()
    /// Secondary lines outside the conversation.
    public static let small: Font = .system(size: smallSize)
    /// The title of a dialog or a popover.
    public static let title: Font = .system(size: 16, weight: .semibold)
    /// The small glyphs of the controls: chevrons, close marks, check marks.
    public static let glyph: Font = .system(size: 10, weight: .bold)
}
