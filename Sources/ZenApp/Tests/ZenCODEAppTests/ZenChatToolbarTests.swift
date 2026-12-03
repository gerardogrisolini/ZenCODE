//
//  ZenChatToolbarTests.swift
//  ZenApp
//
//  What the toolbar's Chat button says: its help follows the Session menu's
//  rule (it hides the reader only when it is open in the conversation) and
//  mentions the messages not read yet; its badge is the toolbar's.
//

import Foundation
import Testing
import ZenAppSession

@testable import ZenCODEApp

@Suite("Chat toolbar button")
struct ZenChatToolbarTests {
    @Test("The help says what a click does, after the open reader and the tab")
    func helpFollowsTheAction() {
        #expect(ZenChatToolbarLogic.help(isReaderOpen: false, selectedTab: .chat, unreadCount: 0)
            == "Show the chat reader (⌃Y)")
        #expect(ZenChatToolbarLogic.help(isReaderOpen: true, selectedTab: .chat, unreadCount: 0)
            == "Hide the chat reader (⌃Y)")
    }

    @Test("From a sub-agent tab a click shows the conversation with the reader open, even if the reader is open")
    func helpFromASubAgentTab() {
        let tab = ZenWindowTab.subAgent("agent-1")
        #expect(ZenChatToolbarLogic.help(isReaderOpen: false, selectedTab: tab, unreadCount: 0)
            == "Show the chat reader (⌃Y)")
        #expect(ZenChatToolbarLogic.help(isReaderOpen: true, selectedTab: tab, unreadCount: 0)
            == "Show the chat reader (⌃Y)")
    }

    @Test("The help adds how many messages are unread, when some are")
    func helpMentionsTheUnreadCount() {
        #expect(ZenChatToolbarLogic.help(isReaderOpen: false, selectedTab: .chat, unreadCount: 3)
            == "Show the chat reader (⌃Y): 3 unread")
        #expect(ZenChatToolbarLogic.help(isReaderOpen: true, selectedTab: .chat, unreadCount: 1)
            == "Hide the chat reader (⌃Y): 1 unread")
        #expect(ZenChatToolbarLogic.help(isReaderOpen: false, selectedTab: .subAgent("agent-1"), unreadCount: 2)
            == "Show the chat reader (⌃Y): 2 unread")
    }

    @Test("The help agrees with the Session menu item on what a click does")
    func helpAgreesWithTheMenu() {
        let tabs: [ZenWindowTab] = [.chat, .subAgent("agent-1")]
        for tab in tabs {
            for isOpen in [false, true] {
                let hides = ZenSharedChatPanelLogic.menuTitle(isReaderOpen: isOpen, selectedTab: tab) == "Hide Chat Reader"
                let help = ZenChatToolbarLogic.help(isReaderOpen: isOpen, selectedTab: tab, unreadCount: 0)
                #expect(help.hasPrefix(hides ? "Hide" : "Show"))
            }
        }
    }

    @Test("The badge and the accessibility value are the toolbar's")
    func badgeIsTheToolbars() {
        #expect(ZenToolbarBadgeLogic.badgeText(unreadCount: 0) == nil)
        #expect(ZenToolbarBadgeLogic.badgeText(unreadCount: 5) == "5")
        #expect(ZenToolbarBadgeLogic.badgeText(unreadCount: 100) == "99+")
        #expect(ZenToolbarBadgeLogic.accessibilityValue(unreadCount: 5) == "5 unread")
    }
}
