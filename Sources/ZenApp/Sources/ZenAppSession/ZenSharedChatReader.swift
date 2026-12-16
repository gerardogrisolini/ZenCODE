//
//  ZenSharedChatReader.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The window's bounded history of the session's shared chat, read one
//  message at a time, as the terminal's reader dock does.
//

import Foundation
import ZenCODECore

/// The shared-chat messages of a window and what the operator read of them:
/// the reading buffer the terminal's reader dock keeps
/// (``SharedChatReadingBuffer``). Transient state of the window: never saved,
/// and reset with a new or loaded session.
public typealias ZenSharedChatReader = SharedChatReadingBuffer

extension SharedChatReadingBuffer {
    /// The title of the open reader's panel: `Chat · 0 messages` while it is
    /// open on nothing, `Chat · i/N` while it shows the `i`-th message.
    /// Unread messages are counted by the toolbar's Chat badge (``unreadCount``).
    public var headerText: String {
        guard !messages.isEmpty else {
            return "Chat · 0 messages"
        }
        let position = (selectedIndex ?? messages.count - 1) + 1
        return "Chat · \(position)/\(messages.count)"
    }

    /// Forgets every message and closes the reader.
    public mutating func reset() {
        self = SharedChatReadingBuffer()
    }
}
