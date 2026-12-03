//
//  ZenArtifactsToolbarTests.swift
//  ZenApp
//
//  What the toolbar's Artifacts button says about the entries the operator
//  did not open yet: its help, over the badge logic the toolbar shares with
//  the Chat button (ZenToolbarBadgeTests).
//

import Foundation
import Testing

@testable import ZenCODEApp

@Suite("Artifacts toolbar button")
@MainActor
struct ZenArtifactsToolbarTests {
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
}
