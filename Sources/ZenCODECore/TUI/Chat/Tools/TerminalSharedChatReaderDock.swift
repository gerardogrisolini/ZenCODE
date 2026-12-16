//
//  TerminalSharedChatReaderDock.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ZenCODERuntime

extension SharedChatReadingBuffer {
    /// Applies a reader action to the open reader's selection: the message
    /// moves are the shared buffer's, and scrolling within a message
    /// intentionally changes nothing here (only the status bar's view of the
    /// message scrolls, and the read marker stays where it is).
    mutating func navigate(_ action: TerminalSharedChatReaderAction) {
        switch action {
        case .previousMessage:
            navigate(.previous)
        case .nextMessage:
            navigate(.next)
        case .firstMessage:
            navigate(.first)
        case .lastMessage:
            navigate(.last)
        case .scrollUp, .scrollDown, .pageUp, .pageDown:
            return
        }
    }
}

struct TerminalSharedChatReaderEntry: Sendable, Equatable {
    let id: UUID
    let route: String
    let text: String
    /// Whether this entry is eligible for the reader's unread boundary. The
    /// default keeps manually-created layout fixtures backward compatible.
    let countsTowardUnread: Bool

    init(id: UUID, route: String, text: String, countsTowardUnread: Bool = true) {
        self.id = id
        self.route = route
        self.text = text
        self.countsTowardUnread = countsTowardUnread
    }

    init(message: AgentSharedChat.Message, participantMap: [String: AgentSharedChat.Participant]) {
        id = message.id
        route = TerminalChat.sharedChatIncomingCardRoute(for: message, participantMap: participantMap)
        text = message.text
        countsTowardUnread = message.sender.kind != .operator
    }
}

/// Pure layout/state model for the open reader. Terminal drawing stays in
/// `TerminalStatusBar`; this type makes selection, wrapping and scrolling
/// deterministic and independent of TTY ownership. A value of this type exists
/// only while the reader is open: closing it removes the dock, which draws
/// nothing and reserves no row.
struct TerminalSharedChatReaderDock: Sendable, Equatable {
    var entries: [TerminalSharedChatReaderEntry] = []
    var selectedIndex = 0
    var scrollOffset = 0
    var unreadCount = 0

    enum Selection: Sendable, Equatable {
        /// Keep the entry the operator is reading when it remains retained.
        case preserve
        /// Apply an explicit reader selection (used when opening the reader).
        case message(UUID?)
    }

    mutating func replace(
        entries: [TerminalSharedChatReaderEntry],
        unreadCount: Int,
        selection: Selection = .preserve
    ) {
        let selectedID = self.entries.indices.contains(selectedIndex) ? self.entries[selectedIndex].id : nil
        self.entries = Array(entries.suffix(SharedChatReadingBuffer.capacity))
        let eligibleCount = self.entries.reduce(into: 0) { count, entry in
            if entry.countsTowardUnread { count += 1 }
        }
        self.unreadCount = min(eligibleCount, max(0, unreadCount))
        let requestedID: UUID?
        let isExplicitSelection: Bool
        switch selection {
        case .preserve:
            requestedID = selectedID
            isExplicitSelection = false
        case let .message(id):
            requestedID = id
            isExplicitSelection = true
        }
        if let requestedID, let index = self.entries.firstIndex(where: { $0.id == requestedID }) {
            selectedIndex = index
            // A programmatic selection is a navigation action just like the
            // arrow keys, even when it names the already-selected entry.
            // Live `.preserve` refreshes, on the other hand, leave the reader
            // exactly where the operator was scrolling.
            if isExplicitSelection {
                scrollOffset = 0
            }
        } else {
            selectedIndex = max(0, self.entries.count - 1)
            scrollOffset = 0
        }
        clamp(viewportRows: 1, width: 1)
    }

    mutating func navigate(_ action: TerminalSharedChatReaderAction, viewportRows: Int, width: Int) {
        guard !entries.isEmpty else { return }
        switch action {
        case .previousMessage: selectedIndex = max(0, selectedIndex - 1); scrollOffset = 0
        case .nextMessage: selectedIndex = min(entries.count - 1, selectedIndex + 1); scrollOffset = 0
        case .firstMessage: selectedIndex = 0; scrollOffset = 0
        case .lastMessage: selectedIndex = entries.count - 1; scrollOffset = 0
        case .scrollUp: scrollOffset -= 1
        case .scrollDown: scrollOffset += 1
        case .pageUp: scrollOffset -= max(1, viewportRows)
        case .pageDown: scrollOffset += max(1, viewportRows)
        }
        clamp(viewportRows: viewportRows, width: width)
        // Message navigation through the unread suffix advances the read
        // boundary. Keep
        // this local to the pure dock model so callers that only drive the
        // status bar still get the same marker semantics as the input loop.
        switch action {
        case .previousMessage, .nextMessage, .firstMessage, .lastMessage:
            let eligibleIndices = entries.indices.filter { entries[$0].countsTowardUnread }
            guard let eligiblePosition = eligibleIndices.firstIndex(of: selectedIndex) else {
                return
            }
            let firstUnreadPosition = eligibleIndices.count - unreadCount
            if eligiblePosition >= firstUnreadPosition {
                unreadCount = eligibleIndices.count - eligiblePosition - 1
            }
        case .scrollUp, .scrollDown, .pageUp, .pageDown:
            break
        }
    }

    func rows(width: Int) -> [String] {
        guard entries.indices.contains(selectedIndex) else { return [] }
        let entry = entries[selectedIndex]
        let route = TerminalChat.sharedChatTerminalSafeText(entry.route).replacingOccurrences(of: "\n", with: " ")
        return ["Author: \(route)"]
            + TerminalChat.sharedChatWrappedRows(TerminalChat.sharedChatTerminalSafeText(entry.text), width: max(1, width))
            + [""]
    }

    mutating func clamp(viewportRows: Int, width: Int) {
        selectedIndex = min(max(0, selectedIndex), max(0, entries.count - 1))
        let maximum = max(0, rows(width: width).count - max(1, viewportRows))
        scrollOffset = min(max(0, scrollOffset), maximum)
    }
}

public enum TerminalSharedChatReaderAction: Sendable, Equatable {
    case previousMessage, nextMessage, firstMessage, lastMessage
    case scrollUp, scrollDown, pageUp, pageDown
}
