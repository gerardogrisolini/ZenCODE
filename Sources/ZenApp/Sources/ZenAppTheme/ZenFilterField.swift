//
//  ZenFilterField.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 28/12/26.
//
//  The text field of the filters, with a dark gray placeholder.
//

import Foundation
import SwiftUI

/// The text field that filters a list, without the glyph and the glass around
/// it. It draws its own placeholder: SwiftUI ignores the style of a `prompt`
/// in an app linked with the macOS 26 SDK, as this one is, and shows it nearly
/// as light as typed text.
public struct ZenFilterField: View {
    /// The name of the field for the accessibility clients.
    let title: String
    /// What the empty field shows.
    let placeholder: String
    @Binding var text: String

    @Environment(\.zenPalette) private var palette

    public init(_ title: String, placeholder: String, text: Binding<String>) {
        self.title = title
        self.placeholder = placeholder
        _text = text
    }

    public var body: some View {
        // Without a prompt the title would be the placeholder.
        TextField(title, text: $text, prompt: Text(verbatim: ""))
            .textFieldStyle(.plain)
            .accessibilityLabel(title)
            .overlay(alignment: .leading) {
                if text.isEmpty {
                    Text(placeholder)
                        .foregroundStyle(palette.textMuted.opacity(0.5))
                        .lineLimit(1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .font(ZenFonts.text)
    }
}
