//
//  ZenFieldFocus.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  The focus of a text field that a view around it may disable while the
//  field is edited.
//

import SwiftUI

extension View {
    /// `focused(_:)` for a text field that a `disabled(_:)` around it may
    /// reach while the field is edited (the composer, when a sub-agent tab
    /// covers the conversation): the field gives the focus up and takes no
    /// clicks, and AppKit's field stays enabled.
    ///
    /// Do not replace it with `focused(_:)`: the app can hang. SwiftUI disables
    /// AppKit's field inside its own update; AppKit ends the editing there and
    /// waits for the input method in a nested run loop, where SwiftUI can
    /// start to update again the views it is already updating, and may never
    /// return. Taking the focus away first is not enough either, as the field
    /// can take it back before it is disabled. A `FocusState` moves the focus
    /// outside the update.
    public func zenFieldFocused(_ focus: FocusState<Bool>.Binding) -> some View {
        modifier(ZenFieldFocus(focus: focus))
    }
}

/// The modifier of ``View/zenFieldFocused(_:)``.
private struct ZenFieldFocus: ViewModifier {
    /// The state the owner asks the focus with, so the last request wins when
    /// the field is enabled and disabled again in a moment.
    let focus: FocusState<Bool>.Binding

    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .focused(focus)
            .environment(\.isEnabled, true)
            .allowsHitTesting(isEnabled)
            .onChange(of: isEnabled, initial: true) { releaseIfDisabled() }
            // The Tab key still reaches the field.
            .onChange(of: focus.wrappedValue) { releaseIfDisabled() }
    }

    private func releaseIfDisabled() {
        if !isEnabled {
            focus.wrappedValue = false
        }
    }
}
