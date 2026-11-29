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
