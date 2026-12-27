//
//  ZenGlassButtonStyle.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 27/12/26.
//
//  The Liquid Glass button in the palette's colors.
//

import Foundation
import SwiftUI

/// A Liquid Glass button whose label has a color of the palette, muted while
/// the button is disabled: a glass button with a color of its own barely dims.
/// An icon in a circle needs a square frame, else the glass is an oval.
public struct ZenGlassButtonStyle: PrimitiveButtonStyle {
    /// The color of the label; `nil` is ``ZenPalette/textSecondary``.
    let color: Color?

    public func makeBody(configuration: Configuration) -> some View {
        ZenGlassButton(configuration: configuration, color: color)
    }
}

extension PrimitiveButtonStyle where Self == ZenGlassButtonStyle {
    /// Liquid Glass with the label in ``ZenPalette/textSecondary``.
    public static var zenGlass: ZenGlassButtonStyle { ZenGlassButtonStyle(color: nil) }

    /// Liquid Glass with the label in `color`.
    public static func zenGlass(_ color: Color) -> ZenGlassButtonStyle { ZenGlassButtonStyle(color: color) }
}

private struct ZenGlassButton: View {
    let configuration: PrimitiveButtonStyleConfiguration
    let color: Color?

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.zenPalette) private var palette

    var body: some View {
        Button(configuration)
            .buttonStyle(.glass)
            .foregroundStyle(isEnabled ? color ?? palette.textSecondary : palette.textMuted)
    }
}
