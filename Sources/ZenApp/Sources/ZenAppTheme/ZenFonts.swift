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
/// The app is all in Nunito (``ZenNunito``), code, diffs, tool output, and the
/// composer included: nothing is monospaced, so text in columns does not line
/// up as in a terminal. Without Nunito every font is the system one, in the
/// same size and weight.
///
/// The transcript has one font, ``transcript``, for everything it shows:
/// prompts, answers with their headings, code, tool calls, cards, and labels.
/// Only the text of the reasoning and the target and the details of a tool call
/// are smaller, with ``detail``. The composer and the turns of the artifacts
/// sidebar have ``transcript`` too. The rest of the app has ``text``, in the
/// same size, and so has the status bar, with ``status``, as in the terminal;
/// only the composer's key hint above it, with ``keyHint``, is smaller.
/// ``small`` is for the secondary lines of the sidebars, the popovers, and the
/// dialogs, never for the conversation.
///
/// A glass button, and a glass menu, ignore the font of their environment: a
/// text in their label sets ``button`` itself.
public enum ZenFonts {
    /// The size of the text, in points.
    public static let size: CGFloat = 14
    /// The size of ``small``, in points.
    public static let smallSize: CGFloat = 13
    /// The height of a line of ``text`` and of ``transcript``, in points, as
    /// SwiftUI lays it out: 19 in Nunito, 17 in the system font.
    public static let lineHeight: CGFloat = ZenNunito.isAvailable ? 19 : 17

    /// The space added after each character, in points, since Nunito is tight:
    /// none in the system font. Each window sets it once, at its root, and every
    /// text in it follows, in its sheets and popovers too; only a text field
    /// ignores it, so what is typed keeps the spacing of the font.
    public static let tracking: CGFloat = ZenNunito.isAvailable ? 0.3 : 0

    /// The text outside the transcript and the composer.
    public static let text: Font = font(.regular, size: size)
    /// The transcript, with its code, diffs, and tool output, and the composer.
    public static let transcript: Font = font(.regular, size: size)
    /// The text of the reasoning and the target and the details of a tool call,
    /// one point under ``transcript``; the `Thinking` title and the name of the
    /// tool keep ``transcript``, in bold.
    public static let detail: Font = font(.regular, size: 13)
    /// The line numbers of code and diffs, two points under ``transcript``.
    public static let gutter: Font = font(.regular, size: 12)
    /// The line numbers in the details of a tool call, two points under
    /// ``detail``.
    public static let detailGutter: Font = font(.regular, size: 11)
    /// The status bar, in the size of ``text``.
    public static let status: Font = font(.regular, size: size)
    /// The composer's key hint, above the status bar: two points under
    /// ``status``.
    public static let keyHint: Font = font(.regular, size: 12)
    /// Secondary lines outside the conversation.
    public static let small: Font = font(.regular, size: smallSize)
    /// The title of a dialog or a popover.
    public static let title: Font = font(.semibold, size: 17)
    /// The small glyphs of the controls: chevrons, close marks, check marks.
    public static let glyph: Font = font(.bold, size: 12)
    /// The label of a glass button of the regular or large control size, two
    /// points over the size macOS gives it.
    public static let button: Font = font(.regular, size: 15)
    /// The name of the app in the welcome view.
    public static let welcome: Font = font(.bold, size: 57)

    /// Nunito in `face`, or without it the system font of the same size and
    /// weight.
    private static func font(_ face: ZenNunito, size: CGFloat) -> Font {
        guard ZenNunito.isAvailable else {
            return .system(size: size, weight: face.weight)
        }
        return .custom(face.rawValue, fixedSize: size)
    }
}

extension EnvironmentValues {
    /// The font of the Markdown text and of the code, diff, and output blocks,
    /// ``ZenFonts/transcript`` by default. A reasoning block and the details of
    /// a tool call set ``ZenFonts/detail`` for what they contain.
    @Entry public var zenTranscriptFont: Font = ZenFonts.transcript
    /// The font of the line numbers beside that code, ``ZenFonts/gutter`` by
    /// default. The details of a tool call set ``ZenFonts/detailGutter``.
    @Entry public var zenGutterFont: Font = ZenFonts.gutter
}
