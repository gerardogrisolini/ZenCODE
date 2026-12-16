//
//  SharedChatReadingBufferTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The bounded history of the shared chat that the terminal's reader dock and
//  the app's reader share: what becomes unread, what opening and navigating
//  consume, and what an eviction or a hidden reader changes.
//

import Foundation
import Testing
@testable import ZenCODERuntime

@Suite
struct SharedChatReadingBufferTests {
    private static let operatorSender = AgentSharedChat.Participant(id: "operator", name: "Operator", kind: .operator)
    private static let coordinator = AgentSharedChat.Participant(id: "coordinator", name: "Coordinator", kind: .coordinator)
    private static let agent = AgentSharedChat.Participant(id: "agent-1", name: "Reviewer", kind: .agent)

    private static func message(
        from sender: AgentSharedChat.Participant,
        _ text: String = "text"
    ) -> AgentSharedChat.Message {
        AgentSharedChat.Message(roomID: "room", sender: sender, recipientIDs: [], text: text)
    }

    private static func messages(_ count: Int, from sender: AgentSharedChat.Participant) -> [AgentSharedChat.Message] {
        (0..<count).map { message(from: sender, "message \($0)") }
    }

    @Test("Messages are kept once per id, and the operator's own never become unread")
    func messagesAreDeduplicatedAndTheOperatorsAreNeverUnread() {
        var buffer = SharedChatReadingBuffer()
        let own = Self.message(from: Self.operatorSender)
        let reply = Self.message(from: Self.agent)

        #expect(buffer.append([own, reply, reply]).map(\.id) == [own.id, reply.id])
        #expect(buffer.append([own, reply]).isEmpty)
        #expect(buffer.messages.map(\.id) == [own.id, reply.id])
        #expect(buffer.unreadCount == 1)
    }

    @Test("Opening reads the first unread message alone, else shows the newest")
    func openingReadsTheFirstUnreadMessageAlone() {
        var buffer = SharedChatReadingBuffer()
        let first = Self.message(from: Self.coordinator)
        let own = Self.message(from: Self.operatorSender)
        let second = Self.message(from: Self.agent)
        buffer.append([first, own, second])

        buffer.openReader()
        #expect(buffer.isReaderOpen)
        #expect(buffer.selectedMessageID == first.id)
        #expect(buffer.unreadCount == 1)

        buffer.closeReader()
        #expect(buffer.selectedMessageID == nil)
        buffer.markRead()
        buffer.openReader()
        #expect(buffer.selectedMessageID == second.id)
        #expect(buffer.unreadCount == 0)
    }

    @Test("Selecting an unread message reads every message up to it, and moving back unreads nothing")
    func navigationReadsUpToTheSelectedMessage() {
        var buffer = SharedChatReadingBuffer()
        let batch = Self.messages(4, from: Self.agent)
        buffer.append(batch)
        buffer.openReader()
        #expect(buffer.selectedMessageID == batch[0].id)
        #expect(buffer.unreadCount == 3)

        buffer.navigate(.next)
        #expect(buffer.selectedMessageID == batch[1].id)
        #expect(buffer.unreadCount == 2)

        buffer.navigate(.last)
        #expect(buffer.selectedMessageID == batch[3].id)
        #expect(buffer.unreadCount == 0)

        buffer.navigate(.first)
        buffer.navigate(.previous)
        #expect(buffer.selectedMessageID == batch[0].id)
        #expect(buffer.unreadCount == 0)
    }

    @Test("An eviction drops the unread messages it removes, and an evicted selection moves to the newest")
    func anEvictionUpdatesTheUnreadMessagesAndTheSelection() {
        var buffer = SharedChatReadingBuffer()
        let capacity = AgentSharedChat.maximumRetainedMessagesPerRoom
        let batch = Self.messages(capacity, from: Self.agent)
        buffer.append(batch)
        #expect(buffer.unreadCount == capacity)

        let extra = Self.message(from: Self.coordinator)
        buffer.append([extra])
        #expect(buffer.messages.count == capacity)
        #expect(buffer.messages.first?.id == batch[1].id)
        #expect(buffer.unreadCount == capacity)

        buffer.openReader()
        #expect(buffer.selectedMessageID == batch[1].id)
        let more = Self.messages(2, from: Self.agent)
        buffer.append(more)
        #expect(buffer.selectedMessageID == more[1].id)
        #expect(buffer.unreadCount == 0)
    }

    @Test("A hidden reader follows the newest message without reading it")
    func aHiddenReaderConsumesNothing() {
        var buffer = SharedChatReadingBuffer()
        let capacity = AgentSharedChat.maximumRetainedMessagesPerRoom
        buffer.append(Self.messages(capacity, from: Self.agent))
        buffer.openReader()

        let arrivals = Self.messages(2, from: Self.agent)
        buffer.append(arrivals, isReaderVisible: false)
        #expect(buffer.selectedMessageID == arrivals[1].id)
        #expect(buffer.unreadCount == capacity)
    }
}
