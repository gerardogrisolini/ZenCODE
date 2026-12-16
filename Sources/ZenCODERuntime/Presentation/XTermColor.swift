//
//  XTermColor.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/12/26.
//

/// A color of the shared palette: an entry of the xterm 256-color table or a
/// fixed 24-bit value.
///
/// The terminal UI turns it into SGR sequences (`38;5;N`, `48;2;R;G;B`) and
/// the macOS app into SwiftUI colors, so both front-ends select the same
/// colors by role.
public enum XTermColor: Equatable, Sendable {
    /// An index of the xterm 256-color table. Indices `0...15` are the
    /// terminal's own ANSI colors; `16...231` are the 6x6x6 color cube and
    /// `232...255` the gray ramp.
    case indexed(Int)
    /// A fixed 24-bit color; each component is in `0...255`.
    case rgb(red: Int, green: Int, blue: Int)

    /// Levels of the 6x6x6 color cube (indices `16...231`).
    private static let cubeLevels = [0, 95, 135, 175, 215, 255]

    /// The sixteen ANSI colors (indices `0...15`) as xterm draws them, as
    /// `0xRRGGBB`.
    private static let ansiColors: [Int] = [
        0x000000, 0xCD0000, 0x00CD00, 0xCDCD00,
        0x0000EE, 0xCD00CD, 0x00CDCD, 0xE5E5E5,
        0x7F7F7F, 0xFF0000, 0x00FF00, 0xFFFF00,
        0x5C5CFF, 0xFF00FF, 0x00FFFF, 0xFFFFFF
    ]

    /// The 8-bit RGB components of an xterm-256 index; out-of-range indices
    /// are clamped to `0...255`.
    ///
    /// The cube and the gray ramp are fixed by the xterm table. The sixteen
    /// ANSI colors are whatever the terminal theme says; this table gives
    /// xterm's defaults, which the app draws.
    public static func components(ofIndex index: Int) -> (red: Int, green: Int, blue: Int) {
        let index = min(max(index, 0), 255)
        switch index {
        case 0..<16:
            let value = ansiColors[index]
            return ((value >> 16) & 0xFF, (value >> 8) & 0xFF, value & 0xFF)
        case 16..<232:
            let cube = index - 16
            return (
                cubeLevels[cube / 36],
                cubeLevels[(cube / 6) % 6],
                cubeLevels[cube % 6]
            )
        default:
            let gray = 8 + 10 * (index - 232)
            return (gray, gray, gray)
        }
    }

    /// The 8-bit RGB components this color is drawn with; components are
    /// clamped to `0...255`.
    public var components: (red: Int, green: Int, blue: Int) {
        switch self {
        case .indexed(let index):
            return Self.components(ofIndex: index)
        case .rgb(let red, let green, let blue):
            func clamped(_ component: Int) -> Int {
                min(max(component, 0), 255)
            }
            return (clamped(red), clamped(green), clamped(blue))
        }
    }
}
