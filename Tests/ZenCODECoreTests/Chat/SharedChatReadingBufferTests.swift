//
//  SharedChatReadingBufferTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/12/26.
//
//  What the reader of a guiding session keeps of the shared chats.
//

import Testing
@testable import ZenCODERuntime

@Suite
struct SharedChatReadingBufferTests {
    @Test
    func aRoomObservedAgainKeepsTheMessagesOfTheGuidedSessions() {
        let worker = AgentSharedChat.Participant(id: "a1", name: "Worker", kind: .agent)
        let own = AgentSharedChat.Message(roomID: "own", sender: worker, recipientIDs: [], text: "Here.")
        let read = AgentSharedChat.Message(roomID: "guided", sender: worker, recipientIDs: [], text: "First.")
        let unread = AgentSharedChat.Message(roomID: "guided", sender: worker, recipientIDs: [], text: "Second.")
        var buffer = SharedChatReadingBuffer()
        buffer.append(read, guidedRoute: "Worker → Operator [website]")
        buffer.openReader()
        buffer.append([own])
        buffer.append(unread, guidedRoute: "Worker → Coordinator [website]")
        #expect(buffer.roomMessages == [own])

        buffer.keepOnlyGuidedMessages()

        #expect(!buffer.isReaderOpen)
        #expect(buffer.messages == [read, unread])
        #expect(buffer.unreadCount == 1)
        #expect(buffer.route(for: unread) == "Worker → Coordinator [website]")
        // The room sends its own messages once more.
        buffer.append([own])
        #expect(buffer.roomMessages == [own])
        #expect(buffer.unreadCount == 2)
    }
}
