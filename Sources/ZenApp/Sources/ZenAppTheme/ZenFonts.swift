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
/// the composer, and the status line. ``text`` and ``mono`` have the same
/// x-height, so they read alike side by side; a block uses one of the two.
/// ``small`` is for the secondary lines of the sidebars, the popovers, and the
/// dialogs, never for the conversation, and is the smallest text of the app.
public enum ZenFonts {
    /// The size of the text, in points.
    public static let size: CGFloat = 14
    /// The size of ``small``, in points.
    public static let smallSize: CGFloat = 13
    /// The height of a line of ``mono``, in points.
    public static let monoLineHeight: CGFloat = 17

    /// The text, in the system font.
    public static let text: Font = .system(size: size)
    /// Code, tool calls and their output, paths, and the shared chat.
    public static let mono: Font = .system(size: size, design: .monospaced)
    /// Secondary lines outside the conversation.
    public static let small: Font = .system(size: smallSize)
    /// The title of a dialog or a popover.
    public static let title: Font = .system(size: 17, weight: .semibold)
    /// The small glyphs of the controls: chevrons, close marks, check marks.
    public static let glyph: Font = .system(size: 11, weight: .bold)
}
