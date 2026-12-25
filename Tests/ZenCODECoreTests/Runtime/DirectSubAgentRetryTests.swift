//
//  DirectSubAgentRetryTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/12/26.
//
//  A message to an agent that just failed, where no stream event handler is
//  installed: in the terminal, on Telegram, in the app, and for an ACP v1 client
//  that reads no child session.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct DirectSubAgentRetryTests {
    private struct Failure: LocalizedError {
        var errorDescription: String? { "The provider is down." }
    }

    private static let root = StreamTestAgents.root

    private static func send(_ text: String, to agentID: String, in agents: StreamTestAgents) async throws -> String {
        try await agents.runtime.execute(
            rootSessionID: root,
            toolCall: DirectAgentToolCall(
                id: "message", name: "agent.message", argumentsObject: ["id": agentID, "message": text],
                argumentsJSON: #"{"id":"\#(agentID)","message":"\#(text)"}"#
            ),
            workingDirectory: agents.workspace,
            allowedToolNames: nil
        )
    }

    /// The message is sent as soon as anybody can see the failure, so for some of
    /// the agents the work loop is still ending. It starts one turn, and one work
    /// loop runs it: what comes next waits for its turn.
    @Test func aMessageToAnAgentThatJustFailedStartsOneTurn() async throws {
        try await StreamTestAgents.run(installsHandler: false) { agents in
            for number in 1...40 {
                let turn = try await agents.start(["name": .string("worker \(number)")])
                let agentID = turn.agentID
                turn.fail(Failure())
                try await agents.waitForSnapshot(agentID) { $0.status == .failed }
                let reply = try await Self.send("Retry", to: agentID, in: agents)
                #expect(reply.hasPrefix("Delivered live message to "))

                let retry = try await agents.turns.next()
                #expect(retry.agentID == agentID)
                #expect(retry.prompt.contains("Retry"))
                #expect(!retry.startedCancelled)
                let running = try await agents.snapshot(agentID)
                #expect(running.status == .running)
                #expect(running.latestError == nil)
                #expect(running.executionRevision == 2)

                // Every loop that is ending ends: none of them gives away the turn.
                for _ in 0..<20 { await Task.yield() }
                try await agents.runtime.queuePrompt("Next", for: agentID)
                for _ in 0..<20 { await Task.yield() }
                #expect(agents.turns.all.count == number * 3 - 1, "the turns of an agent run one after the other")
                retry.finish("Recovered.")
                let next = try await agents.turns.next()
                #expect(next.prompt == "Next")
                next.finish("Done.")
                try await agents.waitForSnapshot(agentID) { $0.status == .idle }
                let idle = try await agents.snapshot(agentID)
                #expect(idle.latestOutput == "Done.")
                #expect(idle.completedExecutionRevision == 3)
                #expect(await agents.runtime.closeAgent(id: agentID))
            }
        }
    }

    /// The attempt of an agent on a task ended with its failure: the message is
    /// refused.
    @Test func aMessageToAnAgentWhoseAttemptFailedIsRefused() async throws {
        try await StreamTestAgents.run(installsHandler: false) { agents in
            try await agents.activateGraph()
            let turn = try await agents.start(["taskID": .string("a")])
            turn.fail(Failure())
            try await agents.waitForSnapshot(turn.agentID) { $0.status == .failed }
            let error = await #expect(throws: (any Error).self) {
                try await Self.send("Retry", to: turn.agentID, in: agents)
            }
            #expect(error?.localizedDescription.contains("task attempt is no longer active") == true)
            let failed = try await agents.snapshot(turn.agentID)
            #expect(failed.status == .failed)
            #expect(failed.latestError == "The provider is down.")
            #expect(agents.turns.all.count == 1)
        }
    }
}
