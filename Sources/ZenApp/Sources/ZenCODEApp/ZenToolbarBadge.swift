//
//  ZenToolbarBadge.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The unread-count badge of the toolbar's Chat and Artifacts buttons: what it
//  says (its text, its accessibility value, the help that mentions it), the
//  capsule itself, and the modifier that puts it over a button's icon.
//

import Foundation
import SwiftUI
import ZenAppTheme

/// What a toolbar button's badge says about the unread entries, apart from
/// the view: the one logic of the Chat and the Artifacts buttons.
enum ZenToolbarBadgeLogic {
    /// The most the badge counts: a larger number shows as `99+`.
    static let badgeLimit = 99

    /// The text of the badge: the number of unread entries, `99+` past
    /// ``badgeLimit``; `nil` at zero, when the badge does not show.
    static func badgeText(unreadCount: Int) -> String? {
        guard unreadCount > 0 else { return nil }
        return unreadCount > badgeLimit ? "\(badgeLimit)+" : "\(unreadCount)"
    }

    /// The accessibility value of the button: `N unread`; empty at zero.
    static func accessibilityValue(unreadCount: Int) -> String {
        unreadCount > 0 ? "\(unreadCount) unread" : ""
    }

    /// The help of the button: what a click does (`action`), then how many
    /// entries are unread, when some are.
    static func help(action: String, unreadCount: Int) -> String {
        guard unreadCount > 0 else { return action }
        return "\(action): \(unreadCount) unread"
    }
}

/// The count of the toolbar's badge: a capsule in the accent color with the
/// number in the surface color (the contrast the palette gives both
/// variants). Decorative: the button carries the count as its accessibility
/// value.
struct ZenUnreadCountBadge: View {
    let text: String

    @Environment(\.zenPalette) private var palette

    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .bold).monospacedDigit())
            .foregroundStyle(palette.surface)
            .padding(.horizontal, 4)
            .frame(minWidth: 14, minHeight: 14)
            .background(palette.accent, in: Capsule())
            .fixedSize()
            .accessibilityHidden(true)
    }
}

/// Puts the badge of `unreadCount` over the top trailing corner of what it
/// modifies (the icon of a toolbar button's label), hidden at zero. The
/// button itself carries the count as its accessibility value
/// (``ZenToolbarBadgeLogic/accessibilityValue(unreadCount:)``).
///
/// `.badge(_:)` is for list rows and tab items: it does nothing on a toolbar
/// button, so the badge is a small capsule over the icon's top corner, in the
/// palette's accent color, inside the button's bounds.
private struct ZenToolbarUnreadBadge: ViewModifier {
    let unreadCount: Int

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topTrailing) {
                if let text = ZenToolbarBadgeLogic.badgeText(unreadCount: unreadCount) {
                    ZenUnreadCountBadge(text: text)
                        .offset(x: 4, y: -4)
                }
            }
    }
}

extension View {
    /// The unread-count badge of a toolbar button over this view, the icon of
    /// its label (``ZenToolbarUnreadBadge``).
    func zenToolbarUnreadBadge(_ unreadCount: Int) -> some View {
        modifier(ZenToolbarUnreadBadge(unreadCount: unreadCount))
    }
}
