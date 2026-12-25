//
//  ACPV2SessionStateTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  What the requests of an ACP v2 client leave of a session: in the writer,
//  when a resume fails, and in the session, when a turn ends.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct ACPV2SessionStateTests {
    private typealias Client = ACPV2SetupConnection

    /// A resume that makes no session active leaves nothing for the next one to
    /// repeat, whatever step it stopped at: before it opens anything, while it
    /// replays, or once it replayed.
    @Test(arguments: [0, 1, 2, 4])
    func aFailedResumeLeavesNothingInTheWriter(messageCount: Int) async throws {
        try await Client.withWorkspace { workspace in
            let first = try await Client(workspace: workspace)
            let sessionID = try await first.newSession()
            try await first.prompt("Hello", answer: "Hi", in: sessionID)
            await first.bridge.shutdown()

            let client = try await Client(workspace: workspace)
            let index = client.transport.messageCount
            // Without the step to stop at, it names a directory the session is
            // not in.
            let setup = messageCount == 0 ? ["cwd": "/", "sessionId": sessionID] : client.setup(sessionID, [
                "replayFrom": ["type": "start"],
            ])
            let resume = await client.deliver("session/resume", setup)
            // What the attempt tells the client besides the history.
            await client.bridge.writer.sendSessionUpdate(sessionID: sessionID, update: .object([
                "sessionUpdate": .string("tool_call_update"), "toolCallId": .string("call"),
                "status": .string("in_progress"),
            ]))
            if messageCount > 0 {
                await client.transport.wait { client.transport.messageCount >= index + messageCount }
                await client.bridge.fenceRestoreForTesting(of: sessionID)
            }
            await resume.handler.value
            guard client.transport.errorCode(id: resume.id) != nil else {
                // It was over before it was stopped.
                await client.bridge.shutdown()
                return
            }
            let count = client.transport.messageCount
            #expect(await client.bridge.writer.replayedTurn(sessionID: sessionID).turn.isEmpty)
            await client.bridge.writer.sendSessionUpdate(sessionID: sessionID, update: .object([
                "sessionUpdate": .string("session_info_update"), "title": .string("Late"),
            ]))
            #expect(client.transport.messageCount == count, "nothing follows the error")

            let next = await client.request("session/resume", client.setup(sessionID, ["replayFrom": ["type": "start"]]))
            _ = try client.result(next)
            #expect(!client.trace(from: count).contains { $0.hasPrefix("call") })
            #expect(client.trace(from: count).contains("user_message Hello"))
            await client.bridge.shutdown()
        }
    }

    /// The turn was cancelled, so a resume can change the tools of the session
    /// before it ends: its end does not bring the old grant back.
    @Test
    func aTurnThatEndsKeepsTheGrantTheSessionHasByThen() async throws {
        try await Client.run { client in
            let sessionID = try await client.newSession()
            let (turn, _, handler) = try await client.startPrompt("Hello", in: sessionID)
            turn.windDownByHand()
            await client.request("session/cancel", ["sessionId": sessionID])
            await client.bridge.changeGrantForTesting(["local.read"], sessionID: sessionID)
            turn.finish("Too late")
            await handler.value
            let configuration = try #require(await client.bridge.configurationForTesting(sessionID: sessionID))
            #expect(configuration.allowedToolNames == ["local.read"])
            #expect(configuration.history.contains { $0.content == "Hello" }, "the turn is kept")
        }
    }

    /// A turn from Telegram takes its place while a cancelled turn still winds
    /// down, and starts from the conversation that turn leaves, also when a new
    /// model makes the runtime take the conversation from the session.
    @Test
    func aTurnFromTelegramStartsFromTheTurnBeforeIt() async throws {
        try await Client.run { client in
            let sessionID = try await client.newSession()
            let (turn, _, handler) = try await client.startPrompt("Hello", in: sessionID)
            turn.windDownByHand()
            await client.request("session/cancel", ["sessionId": sessionID])
            await client.request("session/set_config_option", [
                "sessionId": sessionID, "configId": "model", "type": "id", "value": "thinker",
            ])
            let telegram = try #require(await client.startTelegramTurn("From the chat", in: sessionID))
            await client.settle()
            turn.finish("Too late")
            await handler.value
            try await client.backend.nextTurn().finish("Yes")
            await telegram.value
            let history = await client.backend.history(sessionID).map(\.content)
            #expect(history.contains("Hello") && history.contains("From the chat"))
        }
    }
}

private extension ZenCODEACPBridge {
    /// Ends the resume of `sessionID` that is running, as anything it waits for
    /// can.
    func fenceRestoreForTesting(of sessionID: String) {
        invalidateSessionRestore(sessionID)
    }

    /// Gives the session another grant, as a resume with other MCP servers does.
    func changeGrantForTesting(_ allowedToolNames: Set<String>, sessionID: String) {
        guard let live = sessions[sessionID] else { return }
        let configuration = reconfiguredLiveSessionConfiguration(
            of: live,
            allowedToolNames: allowedToolNames,
            history: live.configuration.history
        )
        sessions[sessionID] = sessionState(
            configuration: configuration,
            selectedAgent: live.selectedAgent,
            inheriting: live
        )
    }
}
