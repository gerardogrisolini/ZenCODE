//
//  ZenToolbarBadgeTests.swift
//  ZenApp
//
//  The unread-count badge the toolbar's Chat and Artifacts buttons share: the
//  text of the badge (hidden at zero, `99+` past 99), its accessibility value,
//  the help that mentions the count, and that the badge lays out.
//

import AppKit
import Foundation
import SwiftUI
import Testing

@testable import ZenCODEApp

@Suite("Toolbar unread badge")
@MainActor
struct ZenToolbarBadgeTests {
    @Test("The badge shows the number of unread entries, and nothing at zero")
    func badgeText() {
        #expect(ZenToolbarBadgeLogic.badgeText(unreadCount: 0) == nil)
        #expect(ZenToolbarBadgeLogic.badgeText(unreadCount: -1) == nil)
        #expect(ZenToolbarBadgeLogic.badgeText(unreadCount: 1) == "1")
        #expect(ZenToolbarBadgeLogic.badgeText(unreadCount: 2) == "2")
        #expect(ZenToolbarBadgeLogic.badgeText(unreadCount: 99) == "99")
        #expect(ZenToolbarBadgeLogic.badgeText(unreadCount: 100) == "99+")
        #expect(ZenToolbarBadgeLogic.badgeText(unreadCount: 1_000) == "99+")
    }

    @Test("VoiceOver hears the exact count; at zero the button says nothing")
    func accessibilityValue() {
        #expect(ZenToolbarBadgeLogic.accessibilityValue(unreadCount: 0).isEmpty)
        #expect(ZenToolbarBadgeLogic.accessibilityValue(unreadCount: 1) == "1 unread")
        #expect(ZenToolbarBadgeLogic.accessibilityValue(unreadCount: 150) == "150 unread")
    }

    @Test("The help is the action, then the unread count when there is one")
    func help() {
        #expect(ZenToolbarBadgeLogic.help(action: "Do it", unreadCount: 0) == "Do it")
        #expect(ZenToolbarBadgeLogic.help(action: "Do it", unreadCount: -2) == "Do it")
        #expect(ZenToolbarBadgeLogic.help(action: "Do it", unreadCount: 4) == "Do it: 4 unread")
        // The exact count, not the badge's `99+`.
        #expect(ZenToolbarBadgeLogic.help(action: "Do it", unreadCount: 150) == "Do it: 150 unread")
    }

    @Test("The badge lays out in light and dark, from one digit to `99+`", arguments: [ColorScheme.light, .dark])
    func badgeLaysOut(scheme: ColorScheme) {
        var widths: [CGFloat] = []
        for text in ["1", "42", "99+"] {
            let host = NSHostingView(rootView: ZenUnreadCountBadge(text: text).environment(\.colorScheme, scheme))
            host.layoutSubtreeIfNeeded()
            let size = host.fittingSize
            #expect(size.height >= 14)
            #expect(size.width >= 14)
            widths.append(size.width)
        }
        // A longer text widens the capsule; one digit keeps it round.
        #expect(widths[0] <= widths[1])
        #expect(widths[1] <= widths[2])
    }

    @Test("A label with the badge over it lays out with and without a count", arguments: [0, 7, 120])
    func labelWithBadgeLaysOut(unreadCount: Int) {
        let host = NSHostingView(
            rootView: Label("Chat", systemImage: "bubble.left.and.bubble.right")
                .zenToolbarUnreadBadge(unreadCount)
        )
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        #expect(size.width > 0)
        #expect(size.height > 0)
    }
}
