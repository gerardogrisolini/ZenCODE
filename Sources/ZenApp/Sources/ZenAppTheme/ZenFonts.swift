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
/// The transcript has one font, ``mono``, for everything it shows, as in the
/// terminal: prompts, answers with their headings, code, tool calls, cards, and
/// labels. Only the text of the reasoning and the target and the details of a
/// tool call are smaller, with ``detail``. The composer and the turns of the artifacts sidebar
/// have ``mono`` too. The rest of the app has the system font in the same size,
/// ``text``; only the status bar and the composer's key hint above it differ,
/// with ``status``. ``small`` is for the secondary lines of the sidebars, the
/// popovers, and the dialogs, never for the conversation.
public enum ZenFonts {
    /// The size of the text, in points.
    public static let size: CGFloat = 12
    /// The size of ``small``, in points.
    public static let smallSize: CGFloat = 11
    /// The height of a line of ``text`` and of ``mono``, in points.
    public static let lineHeight: CGFloat = 15
    /// The size of ``mono``, in points: ``size``, plus the 0.13 points that make
    /// a character (0.6181640625 of the size) exactly 7.5 points wide, 15 pixels
    /// of a Retina display. At 12 points it is 7.418, so the characters drift
    /// off the pixels and the same letter is drawn in more than one way along a
    /// line.
    static let monoSize: CGFloat = 7.5 / 0.6181640625
    /// The size of ``detail``, in points: the one that makes a character
    /// exactly 7 points wide, one Retina pixel less than ``mono``.
    static let detailSize: CGFloat = 7 / 0.6181640625

    /// The text outside the transcript and the composer.
    public static let text: Font = .system(size: size)
    /// The transcript, with its code, diffs, and tool output, and the composer.
    public static let mono: Font = .system(size: monoSize, design: .monospaced)
    /// The text of the reasoning and the target and the details of a tool call,
    /// one size under ``mono``; the `Thinking` title and the name of the tool
    /// keep ``mono``, in bold.
    public static let detail: Font = .system(size: detailSize, design: .monospaced)
    /// The status bar and the composer's key hint: smaller and monospaced.
    public static let status: Font = .system(size: 10, design: .monospaced)
    /// Secondary lines outside the conversation.
    public static let small: Font = .system(size: smallSize)
    /// The title of a dialog or a popover.
    public static let title: Font = .system(size: 15, weight: .semibold)
    /// The small glyphs of the controls: chevrons, close marks, check marks.
    public static let glyph: Font = .system(size: 10, weight: .bold)
}

extension EnvironmentValues {
    /// The font of the Markdown text and of the code, diff, and output blocks,
    /// ``ZenFonts/mono`` by default. A reasoning block and the details of a tool
    /// call set ``ZenFonts/detail`` for what they contain.
    @Entry public var zenTranscriptFont: Font = ZenFonts.mono
}
