//
//  ZenChatToolbarButton.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The toolbar's Chat button: it shows and hides the shared-chat reader, as ⌃Y
//  and the Session menu do, and carries the messages not read yet as its
//  badge. It is the only signal of unread messages: the reader never opens by
//  itself.
//

import Foundation
import SwiftUI
import ZenAppSession

/// What the toolbar's Chat button says, apart from the view: the help after
/// what a click does, and the badge the toolbar shares with the Artifacts
/// button (``ZenToolbarBadgeLogic``).
enum ZenChatToolbarLogic {
    /// The help of the button: what a click does, after the Session menu's
    /// rule (``ZenSharedChatPanelLogic/menuTitle(isReaderOpen:selectedTab:)``:
    /// it hides the reader only when it is open in the conversation; from a
    /// sub-agent tab it shows the conversation with the reader open), then how
    /// many messages are unread, when some are.
    static func help(isReaderOpen: Bool, selectedTab: ZenWindowTab, unreadCount: Int) -> String {
        let action = ZenSharedChatPanelLogic.consumesReaderKeys(isReaderOpen: isReaderOpen, selectedTab: selectedTab)
            ? "Hide the chat reader (⌃Y)"
            : "Show the chat reader (⌃Y)"
        return ZenToolbarBadgeLogic.help(action: action, unreadCount: unreadCount)
    }
}

/// The toolbar button that shows and hides the shared-chat reader
/// (``ZenWindowSession/toggleSharedChatReader()``, the action of ⌃Y), with a
/// badge of the messages the operator did not read yet
/// (``ZenWindowSession/sharedChatUnreadCount``), hidden at zero. It reads
/// the count, whether the reader is open, and the selected tab in its own
/// body, so a message that changes none of them does not rebuild it, and the
/// badge updates with the reader closed and from a sub-agent tab too. Like
/// the Artifacts button it stays enabled while a turn runs: the chat is
/// always readable.
struct ZenChatToolbarButton: View {
    let session: ZenWindowSession

    var body: some View {
        let unreadCount = session.sharedChatUnreadCount
        Button {
            session.toggleSharedChatReader()
        } label: {
            Label("Chat", systemImage: "bubble.left.and.bubble.right")
                .zenToolbarUnreadBadge(unreadCount)
        }
        .help(ZenChatToolbarLogic.help(
            isReaderOpen: session.isSharedChatReaderOpen,
            selectedTab: session.selectedTab,
            unreadCount: unreadCount
        ))
        .accessibilityValue(Text(ZenToolbarBadgeLogic.accessibilityValue(unreadCount: unreadCount)))
    }
}
