//
//  ACPSharedChatPresentationTests.swift
//  ZenCODE
//
//  The live shared chat of a session on the ACP wire: each message the room's
//  transcript holds, sent after the session started, is one `agent_message_chunk`
//  of its own (`💬 **<route label>**` and the text), presented once, after a
//  tool of the session's agent or of a delegated agent completes, while a
//  prompt runs, and when it ends. The bridge only reads the transcript: it
//  never drains a mailbox.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct ACPSharedChatPresentationTests {
    private static let worker = AgentSharedChat.Participant(id: "worker-1", name: "Worker", kind: .agent)
    private static let reviewer = AgentSharedChat.Participant(id: "reviewer-1", name: "Reviewer", kind: .agent)

    private static func message(
        _ text: String,
        from sender: AgentSharedChat.Participant = worker,
        to recipients: [String],
        room: String
    ) -> AgentSharedChat.Message {
        AgentSharedChat.Message(roomID: room, sender: sender, recipientIDs: recipients, text: text)
    }

    /// The text of the `agent_message_chunk` a message is presented as.
    private static func chunkText(
        _ message: AgentSharedChat.Message,
        participants: [AgentSharedChat.Participant] = []
    ) -> String {
        let map = Dictionary(participants.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let route = SharedChatMessageLabel.route(for: message, participantMap: map)
        return "\n\n💬 **\(route)**\n\n\(message.text)\n"
    }

    private static func sharedChatTexts(_ wire: ACPPresentationWire) -> [String] {
        wire.messageTexts().filter { $0.contains("💬") }
    }

    private static let pwdCall = presentedToolCall(
        id: "pwd-1", name: "local.pwd", argumentsObject: [:], argumentsJSON: "{}"
    )
    private static let pwdResult = DirectAgentToolResult(output: "/workspace", summary: "/workspace")

    // MARK: - After a tool completes

    /// A message the room received while a tool of the session's agent ran is
    /// presented once, as a message of its own, after the call it was sent
    /// during and before the reply of the prompt; a later tool completion does
    /// not present it again. The completion that read it presents it, or the
    /// periodic read of the running prompt presents it first.
    @Test
    func aMessageSentDuringAToolCallIsPresentedOnceAfterThatCallStarted() async throws {
        try await ACPPresentationFixture.withHarness { harness in
            let coordinator = AgentSharedChat.coordinatorID(for: harness.sessionID)
            let message = Self.message("The build is green.", to: [coordinator], room: harness.sessionID)
            let backend = harness.backend
            let second = presentedToolCall(id: "pwd-2", name: "local.pwd", argumentsObject: [:], argumentsJSON: "{}")
            await backend.setScript { turn in
                await turn.onEvent(.toolCallStarted(Self.pwdCall))
                await backend.appendSharedChatMessage(message)
                await turn.onEvent(.toolCallCompleted(Self.pwdCall, Self.pwdResult))
                await turn.onEvent(.toolCallStarted(second))
                await turn.onEvent(.toolCallCompleted(second, Self.pwdResult))
            }
            try await harness.prompt()

            let expected = Self.chunkText(message)
            #expect(expected.hasPrefix("\n\n💬 **Worker ["))
            #expect(expected.hasSuffix("] → Coordinator**\n\nThe build is green.\n"))
            let timeline = harness.output.timeline()
            #expect(timeline.filter { $0.contains("💬") } == ["message:" + expected])
            // The completion that read it presents it, or the periodic read of
            // the running prompt presents it first: either way it follows the
            // call it was sent during and precedes the reply of the prompt.
            let call = try #require(timeline.firstIndex(of: "tool_call:pwd-1"))
            let chat = try #require(timeline.firstIndex { $0.contains("💬") })
            let reply = try #require(timeline.firstIndex(of: "result:end_turn"))
            #expect(call < chat)
            #expect(chat < reply)
        }
    }

    /// A message of the room is a message of its own: it ends the text the
    /// model was streaming, and the text the model writes after it is another
    /// message.
    @Test
    func aSharedChatMessageIsAMessageOfItsOwn() async throws {
        try await ACPPresentationFixture.withHarness { harness in
            let message = Self.message("Ready.", to: [AgentSharedChat.coordinatorID(for: harness.sessionID)], room: harness.sessionID)
            let backend = harness.backend
            await backend.setScript { turn in
                await turn.onEvent(.content("thinking aloud"))
                await backend.appendSharedChatMessage(message)
                await turn.onEvent(.toolCallCompleted(Self.pwdCall, Self.pwdResult))
            }
            try await harness.prompt()

            #expect(harness.output.messageTexts() == ["thinking aloud", Self.chunkText(message), "root text"])
            let ids = harness.output.messageChunks().compactMap { $0.objectValue?["messageId"]?.acpStringValue }
            #expect(ids.count == 3)
            #expect(Set(ids).count == 3)
        }
    }

    // MARK: - When the prompt ends, and while it runs

    /// A message no tool completion follows is presented when the prompt
    /// ends, before the reply of the prompt.
    @Test
    func aMessageNoToolCompletionFollowsIsPresentedWhenThePromptEnds() async throws {
        try await ACPPresentationFixture.withHarness { harness in
            let message = Self.message("Done.", to: [AgentSharedChat.coordinatorID(for: harness.sessionID)], room: harness.sessionID)
            let backend = harness.backend
            await backend.setScript { _ in
                await backend.appendSharedChatMessage(message)
            }
            try await harness.prompt()

            let timeline = harness.output.timeline()
            #expect(timeline.filter { $0.contains("💬") } == ["message:" + Self.chunkText(message)])
            let chat = try #require(timeline.firstIndex { $0.contains("💬") })
            let reply = try #require(timeline.firstIndex(of: "result:end_turn"))
            #expect(chat < reply)
        }
    }

    /// A message that no tool completion follows reaches the client while the
    /// prompt still runs (a reply a delegated agent waits on): the room is
    /// read periodically.
    @Test
    func aMessageIsPresentedWhileThePromptStillRuns() async throws {
        try await ACPPresentationFixture.withHarness { harness in
            let message = Self.message("Waiting for you.", to: [AgentSharedChat.coordinatorID(for: harness.sessionID)], room: harness.sessionID)
            let backend = harness.backend
            let output = harness.output
            let seenWhileRunning = ACPPresentationBox(false)
            await backend.setScript { _ in
                await backend.appendSharedChatMessage(message)
                seenWhileRunning.set(await output.wait { !Self.sharedChatTexts($0).isEmpty })
            }
            try await harness.prompt()

            #expect(seenWhileRunning.get())
            // The read at the end of the prompt does not present it again.
            #expect(Self.sharedChatTexts(harness.output) == [Self.chunkText(message)])
        }
    }

    // MARK: - Once, in order, with names

    /// Several messages are presented in the order the room keeps them, each
    /// as a message of its own, with the route label of the room: a direct
    /// recipient is named after the room's participants.
    @Test
    func severalMessagesArePresentedInTheOrderOfTheRoomEachWithItsOwnID() async throws {
        try await ACPPresentationFixture.withHarness { harness in
            let coordinator = AgentSharedChat.coordinatorID(for: harness.sessionID)
            let first = Self.message("Done with the build.", from: Self.worker, to: [coordinator], room: harness.sessionID)
            let second = Self.message("Review it.", from: Self.worker, to: [Self.reviewer.id], room: harness.sessionID)
            let third = Self.message("Everyone: lunch.", from: Self.reviewer, to: [coordinator, Self.worker.id], room: harness.sessionID)
            let messages = [first, second, third]
            let participants = [Self.worker, Self.reviewer]
            let backend = harness.backend
            await backend.setSharedChat(messages: [], participants: participants)
            await backend.setScript { turn in
                for message in messages {
                    await backend.appendSharedChatMessage(message)
                }
                await turn.onEvent(.toolCallCompleted(Self.pwdCall, Self.pwdResult))
            }
            try await harness.prompt()

            let expected = messages.map { Self.chunkText($0, participants: participants) }
            #expect(Self.sharedChatTexts(harness.output) == expected)
            #expect(expected[1].contains("→ Reviewer**"))
            #expect(expected[2].contains("→ Coordinator**"))
            let ids = harness.output.messageChunks().filter {
                $0.objectValue?["content"]?.objectValue?["text"]?.acpStringValue?.contains("💬") == true
            }.compactMap { $0.objectValue?["messageId"]?.acpStringValue }
            #expect(ids.count == 3)
            #expect(Set(ids).count == 3)
        }
    }

    /// A message is presented once for the whole incarnation of the session,
    /// not once per prompt.
    @Test
    func aMessageIsNotPresentedAgainByTheNextPrompt() async throws {
        try await ACPPresentationFixture.withHarness { harness in
            let message = Self.message("Once.", to: [AgentSharedChat.coordinatorID(for: harness.sessionID)], room: harness.sessionID)
            let backend = harness.backend
            await backend.setScript { turn in
                await backend.appendSharedChatMessage(message)
                await turn.onEvent(.toolCallCompleted(Self.pwdCall, Self.pwdResult))
            }
            try await harness.prompt("first", id: 2)
            await backend.setScript { turn in
                await turn.onEvent(.toolCallCompleted(Self.pwdCall, Self.pwdResult))
            }
            try await harness.prompt("second", id: 3)

            #expect(Self.sharedChatTexts(harness.output) == [Self.chunkText(message)])
        }
    }

    /// Two reads that overlap present a message once.
    @Test
    func overlappingReadsPresentAMessageOnce() async throws {
        try await ACPPresentationFixture.withHarness { harness in
            // A first prompt starts the session's backend, which holds the room.
            try await harness.prompt("start")
            let message = Self.message("Only once.", to: [AgentSharedChat.coordinatorID(for: harness.sessionID)], room: harness.sessionID)
            await harness.backend.appendSharedChatMessage(message)
            let epoch = try #require(await harness.bridge.presentationTestEpoch(sessionID: harness.sessionID))
            let bridge = harness.bridge
            let sessionID = harness.sessionID

            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<6 {
                    group.addTask { await bridge.presentSharedChatMessages(sessionID: sessionID, epoch: epoch) }
                }
            }

            #expect(Self.sharedChatTexts(harness.output) == [Self.chunkText(message)])
        }
    }

    // MARK: - Not presented

    /// A message sent before the session started is never presented: the
    /// room may hold what an earlier incarnation of the session saw.
    @Test
    func aMessageSentBeforeTheSessionStartedIsNotPresented() async throws {
        let old = ACPPresentationBox<AgentSharedChat.Message?>(nil)
        try await ACPPresentationFixture.withHarness(prepare: { backend in
            let message = Self.message("Sent long ago.", to: ["coordinator:old-room"], room: "old-room")
            old.set(message)
            await backend.setSharedChat(messages: [message], participants: [Self.worker])
            // The session starts later than the message, whatever the clock's grain.
            try? await Task.sleep(for: .milliseconds(25))
        }) { harness in
            let fresh = Self.message("Sent now.", to: [AgentSharedChat.coordinatorID(for: harness.sessionID)], room: harness.sessionID)
            let backend = harness.backend
            await backend.setScript { turn in
                await turn.onEvent(.toolCallCompleted(Self.pwdCall, Self.pwdResult))
                await backend.appendSharedChatMessage(fresh)
                await turn.onEvent(.toolCallCompleted(Self.pwdCall, Self.pwdResult))
            }
            try await harness.prompt()

            #expect(try #require(old.get()).text == "Sent long ago.")
            #expect(Self.sharedChatTexts(harness.output) == [Self.chunkText(fresh)])
            #expect(!harness.output.messageTexts().contains { $0.contains("Sent long ago.") })
        }
    }

    /// A session whose room is empty presents nothing, and an incarnation that
    /// is not the live one (or a session that is not live) is read for nothing.
    @Test
    func anEmptyRoomAndAStaleIncarnationPresentNothing() async throws {
        try await ACPPresentationFixture.withHarness { harness in
            // A first prompt starts the session's backend, which holds the room.
            try await harness.prompt("start")
            let epoch = try #require(await harness.bridge.presentationTestEpoch(sessionID: harness.sessionID))
            let written = harness.output.messages.count
            await harness.bridge.presentSharedChatMessages(sessionID: harness.sessionID, epoch: epoch)
            #expect(harness.output.messages.count == written)

            let message = Self.message("Late.", to: [AgentSharedChat.coordinatorID(for: harness.sessionID)], room: harness.sessionID)
            await harness.backend.appendSharedChatMessage(message)
            await harness.bridge.presentSharedChatMessages(sessionID: harness.sessionID, epoch: epoch &+ 1)
            await harness.bridge.presentSharedChatMessages(sessionID: "unknown-session", epoch: epoch)
            #expect(harness.output.messages.count == written)

            // The live incarnation presents it.
            await harness.bridge.presentSharedChatMessages(sessionID: harness.sessionID, epoch: epoch)
            #expect(Self.sharedChatTexts(harness.output) == [Self.chunkText(message)])
        }
    }

    /// The bridge reads the transcript and never drains the coordinator's
    /// mailbox, so the delivery of the messages to the agents is what it is
    /// without the presentation.
    @Test
    func presentingTheSharedChatNeverDrainsTheCoordinatorsMailbox() async throws {
        try await ACPPresentationFixture.withHarness { harness in
            let message = Self.message("Read me.", to: [AgentSharedChat.coordinatorID(for: harness.sessionID)], room: harness.sessionID)
            let backend = harness.backend
            await backend.setScript { turn in
                await backend.appendSharedChatMessage(message)
                await turn.onEvent(.toolCallCompleted(Self.pwdCall, Self.pwdResult))
            }
            try await harness.prompt()

            #expect(Self.sharedChatTexts(harness.output) == [Self.chunkText(message)])
            #expect(await backend.drainCount == 0)
        }
    }

    // MARK: - After a delegated agent's tool

    private static func delegatedEvents(sessionID: String) -> (started: DirectSubAgentToolEvent, completed: DirectSubAgentToolEvent) {
        let call = presentedToolCall(
            id: "call-1", name: "local.exec",
            argumentsObject: ["command": "swift build"],
            argumentsJSON: #"{"command":"swift build"}"#
        )
        return (
            DirectSubAgentToolEvent(
                agentID: "worker-1", agentName: "Worker", toolCall: call,
                lifecycle: .started, rootSessionID: sessionID
            ),
            DirectSubAgentToolEvent(
                agentID: "worker-1", agentName: "Worker", toolCall: call,
                lifecycle: .completed(DirectAgentToolResult(output: "ok", summary: "ok")),
                rootSessionID: sessionID
            )
        )
    }

    /// A delegated agent's tool completion reads the room too, inside a prompt
    /// and outside one: the message follows the call it was sent during. Inside
    /// a prompt the periodic read may present it first; outside one the
    /// completion's own read is the only reader, so it comes right after the
    /// completion.
    @Test(arguments: [true, false])
    func aDelegatedToolCompletionPresentsTheMessagesItMayHaveSent(insidePrompt: Bool) async throws {
        try await ACPPresentationFixture.withHarness { harness in
            let message = Self.message("Sent by the agent.", to: [AgentSharedChat.coordinatorID(for: harness.sessionID)], room: harness.sessionID)
            let backend = harness.backend
            if insidePrompt {
                await backend.setScript { turn in
                    let events = Self.delegatedEvents(sessionID: turn.sessionID)
                    await turn.handler?(events.started)
                    await backend.appendSharedChatMessage(message)
                    await turn.handler?(events.completed)
                }
                try await harness.prompt()
            } else {
                try await harness.prompt("start")
                let events = Self.delegatedEvents(sessionID: harness.sessionID)
                await backend.emit(events.started)
                await backend.appendSharedChatMessage(message)
                await backend.emit(events.completed)
            }

            let timeline = harness.output.timeline()
            #expect(timeline.filter { $0.contains("💬") } == ["message:" + Self.chunkText(message)])
            let completion = try #require(
                timeline.firstIndex(of: "tool_call_update:acp:tool:worker-1:call-1:completed")
            )
            if insidePrompt {
                // The periodic read of the running prompt may present it first;
                // either way it follows the call it was sent during and
                // precedes the reply of the prompt.
                let call = try #require(timeline.firstIndex(of: "tool_call:acp:tool:worker-1:call-1"))
                let chat = try #require(timeline.firstIndex { $0.contains("💬") })
                let reply = try #require(timeline.firstIndex(of: "result:end_turn"))
                #expect(call < chat)
                #expect(chat < reply)
            } else {
                // No prompt presents the session: the completion's own read is
                // the only reader, so the message follows the completion.
                #expect(timeline[completion + 1] == "message:" + Self.chunkText(message))
            }
        }
    }
}
