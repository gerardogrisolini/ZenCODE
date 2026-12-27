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

/// The fonts of the conversation (transcript, cards, shared chat, composer)
/// and of the other monospaced parts of the app: one size for the text and a
/// slightly smaller one for what accompanies it.
public enum ZenFonts {
    /// The default text (12 points).
    public static let mono: Font = .system(.callout, design: .monospaced)
    /// Secondary text: hints, labels, counters, badges (11 points).
    public static let monoSmall: Font = .system(.subheadline, design: .monospaced)
}
