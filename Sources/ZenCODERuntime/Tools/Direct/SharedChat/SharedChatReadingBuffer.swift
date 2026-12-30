//
//  SharedChatReadingBuffer.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The bounded history of a room's shared chat, read one message at a time,
//  that the terminal's reader dock and the app's reader keep.
//

import Foundation

/// The shared-chat messages a reader keeps and what the operator read of them.
/// A value, reset together with the session it follows, and absent from every
/// session snapshot.
///
/// The history is bounded at ``capacity`` messages, each kept once per
/// `Message.id`, the oldest evicted first. Only the messages of the
/// coordinator and of the agents can be unread: the operator's own messages
/// stay in the history, already known to the human who wrote them, and must
/// never become unread merely because the observation stream replayed them.
/// The reader shows one message at a time (``selectedMessageID``): opening it
/// selects the first unread message, else the newest, and reads it; selecting
/// an unread message reads every message up to it; moving back never makes a
/// message unread again.
///
/// A session that guides others also keeps here the messages of their rooms,
/// each with the label it came with (``append(_:guidedRoute:isReaderVisible:)``).
public struct SharedChatReadingBuffer: Sendable, Equatable {
    /// The messages kept at most, the room's own bound.
    package static let capacity = AgentSharedChat.maximumRetainedMessagesPerRoom

    /// A move of the reader's selection, clamped to the history.
    public enum Navigation: Sendable, Equatable {
        /// The message before the selected one.
        case previous
        /// The message after the selected one.
        case next
        /// The oldest message kept.
        case first
        /// The newest message.
        case last
    }

    /// The messages kept, oldest first.
    public private(set) var messages: [AgentSharedChat.Message] = []
    /// The reader is open.
    public private(set) var isReaderOpen = false
    /// The message the open reader shows; `nil` while it is closed or there
    /// is nothing to show. An identity rather than an offset, so arrivals
    /// leave the selection in place while the history grows.
    private(set) var selectedMessageID: UUID?

    private var messageIDs: Set<UUID> = []
    private var unreadMessageIDs: Set<UUID> = []
    /// The labels of the messages of the guided sessions.
    private var guidedRoutes: [UUID: String] = [:]

    public init() {}

    /// The messages of the coordinator and the agents not read yet.
    public var unreadCount: Int {
        unreadMessageIDs.count
    }

    /// The messages of the session's own room: not those of guided sessions.
    public var roomMessages: [AgentSharedChat.Message] {
        messages.filter { guidedRoutes[$0.id] == nil }
    }

    /// The label of `message`: the one it came with from a guided session, else
    /// ``SharedChatMessageLabel/route(for:participantMap:timeZone:)``.
    public func route(
        for message: AgentSharedChat.Message,
        participantMap: [String: AgentSharedChat.Participant] = [:],
        timeZone: TimeZone = .current
    ) -> String {
        guidedRoutes[message.id]
            ?? SharedChatMessageLabel.route(for: message, participantMap: participantMap, timeZone: timeZone)
    }

    /// The position of ``selectedMessageID`` in ``messages``.
    public var selectedIndex: Int? {
        guard let selectedMessageID else { return nil }
        return messages.firstIndex { $0.id == selectedMessageID }
    }

    /// The message the reader should show when it opens: the first unread one,
    /// else the newest. Unread messages are a suffix of the non-operator
    /// history; operator messages may be interleaved.
    package var readerOpeningMessageID: UUID? {
        guard !messages.isEmpty else { return nil }
        return messages.first(where: { unreadMessageIDs.contains($0.id) })?.id
            ?? messages.last?.id
    }

    /// Opening shows (and therefore reads) only the first unread message. The
    /// remaining unread messages are read progressively as the operator
    /// advances through them.
    package var readerOpeningUnreadCount: Int {
        max(0, unreadMessageIDs.count - (unreadMessageIDs.isEmpty ? 0 : 1))
    }

    /// Keeps the messages not kept yet (one per `Message.id`), evicting the
    /// oldest beyond ``capacity``, and returns the ones newly kept, so a
    /// caller can skip refreshing an open reader for a replay.
    ///
    /// An open reader keeps its selection. When the selected message was
    /// evicted, the newest is selected and, if the reader is on screen, every
    /// message is read. `isReaderVisible` is `false` while an open reader is
    /// hidden (the terminal hides it under a `/subagent` or `/artifacts`
    /// panel): the selection still follows the newest message, but nothing is
    /// read, so every arrival stays unread until the operator sees it.
    @discardableResult
    public mutating func append(
        _ newMessages: [AgentSharedChat.Message],
        isReaderVisible: Bool = true
    ) -> [AgentSharedChat.Message] {
        let appended = newMessages.filter { messageIDs.insert($0.id).inserted }
        guard !appended.isEmpty else { return [] }
        messages.append(contentsOf: appended)
        if messages.count > Self.capacity {
            let evicted = messages.prefix(messages.count - Self.capacity).map(\.id)
            messages.removeFirst(evicted.count)
            messageIDs.subtract(evicted)
            unreadMessageIDs.subtract(evicted)
            for id in evicted {
                guidedRoutes[id] = nil
            }
        }
        let retained = appended.filter { messageIDs.contains($0.id) }
        unreadMessageIDs.formUnion(retained.filter { $0.sender.kind != .operator }.map(\.id))
        if isReaderOpen, selectedIndex == nil {
            selectedMessageID = messages.last?.id
            if isReaderVisible {
                markRead()
            }
        }
        return retained
    }

    /// Keeps a message of the shared chat of a guided session, to be shown with
    /// `guidedRoute`, as ``append(_:isReaderVisible:)`` keeps those of the own
    /// room; `false` when it was kept already.
    @discardableResult
    public mutating func append(
        _ message: AgentSharedChat.Message,
        guidedRoute: String,
        isReaderVisible: Bool = true
    ) -> Bool {
        guard !append([message], isReaderVisible: isReaderVisible).isEmpty else { return false }
        guidedRoutes[message.id] = guidedRoute
        return true
    }

    /// Keeps only the messages of the guided sessions, with what was read of
    /// them, and closes the reader: for a room that is observed again, which
    /// sends its own messages once more, while those of the guided sessions do
    /// not come back.
    public mutating func keepOnlyGuidedMessages() {
        messages.removeAll { guidedRoutes[$0.id] == nil }
        messageIDs = Set(messages.map(\.id))
        unreadMessageIDs.formIntersection(messageIDs)
        closeReader()
    }

    /// Opens the reader on the first unread message, else on the newest, and
    /// reads that message alone.
    public mutating func openReader() {
        isReaderOpen = true
        selectedMessageID = readerOpeningMessageID
        if let selectedMessageID {
            unreadMessageIDs.remove(selectedMessageID)
        }
    }

    /// Closes the reader; nothing is selected.
    public mutating func closeReader() {
        isReaderOpen = false
        selectedMessageID = nil
    }

    /// Reads every message.
    package mutating func markRead() {
        unreadMessageIDs.removeAll(keepingCapacity: true)
    }

    /// Moves the open reader's selection, clamped to the history. Selecting
    /// an unread message reads every message up to and including it; moving
    /// back never makes a message unread again. The operator's own messages
    /// are not in the unread set, so interleaved ones neither consume nor
    /// create unread state.
    public mutating func navigate(_ navigation: Navigation) {
        guard isReaderOpen, !messages.isEmpty else { return }
        let currentIndex = selectedIndex ?? (messages.count - 1)
        let targetIndex = switch navigation {
        case .previous: max(0, currentIndex - 1)
        case .next: min(messages.count - 1, currentIndex + 1)
        case .first: 0
        case .last: messages.count - 1
        }
        let target = messages[targetIndex].id
        selectedMessageID = target
        guard unreadMessageIDs.contains(target) else { return }
        unreadMessageIDs.subtract(messages.prefix(through: targetIndex).map(\.id))
    }
}
