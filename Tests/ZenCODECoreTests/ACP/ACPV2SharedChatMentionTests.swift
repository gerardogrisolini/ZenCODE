//
//  ACPV2SharedChatMentionTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  An ACP v2 prompt for the live chat, `@worker …` or `@all …`: which prompts are
//  one, what the agents get, what the client is told, and what is refused. The
//  ones for the coordinator alone are in `ACPCoordinatorChatTests.swift`, and the
//  races in `ACPV2SharedChatMentionRaceTests.swift`.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

extension ACPV2PromptTestSession {
    /// Runs `body` with the sub-agent `name` at work, started by a turn that is
    /// over, and with the default profiles.
    static func run(
        withAgent name: String,
        _ body: (ACPV2PromptTestSession, PlayedTurn) async throws -> Void
    ) async throws {
        try await run { session in
            try AgentProfileStore.save(AgentProfileStore.defaultProfiles())
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let agent = try await session.played.startAgent(name)
            turn.finish("Done")
            await handler.value
            try await body(session, agent)
        }
    }

    var room: PlayedRoom { played.room }

    /// The texts written as messages of the agent.
    var chunks: [String] { played.messages() }

    /// What the room holds, whoever sent it.
    func roomMessages() async throws -> [AgentSharedChat.Message] {
        try await played.runtime.sharedChatTranscriptMessages(rootSessionID: sessionID)
    }

    /// Ends the first execution of `agent`, while the session is idle: it waits
    /// for a message.
    func finish(_ agent: PlayedTurn) async {
        let start = transport.messageCount
        agent.finish("First answer.")
        await wait(for: "idle end_turn", from: start)
    }

    func errorMessage(ofPrompt id: Int) -> String? {
        (transport.response(id: id)?["error"] as? [String: Any])?["message"] as? String
    }
}

@Suite(.timeLimit(.minutes(1)))
struct ACPV2SharedChatMentionTests {
    private typealias Session = ACPV2PromptTestSession

    // MARK: - Delivery

    @Test
    func aMentionReachesItsAgentWhileATurnRuns() async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            let work = session.work(of: agent)
            let running = try await session.prompt("Work", id: 3)
            let turn = try await session.played.nextRootTurn()
            let held = try await session.prompt("Next", id: 4)
            let start = session.transport.messageCount
            try await session.prompt("@worker Look at the lexer.", id: 5).value

            // Answered at once, beside the turn and before the prompt that waits.
            #expect(session.lifecycle(from: start) == ["inserted 5", "user @worker Look at the lexer."])
            let messages = try await session.roomMessages()
            #expect(messages.map(\.text) == ["Look at the lexer."])
            #expect(messages.first?.sender.kind == .operator)
            #expect(messages.first?.recipientIDs == [try #require(agent.agentID)])
            // The agent's own session has it, from the session the operator is in.
            #expect(session.messages(to: agent).last?.contains("→ Worker**\n\nLook at the lexer.") == true)
            let received = try #require(session.updates("session_message", of: session.childID(of: agent)).last)
            #expect(received["senderSessionId"] as? String == session.sessionID)
            #expect(received["messageId"] as? String == messages.first?.id.uuidString.lowercased())

            await session.settle()
            turn.finish("Done")
            try await session.played.nextRootTurn().finish("Done")
            await running.value
            await held.value
            #expect(session.lifecycle(from: start).dropFirst(2) == [
                "idle end_turn [\(work)]", "inserted 4", "user Next", "running [\(work)]", "idle end_turn [\(work)]",
            ])
            agent.finish("Done")
            #expect(try await session.played.nextAgentTurn().prompt.contains("Look at the lexer."))
            #expect(session.chunks.isEmpty)
        }
    }

    @Test
    func aMentionFromIdleIsATurnOfItsOwn() async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            let work = session.work(of: agent)
            let start = session.transport.messageCount
            try await session.prompt("@worker Hi", id: 3).value
            #expect(session.lifecycle(from: start) == [
                "inserted 3", "user @worker Hi", "running [\(work)]", "idle end_turn [\(work)]",
            ])
            // Nothing reads the room now: the agent's session has it all the same.
            #expect(session.messages(to: agent).last?.hasSuffix("Hi") == true)
            #expect(session.chunks.isEmpty)
        }
    }

    @Test
    func aMentionWakesAnIdleAgentInItsSession() async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            await session.finish(agent)
            let start = session.transport.messageCount
            let child = session.childID(of: agent)
            try await session.prompt("@worker One more thing.", id: 3).value
            let woken = try await session.played.nextAgentTurn()
            #expect(woken.prompt.contains("One more thing."))
            // The same session, and the message before the turn it starts.
            let trace = session.trace(of: child, from: start)
            #expect(trace.count == 2)
            #expect(trace.first?.hasSuffix("One more thing.") == true)
            #expect(trace.last == "running")
            await woken.emit(.content("Second answer."))
            woken.finish("Second answer.")
            await session.wait(for: "tool \(session.played.rowID(of: agent, execution: 2)) completed")
            #expect(session.trace(of: child, from: start).suffix(2) == ["text Second answer.", "idle end_turn"])
            #expect(session.messages(to: agent).count == 2)
            #expect(session.chunks.isEmpty)
        }
    }

    // MARK: - Everybody

    @Test(arguments: ["@all Stop there.", "@All Stop there."])
    func aMessageToAllReachesTheAgentsAndTheRunningTurn(prompt: String) async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            let work = session.work(of: agent)
            let running = try await session.prompt("Work", id: 3)
            let turn = try await session.played.nextRootTurn()
            let start = session.transport.messageCount
            let mention = try await session.prompt(prompt, id: 4)
            await session.wait(for: "user \(prompt)", from: start)

            #expect(session.lifecycle(from: start) == ["inserted 4", "user \(prompt)"])
            let messages = try await session.roomMessages()
            #expect(messages.map(\.text) == ["Stop there."])
            #expect(messages.first?.sender.kind == .operator)
            #expect(Set(messages.first?.recipientIDs ?? []) == [
                AgentSharedChat.coordinatorID(for: session.sessionID), try #require(agent.agentID),
            ])
            #expect(session.chunks.isEmpty, "the client shows the message already")

            // A tool round of the turn reads it: no other turn starts.
            let read = try await session.played.runtime
                .drainCoordinatorSharedChatMessages(rootSessionID: session.sessionID)
            #expect(read.map(\.text) == ["Stop there."])
            await session.transport.wait { session.messages(to: agent).last?.hasSuffix("Stop there.") == true }
            turn.finish("Done")
            await running.value
            await mention.value
            #expect(session.lifecycle(from: start).dropFirst(2) == ["idle end_turn [\(work)]"])
        }
    }

    /// The agent the message wakes up changes the background while the turn of the
    /// coordinator is on its way: no `idle` comes between the message and it.
    @Test
    func aMessageToAllWakesAnIdleAgentAndTheCoordinator() async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            await session.finish(agent)
            let start = session.transport.messageCount
            let mention = try await session.prompt("@all Report.", id: 3)
            let turn = try await session.played.nextRootTurn()
            #expect(turn.prompt.contains("[Live chat messages]"))
            #expect(turn.prompt.contains("Report."))
            let woken = try await session.played.nextAgentTurn()
            #expect(woken.prompt.contains("Report."))

            // The agent can wake up before the client is shown the message, which
            // changes the background too.
            let states = session.lifecycle(from: start).drop { $0 != "inserted 3" }
            #expect(states.prefix(2) == ["inserted 3", "user @all Report."])
            #expect(states.dropFirst(2).allSatisfy { $0.hasPrefix("running") })
            #expect(states.count > 2)
            turn.finish("Done")
            await mention.value
            woken.finish("Done")
            await session.wait(for: "tool \(session.played.rowID(of: agent, execution: 2)) completed")
            #expect(session.room.sendCount == 1)
            #expect(session.messages(to: agent).last?.hasSuffix("Report.") == true)
        }
    }

    @Test
    func aMessageToAllReachesACoordinatorWithoutAgents() async throws {
        try await Session.run { session in
            let start = session.transport.messageCount
            let mention = try await session.prompt("@all Hi", id: 2)
            let turn = try await session.played.nextRootTurn()
            #expect(turn.prompt.contains("Hi"))
            #expect(!turn.prompt.contains("@all"))
            turn.finish("Done")
            await mention.value
            #expect(session.lifecycle(from: start) == ["inserted 2", "user @all Hi", "running", "idle end_turn"])
        }
    }

    // MARK: - Beside other work

    @Test
    func aMentionDoesNotUnblockATurnThatWaitsForTheUser() async throws {
        try await Session.run(withAgent: "Worker") { session, _ in
            let handler = try await session.prompt("Work", id: 3)
            let turn = try await session.played.nextRootTurn()
            await turn.emit(.toolCallStarted(Session.toolCall("call_1")))
            let decision = await session.askPermission("call_1", in: turn)
            await session.wait(for: "ask 1")
            let start = session.transport.messageCount
            try await session.prompt("@worker Hi", id: 4).value
            #expect(session.lifecycle(from: start) == ["inserted 4", "user @worker Hi"])
            try await session.answerPermission(1, "allow_once")
            #expect(await decision.value == .allowOnce)
            await turn.emit(.toolCallCompleted(Session.toolCall("call_1"), Session.toolResult))
            turn.finish("Done")
            await handler.value
        }
    }

    @Test
    func aMentionDoesNotEndACancelledTurnThatWindsDown() async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            let handler = try await session.prompt("Work", id: 3)
            let turn = try await session.played.nextRootTurn()
            turn.windDownByHand()
            try await session.cancel().value
            let start = session.transport.messageCount
            try await session.prompt("@worker Hi", id: 4).value
            await session.settle()
            #expect(session.lifecycle(from: start) == ["inserted 4", "user @worker Hi"])
            turn.finish("Too late")
            await handler.value
            #expect(session.lifecycle().last == "idle cancelled [\(session.work(of: agent))]")
        }
    }

    /// Telegram drives the session, which refuses the other lines of the editor.
    @Test
    func aMentionGoesBesideATurnFromTelegramAndAfterIt() async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            let work = session.work(of: agent)
            let telegram = try await ACPV2SessionActivityTests.TelegramTurns(session)
            let task = telegram.start("From the chat")
            let turn = try await session.played.nextRootTurn()
            let start = session.transport.messageCount
            try await session.prompt("@worker Hi", id: 3).value
            #expect(session.lifecycle(from: start) == ["inserted 3", "user @worker Hi"])
            turn.finish("Done")
            await task.value
            try await session.prompt("@worker Again", id: 4).value
            #expect(session.lifecycle(from: start).dropFirst(2) == [
                "idle end_turn [\(work)]",
                "inserted 4", "user @worker Again", "running [\(work)]", "idle end_turn [\(work)]",
            ])
            #expect(try await session.roomMessages().map(\.text) == ["Hi", "Again"])
        }
    }

    // MARK: - Which prompts are one

    @Test(arguments: ["@worker Hi", "@Worker Hi", "  @WORKER\nHi\n", "@wOrKeR\t Hi"])
    func theCaseOfAHandleDoesNotMatter(prompt: String) async throws {
        try await Session.run(withAgent: "Worker") { session, _ in
            try await session.prompt(prompt, id: 3).value
            #expect(session.messageID(ofPrompt: 3) != nil)
            #expect(try await session.roomMessages().map(\.text) == ["Hi"])
        }
    }

    /// An `@name` never chooses a profile: the name of one that is no active agent
    /// is the text of an ordinary prompt, which the agent of the session answers.
    @Test
    func theNameOfAProfileDoesNotChangeTheAgentOfTheSession() async throws {
        try await Session.run(withAgent: "Developer") { session, agent in
            let configuration = await session.bridge.configurationForTesting(sessionID: session.sessionID)
            try await session.prompt("@Developer Hi", id: 3).value
            #expect(try await session.roomMessages().map(\.text) == ["Hi"])

            #expect(try await session.played.runtime.closeAgent(id: #require(agent.agentID)))
            for (id, text) in [(4, "@Developer Hello"), (5, "@Reviewer Look at this")] {
                let handler = try await session.prompt(text, id: id)
                let turn = try await session.played.nextRootTurn()
                #expect(turn.prompt.contains(text))
                turn.finish("Done")
                await handler.value
            }
            #expect(session.room.sendCount == 1)
            let current = await session.bridge.configurationForTesting(sessionID: session.sessionID)
            #expect(current?.agentID == configuration?.agentID)
            #expect(current?.agentName == configuration?.agentName)
            #expect(current?.modelID == configuration?.modelID)
            #expect(current?.allowedToolNames == configuration?.allowedToolNames)
        }
    }

    @Test(arguments: ["@nobody Hi", "@worker, Hi", "@ worker", "Hi @worker", "Hi @coordinator", "Hi @all"])
    func anyOtherPromptWaitsForItsTurn(prompt: String) async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            let work = session.work(of: agent)
            let handlers = [
                try await session.prompt("Work", id: 3),
                try await session.prompt(prompt, id: 4),
                try await session.prompt("Next", id: 5),
            ]
            let start = session.transport.messageCount
            for text in ["Work", prompt, "Next"] {
                let turn = try await session.played.nextRootTurn()
                #expect(turn.prompt.contains(text))
                await session.settle()
                turn.finish("Done")
            }
            for handler in handlers { await handler.value }
            #expect(session.lifecycle(from: start).suffix(9) == [
                "idle end_turn [\(work)]",
                "inserted 4", "user \(prompt)", "running [\(work)]", "idle end_turn [\(work)]",
                "inserted 5", "user Next", "running [\(work)]", "idle end_turn [\(work)]",
            ])
            #expect(session.room.sendCount == 0)
        }
    }

    @Test(arguments: ["@worker Hi", "@Reviewer Hi", "@coordinator Hi", "@all Hi"])
    func aV1PromptWithAMentionGoesToTheSessionsAgent(prompt: String) async throws {
        try await ACPSubAgentTestSession.run { played in
            try AgentProfileStore.save(AgentProfileStore.defaultProfiles())
            let (first, request) = try await played.startPrompt()
            _ = try await played.startAgent("Worker")
            first.finish("")
            await request.value
            let configuration = await played.bridge.configurationForTesting(sessionID: played.sessionID)
            let (turn, mention) = try await played.startPrompt(prompt, id: 101)
            #expect(turn.prompt.contains(prompt))
            turn.finish("Done")
            await mention.value
            let result = played.transport.response(id: 101)?["result"] as? [String: Any]
            #expect(result?["stopReason"] as? String == "end_turn")
            #expect(played.room.sendCount == 0)
            let current = await played.bridge.configurationForTesting(sessionID: played.sessionID)
            #expect(current?.agentID == configuration?.agentID)
        }
    }

    // MARK: - The text

    /// The client gets its blocks back as they are, and the agent their text.
    @Test
    func theAgentGetsEveryBlockButTheContextOfXcode() async throws {
        let blocks = """
        [{"type":"text","text":"<system-reminder>Be brief.</system-reminder>"},
         {"type":"resource_link","uri":"file:///a.swift","name":"a.swift","_meta":{"custom":true}},
         {"type":"text","text":"@worker Compare it with"},
         {"type":"resource","resource":{"uri":"file:///b.swift","text":"let b = 1"}},
         {"type":"text","text":" "},
         {"type":"text","text":"\\tplease"}]
        """
        try await Session.run(withAgent: "Worker") { session, _ in
            try await session.prompt(blocks: blocks, id: 3).value
            #expect(try await session.roomMessages().map(\.text) == [
                "Compare it with\n\nResource: a.swift\nURI: file:///a.swift\n\n"
                    + "Resource: file:///b.swift\n\nlet b = 1\n\n\tplease",
            ])
            let content = try #require(session.updates("user_message").last?["content"])
            #expect(try JSONValue(jsonObject: content) == JSONDecoder().decode(JSONValue.self, from: Data(blocks.utf8)))

            // The text can also follow a resource.
            try await session.prompt(
                blocks: #"[{"type":"text","text":"@worker "},{"type":"text","text":"explain"}]"#, id: 4
            ).value
            #expect(try await session.roomMessages().last?.text == "explain")
        }
    }

    @Test(arguments: [
        (#"[{"type":"text","text":"@worker"}]"#, SharedChatMentionParser.missingTextMessage),
        (#"[{"type":"text","text":" @Worker \n"},{"type":"text","text":" "}]"#, SharedChatMentionParser.missingTextMessage),
        (
            #"[{"type":"text","text":"Project structure: a"},{"type":"text","text":"@worker"}]"#,
            SharedChatMentionParser.missingTextMessage
        ),
        (
            #"[{"type":"text","text":"@worker Look"},{"type":"image","data":"AA==","mimeType":"image/png"}]"#,
            "A message to a sub-agent carries only text: remove the image."
        ),
        (
            #"[{"type":"text","text":"@coordinator Look"},{"type":"image","data":"AA==","mimeType":"image/png"}]"#,
            "A message to the coordinator carries only text: remove the image."
        ),
        (#"[{"type":"text","text":"@all"}]"#, SharedChatMentionParser.missingTextMessage),
        (
            #"[{"type":"text","text":"@all Look"},{"type":"image","data":"AA==","mimeType":"image/png"}]"#,
            "A message to the live chat carries only text: remove the image."
        ),
    ])
    func aMentionTheRoomCannotCarryIsRefused(blocks: String, message: String) async throws {
        try await Session.run(withAgent: "Worker") { session, _ in
            let start = session.transport.messageCount
            try await session.prompt(blocks: blocks, id: 3).value
            #expect(session.trace(from: start) == ["error 3 -32602"])
            #expect(session.errorMessage(ofPrompt: 3) == message)
            #expect(session.room.sendCount == 0)
        }
    }

    /// Nothing is cut: a text that is too long is refused, and its key is free.
    @Test
    func aMentionIsAsLongAsAMessageOfTheRoomAtMost() async throws {
        try await Session.run(withAgent: "Worker") { session, _ in
            let longest = String(repeating: "\u{1F511}", count: AgentSharedChat.maximumMessageLength)
            let start = session.transport.messageCount
            try await session.prompt("@worker \(longest)!", id: 3, key: "key").value
            #expect(session.trace(from: start) == ["error 3 -32602"])
            #expect(session.errorMessage(ofPrompt: 3)?.contains("at most 12000 characters") == true)
            try await session.prompt("@worker \(longest)", id: 4, key: "key").value
            #expect(session.messageID(ofPrompt: 4) != nil)
            #expect(try await session.roomMessages().map(\.text) == [longest])
        }
    }

    // MARK: - Failures

    @Test
    func aMentionThatDoesNotReachItsAgentIsNotInserted() async throws {
        try await Session.run(withAgent: "Worker") { session, agent in
            let start = session.transport.messageCount
            session.room.onNext(.send) { throw AgentSharedChat.Error.unavailable }
            try await session.prompt("@worker Hi", id: 3, key: "key").value
            #expect(session.trace(from: start) == ["error 3 -32603"])
            #expect(session.errorMessage(ofPrompt: 3) == SharedChatMentionParser.failureMessage(
                description: AgentSharedChat.Error.unavailable.localizedDescription
            ))

            // The agent leaves after its handle was found.
            let runtime = try session.played.runtime
            let agentID = try #require(agent.agentID)
            session.room.onNext(.send) { _ = await runtime.closeAgent(id: agentID) }
            try await session.prompt("@worker Hi", id: 4, key: "key").value
            #expect(session.trace(from: start).contains("error 4 -32602"))
            #expect(session.errorMessage(ofPrompt: 4) == SharedChatMentionParser.inactiveAgentMessage)

            #expect(try await session.roomMessages().isEmpty)
            #expect(session.updates("user_message").count == 1, "the first prompt alone")
            // The key is free.
            try await session.prompt("/tasks", id: 5, key: "key").value
            #expect(session.messageID(ofPrompt: 5) != nil)
        }
    }
}
