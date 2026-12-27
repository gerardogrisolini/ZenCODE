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

/// Fonts shared by the monospaced parts of the app (code, tool output, status
/// line, shared chat), in the two sizes of the app: one for the text and a
/// slightly smaller one for what accompanies it. The rest of the app uses the
/// system font in the same sizes, `.callout` and `.subheadline`.
public enum ZenFonts {
    /// The default text (12 points).
    public static let mono: Font = .system(.callout, design: .monospaced)
    /// Secondary text: hints, labels, counters, badges (11 points).
    public static let monoSmall: Font = .system(.subheadline, design: .monospaced)
}
