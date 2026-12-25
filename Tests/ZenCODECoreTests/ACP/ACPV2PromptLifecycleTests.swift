//
//  ACPV2PromptLifecycleTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  An ACP v2 prompt from its insertion to its idle state: what the client
//  receives, and in which order, for a turn that ends well, one that fails, a
//  command answered at once, and prompts that follow each other.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct ACPV2PromptLifecycleTests {
    // MARK: - Insertion

    @Test
    func aPromptIsAnsweredWhenItsMessageIsInserted() async throws {
        try await ACPV2PromptTestSession.run { session in
            let blocks: JSONValue = .array([
                .object(["type": .string("text"), "text": .string("Hello")]),
                .object([
                    "type": .string("resource_link"),
                    "uri": .string("file:///tmp/a.swift"),
                    "name": .string("a.swift"),
                    "_meta": .object(["custom": .bool(true)]),
                ]),
            ])
            let handler = try await session.deliver("session/prompt", id: .string("p"), params: ["prompt": blocks])
            let turn = try await session.played.nextRootTurn()
            // The turn did not end: the answer does not wait for it.
            #expect(session.lifecycle() == ["inserted p", "user Hello", "running"])
            await turn.emit(.content("Hi"))
            turn.finish("Hi")
            await handler.value

            #expect(session.trace() == ["inserted p", "user Hello", "running", "text Hi", "idle end_turn"])
            let message = try #require(session.updates("user_message").first)
            #expect(JSONValue(jsonObject: message["content"] ?? "") == blocks)
            let states = session.updates("state_update")
            #expect(states.map { $0["state"] as? String } == ["running", "idle"])
        }
    }

    @Test
    func theAnswerCarriesTheIDOfTheMessageAlone() async throws {
        try await ACPV2PromptTestSession.run { session in
            let handlers = [try await session.prompt("Same", id: 2), try await session.prompt("Same", id: 3)]
            for _ in handlers { try await session.played.nextRootTurn().finish("Done") }
            for handler in handlers { await handler.value }

            let result = try #require(session.transport.response(id: 2)?["result"] as? [String: Any])
            #expect(Set(result.keys) == ["messageId"])
            let ids = [session.messageID(ofPrompt: 2), session.messageID(ofPrompt: 3)]
            #expect(Set(ids).count == 2, "two messages with the same text are two messages")
            #expect(session.updates("user_message").map { $0["messageId"] as? String } == ids)
        }
    }

    // MARK: - Consecutive turns

    @Test
    func promptsSentDuringATurnRunAfterItInTheOrderTheyArrived() async throws {
        try await ACPV2PromptTestSession.run { session in
            var handlers: [Task<Void, Never>] = []
            for id in 2...5 {
                handlers.append(try await session.prompt("P\(id)", id: id))
            }
            for id in 2...5 {
                let turn = try await session.played.nextRootTurn()
                #expect(turn.prompt.contains("P\(id)"))
                await session.settle()
                #expect(session.transport.response(id: id + 1) == nil, "the next prompt is held")
                turn.finish("Done")
            }
            for handler in handlers { await handler.value }

            #expect(session.lifecycle() == (2...5).flatMap { id in
                ["inserted \(id)", "user P\(id)", "running", "idle end_turn"]
            })
        }
    }

    // MARK: - Failures

    @Test
    func aTurnThatFailsEndsIdleWithItsError() async throws {
        try await ACPV2PromptTestSession.run { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            await turn.emit(.toolCallStarted(ACPV2PromptTestSession.toolCall("call_1")))
            turn.fail(NSError(domain: "test", code: 7, userInfo: [NSLocalizedDescriptionKey: "Provider down"]))
            await handler.value

            #expect(session.trace() == [
                "inserted 2", "user Go", "running",
                "tool call_1 pending", "tool call_1 failed", "idle error",
            ])
            let error = try #require(session.updates("state_update").last?["error"] as? [String: Any])
            #expect(error["code"] as? Int == -32603)
            #expect(error["message"] as? String == "Provider down")

            // The next turn starts over.
            let next = try await session.prompt("Again", id: 3)
            try await session.played.nextRootTurn().finish("Done")
            await next.value
            #expect(session.updates("state_update").last?["error"] == nil)
        }
    }

    @Test(arguments: [
        #"[{"type":"audio","data":"AA==","mimeType":"audio/wav"}]"#,
        #"[{"type":"text","text":"Hi"},{"type":"_custom"}]"#,
        #"[{"text":"Hi"}]"#,
        #"["Hi"]"#,
        "[]",
        #"[{"type":"text","text":"  "}]"#,
    ])
    func aPromptThatCannotBeInsertedLeavesNoTrace(blocks: String) async throws {
        try await ACPV2PromptTestSession.run { session in
            let content = try JSONDecoder().decode(JSONValue.self, from: Data(blocks.utf8))
            try await session.deliver("session/prompt", id: .number(2), params: ["prompt": content]).value
            #expect(session.trace() == ["error 2 -32602"])
        }
    }

    @Test
    func aPromptOfAnUnknownSessionIsRefused() async throws {
        try await ACPV2PromptTestSession.run { session in
            try await session.deliver("session/prompt", id: .number(2), params: [
                "sessionId": .string("unknown"),
                "prompt": .array([.object(["type": .string("text"), "text": .string("Hi")])]),
            ]).value
            #expect(session.trace() == ["error 2 -32002"])
            let error = session.transport.response(id: 2)?["error"] as? [String: Any]
            #expect((error?["data"] as? [String: Any])?["sessionId"] as? String == "unknown")
        }
    }

    // MARK: - Commands answered at once

    @Test(arguments: ["/tasks", "/skills"])
    func aLocalCommandIsATurnOfItsOwn(command: String) async throws {
        try await ACPV2PromptTestSession.run { session in
            try await session.prompt(command, id: 2, key: "command").value
            #expect(session.lifecycle() == ["inserted 2", "user \(command)", "running", "idle end_turn"])
            #expect(session.trace().contains { $0.hasPrefix("text ") })
            // The history does not keep the command, but its key stays known.
            try await session.prompt(command, id: 3, key: "command").value
            #expect(session.messageID(ofPrompt: 3) == session.messageID(ofPrompt: 2))
            #expect(session.updates("user_message").count == 1)
        }
    }

    // MARK: - The last updates of a turn

    @Test(arguments: [false, true])
    func theLastPlanOfATurnPrecedesItsIdleState(isCancelled: Bool) async throws {
        try await ACPV2PromptTestSession.run { session in
            let orchestrator = await session.bridge.sessionRunner.taskOrchestrator
            for id in 2...6 {
                let start = session.transport.messageCount
                let handler = try await session.prompt("Go", id: id)
                let turn = try await session.played.nextRootTurn()
                _ = try await orchestrator.createTasks(
                    sessionID: session.sessionID,
                    tasks: [TaskDefinition(id: "task_\(id)", title: "Task \(id)")]
                )
                if isCancelled {
                    try await session.cancel()
                } else {
                    turn.finish("Done")
                }
                await handler.value
                await session.settle()

                let messages = session.transport.sessionUpdates(from: start)
                let idle = try #require(messages.firstIndex { $0["state"] as? String == "idle" })
                #expect(messages[..<idle].contains { update in
                    (update["plan"] as? [String: Any]).map { "\($0)".contains("Task \(id)") } == true
                }, "the plan with the task of the turn comes before its idle state")
                #expect(!messages[idle...].contains { $0["sessionUpdate"] as? String == "plan_update" })
            }
        }
    }

    /// The session's own observer and the end of a turn may publish the graph
    /// at the same time.
    @Test
    func aPlanPublishedTwiceAtOnceIsWrittenOnce() async throws {
        try await ACPV2PromptTestSession.run { session in
            let bridge = session.bridge
            let epoch = await bridge.sessionEpochForTesting(sessionID: session.sessionID)
            for id in 0..<10 {
                _ = try await bridge.sessionRunner.taskOrchestrator.createTasks(
                    sessionID: session.sessionID,
                    tasks: [TaskDefinition(id: "task_\(id)", title: "Task \(id)")]
                )
                await withDiscardingTaskGroup { group in
                    for _ in 0..<8 {
                        group.addTask { await bridge.publishTaskGraphPlan(sessionID: session.sessionID, epoch: epoch) }
                    }
                }
                let plans = session.updates("plan_update").filter { "\($0)".contains("Task \(id)") }
                #expect(plans.count == 1)
            }
        }
    }
}
