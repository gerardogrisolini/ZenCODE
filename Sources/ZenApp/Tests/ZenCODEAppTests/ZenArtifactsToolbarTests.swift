//
//  ZenArtifactsToolbarTests.swift
//  ZenApp
//
//  What the toolbar's Artifacts button says about the entries the operator
//  did not open yet: the text of the badge (hidden at zero, `99+` past 99),
//  its accessibility value, its help, and that the badge lays out.
//

import AppKit
import Foundation
import SwiftUI
import Testing

@testable import ZenCODEApp

@Suite("Artifacts toolbar button")
@MainActor
struct ZenArtifactsToolbarTests {
    @Test("The badge shows the number of unread entries, and nothing at zero")
    func badgeText() {
        #expect(ZenArtifactsToolbarLogic.badgeText(unreadCount: 0) == nil)
        #expect(ZenArtifactsToolbarLogic.badgeText(unreadCount: -1) == nil)
        #expect(ZenArtifactsToolbarLogic.badgeText(unreadCount: 1) == "1")
        #expect(ZenArtifactsToolbarLogic.badgeText(unreadCount: 2) == "2")
        #expect(ZenArtifactsToolbarLogic.badgeText(unreadCount: 99) == "99")
        #expect(ZenArtifactsToolbarLogic.badgeText(unreadCount: 100) == "99+")
        #expect(ZenArtifactsToolbarLogic.badgeText(unreadCount: 1_000) == "99+")
    }

    @Test("VoiceOver hears the exact count; at zero the button says nothing")
    func accessibilityValue() {
        #expect(ZenArtifactsToolbarLogic.accessibilityValue(unreadCount: 0).isEmpty)
        #expect(ZenArtifactsToolbarLogic.accessibilityValue(unreadCount: 1) == "1 unread")
        #expect(ZenArtifactsToolbarLogic.accessibilityValue(unreadCount: 150) == "150 unread")
    }

    @Test("The help says what a click does, then how many entries are unread")
    func help() {
        #expect(ZenArtifactsToolbarLogic.help(isPresented: false, unreadCount: 0)
            == "Show the artifacts sidebar (/artifacts)")
        #expect(ZenArtifactsToolbarLogic.help(isPresented: true, unreadCount: 0)
            == "Hide the artifacts sidebar (/artifacts)")
        #expect(ZenArtifactsToolbarLogic.help(isPresented: false, unreadCount: 3)
            == "Show the artifacts sidebar (/artifacts): 3 unread")
        #expect(ZenArtifactsToolbarLogic.help(isPresented: true, unreadCount: 1)
            == "Hide the artifacts sidebar (/artifacts): 1 unread")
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
}
