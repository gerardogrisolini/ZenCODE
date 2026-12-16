//
//  XTerm256.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The shared xterm palette as SwiftUI colors, so the app reuses the exact
//  colors the terminal UI selects with `38;5;N` and `48;5;N` sequences.
//

import Foundation
import SwiftUI
import ZenCODECore

/// Converts xterm-256 palette indices (and 24-bit SGR values) to SwiftUI colors.
///
/// The table itself, and the role palette built on it, are `XTermColor` and
/// `XTermPalette` in `ZenCODERuntime`, shared with the terminal UI.
public enum ZenXTerm256 {
    /// Returns the 8-bit RGB components of a palette index; out-of-range
    /// indices are clamped to `0...255`.
    static func components(_ index: Int) -> (red: Int, green: Int, blue: Int) {
        XTermColor.components(ofIndex: index)
    }

    /// The RGB components of a palette index, each in `0...1`.
    public static func rgb(_ index: Int) -> (red: Double, green: Double, blue: Double) {
        let value = components(index)
        return (Double(value.red) / 255, Double(value.green) / 255, Double(value.blue) / 255)
    }

    /// The color of a palette index (`38;5;N` / `48;5;N`).
    public static func color(_ index: Int, opacity: Double = 1) -> Color {
        color(.indexed(index), opacity: opacity)
    }

    /// A 24-bit color (`38;2;r;g;b` / `48;2;r;g;b`); components clamp to `0...255`.
    public static func color(red: Int, green: Int, blue: Int) -> Color {
        color(.rgb(red: red, green: green, blue: blue))
    }

    /// The color of an entry of the shared palette.
    static func color(_ value: XTermColor, opacity: Double = 1) -> Color {
        let components = value.components
        return Color(
            .sRGB,
            red: Double(components.red) / 255,
            green: Double(components.green) / 255,
            blue: Double(components.blue) / 255,
            opacity: opacity
        )
    }
}
