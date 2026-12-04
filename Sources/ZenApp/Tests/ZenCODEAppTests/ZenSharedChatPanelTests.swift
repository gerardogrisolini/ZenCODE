//
//  ZenSharedChatPanelTests.swift
//  ZenApp
//
//  The pure logic of the shared-chat panel: what it shows for each state of
//  the reader (titles, hints, author row, inert text, ‹ › at the ends), the
//  window's reader keys (consumed only while the reader is open in the
//  conversation), the Session menu title, and the line scroll of the message.
//

import Foundation
import Testing
import ZenAppControls
import ZenAppSession
import ZenCODECore

@testable import ZenCODEApp

// MARK: - Fixtures

private let roomID = "zen-panel-room"
private let operatorID = "operator:\(roomID)"
private let utc = TimeZone.gmt
/// 18:05:09 UTC.
private let sentAt = Date(timeIntervalSince1970: 65_109)

private let worker = AgentSharedChat.Participant(
    id: "agent-1",
    name: "Worker",
    kind: .agent,
    joinedAt: Date(timeIntervalSinceReferenceDate: 0)
)
private let reviewer = AgentSharedChat.Participant(
    id: "agent-2",
    name: "Reviewer",
    kind: .agent,
    joinedAt: Date(timeIntervalSinceReferenceDate: 0)
)
private let human = AgentSharedChat.Participant(
    id: operatorID,
    name: "Operator",
    kind: .operator,
    joinedAt: Date(timeIntervalSinceReferenceDate: 0)
)

/// The encoded shape of `AgentSharedChat.Message`, whose memberwise
/// initializer is internal to the core.
private struct MessageFixture: Encodable {
    let id: UUID
    let roomID: String
    let sender: AgentSharedChat.Participant
    let recipientIDs: [String]
    let text: String
    let sentAt: Date
}

private func message(
    _ text: String,
    from sender: AgentSharedChat.Participant = worker,
    to recipients: [String] = [operatorID]
) throws -> AgentSharedChat.Message {
    let fixture = MessageFixture(
        id: UUID(),
        roomID: roomID,
        sender: sender,
        recipientIDs: recipients,
        text: text,
        sentAt: sentAt
    )
    return try JSONDecoder().decode(AgentSharedChat.Message.self, from: JSONEncoder().encode(fixture))
}

private func reader(_ messages: [AgentSharedChat.Message], open: Bool = false) -> ZenSharedChatReader {
    var reader = ZenSharedChatReader()
    reader.append(messages)
    if open {
        reader.openReader()
    }
    return reader
}

private func state(_ reader: ZenSharedChatReader) -> ZenSharedChatPanelState {
    ZenSharedChatPanelLogic.state(for: reader, participants: [:], timeZone: utc)
}

private func shown(_ state: ZenSharedChatPanelState) -> ZenSharedChatPanelMessage? {
    guard case let .message(message) = state else { return nil }
    return message
}

// MARK: - States

@Suite("Shared-chat panel states")
struct ZenSharedChatPanelStateTests {
    @Test("A closed reader shows nothing, with messages unread or not, and with none")
    func closedReaderIsHidden() throws {
        #expect(state(ZenSharedChatReader()) == .hidden)

        let unread = reader([try message("First"), try message("Second")])
        #expect(!unread.isReaderOpen)
        #expect(unread.unreadCount == 2)
        #expect(state(unread) == .hidden)

        // Read, then closed again: still nothing.
        var closed = unread
        closed.openReader()
        closed.navigate(.last)
        closed.closeReader()
        #expect(closed.unreadCount == 0)
        #expect(state(closed) == .hidden)
    }

    @Test("A message that arrives while the reader is closed leaves the panel hidden")
    func arrivalDoesNotShowThePanel() throws {
        var closed = ZenSharedChatReader()
        closed.append([try message("Early")])
        closed.openReader()
        closed.closeReader()
        #expect(state(closed) == .hidden)

        closed.append([try message("Late", from: reviewer)])
        #expect(closed.unreadCount == 1)
        #expect(!closed.isReaderOpen)
        #expect(state(closed) == .hidden)
    }

    @Test("An open reader on an empty history shows its title and the close hint")
    func openOnNothing() {
        var empty = ZenSharedChatReader()
        empty.openReader()
        let panel = state(empty)
        #expect(panel == .empty(header: "Chat · 0 messages"))
        #expect(ZenSharedChatPanelLogic.header(for: panel) == "Chat · 0 messages")
        #expect(ZenSharedChatPanelLogic.hint(for: panel) == "⌃Y close")
        #expect(ZenSharedChatPanelLogic.footer(for: panel) == nil)
    }

    @Test("An open reader shows the selected message and its position without duplicating the unread count")
    func openOnMessages() throws {
        let open = reader([try message("First"), try message("Second", from: reviewer)], open: true)
        let current = try #require(shown(state(open)))
        // Opening selected the first unread message and read it.
        #expect(open.unreadCount == 1)
        #expect(current.header == "Chat · 1/2")
        #expect(current.text == "First")
        #expect(current.author.hasPrefix("Author: "))
        #expect(!current.canShowPrevious)
        #expect(current.canShowNext)
        #expect(ZenSharedChatPanelLogic.header(for: .message(current)) == "Chat · 1/2")
        #expect(ZenSharedChatPanelLogic.hint(for: .message(current)) == "⌃Y close")
        #expect(ZenSharedChatPanelLogic.footer(for: .message(current)) == ZenSharedChatPanelLogic.readerKeysFooter)
    }

    @Test("The reader's ‹ and › are enabled by the neighbours of the message shown")
    func neighbours() throws {
        var open = reader([try message("A"), try message("B"), try message("C")], open: true)
        open.navigate(.next)
        let middle = try #require(shown(state(open)))
        #expect(middle.text == "B")
        #expect(middle.canShowPrevious)
        #expect(middle.canShowNext)

        open.navigate(.last)
        let last = try #require(shown(state(open)))
        #expect(last.text == "C")
        #expect(open.unreadCount == 0)
        #expect(last.header == "Chat · 3/3")
        #expect(last.canShowPrevious)
        #expect(!last.canShowNext)
    }

    @Test("Closing the reader hides the panel again, and reopening shows the message")
    func closeAndReopen() throws {
        var open = reader([try message("Only")], open: true)
        #expect(shown(state(open))?.text == "Only")
        open.closeReader()
        #expect(state(open) == .hidden)
        open.openReader()
        #expect(shown(state(open))?.text == "Only")
    }

    @Test("The hidden panel has no title, hint, or footer")
    func hiddenHasNoText() {
        #expect(ZenSharedChatPanelLogic.header(for: .hidden) == nil)
        #expect(ZenSharedChatPanelLogic.hint(for: .hidden) == nil)
        #expect(ZenSharedChatPanelLogic.footer(for: .hidden) == nil)
    }
}

// MARK: - Keys

@Suite("Shared-chat reader keys")
@MainActor
struct ZenSharedChatReaderKeyTests {
    private let keys: [ZenReaderKey] = [
        .previousMessage, .nextMessage, .firstMessage, .lastMessage, .scrollUp, .scrollDown,
    ]


    @Test("the window's handler consumes the keys while the reader is open in the conversation and performs them")
    func consumedWhileOpen() {
        var navigations: [ZenSharedChatReader.Navigation] = []
        var scrolls: [ZenSharedChatScrollDirection] = []
        let consumed = keys.map { key in
            ZenSharedChatPanelLogic.handle(
                key,
                isReaderOpen: true,
                selectedTab: .chat,
                navigate: { navigations.append($0) },
                scroll: { scrolls.append($0) }
            )
        }
        #expect(consumed == Array(repeating: true, count: keys.count))
        #expect(navigations == [.previous, .next, .first, .last])
        #expect(scrolls == [.up, .down])
    }


}

// MARK: - Menu

@Suite("Chat reader menu item")
struct ZenSharedChatMenuTitleTests {
}

// MARK: - Scroll

@Suite("Shared-chat message scroll")
struct ZenSharedChatScrollTests {


}
