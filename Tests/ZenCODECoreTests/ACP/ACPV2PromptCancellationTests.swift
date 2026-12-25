//
//  ACPV2PromptCancellationTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  What ACP v2 cancels, and what it does not: `session/cancel`,
//  `$/cancel_request`, `session/close`, and the shutdown, against prompts that
//  wait, prompts that run, and turns that wind down slowly.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct ACPV2PromptCancellationTests {
    // MARK: - session/cancel

    @Test
    func aCancelEndsTheTurnAndDropsThePromptsBeforeIt() async throws {
        try await ACPV2PromptTestSession.run { session in
            let handlers = [
                try await session.prompt("A", id: 2),
                try await session.prompt("B", id: 3),
                try await session.prompt("C", id: 4),
            ]
            let turn = try await session.played.nextRootTurn()
            await turn.emit(.toolCallStarted(ACPV2PromptTestSession.toolCall("call_1")))
            let cancel = try await session.cancel()
            // Received after the cancel: it is not covered.
            let next = try await session.prompt("D", id: 5)
            for handler in handlers + [cancel] { await handler.value }
            try await session.played.nextRootTurn().finish("Done")
            await next.value

            #expect(Set(session.trace().filter { $0.hasPrefix("error") }) == ["error 3 -32800", "error 4 -32800"])
            #expect(session.trace().filter { !$0.hasPrefix("error") } == [
                "inserted 2", "user A", "running",
                "tool call_1 pending", "tool call_1 cancelled", "idle cancelled",
                "inserted 5", "user D", "running", "idle end_turn",
            ])
        }
    }

    /// The cancellation releases the session at once, while the cancelled turn
    /// is still open: what follows waits for its idle state all the same.
    @Test
    func thePromptAfterACancelWaitsForTheIdleStateOfTheCancelledTurn() async throws {
        try await ACPV2PromptTestSession.run { session in
            let first = try await session.prompt("A", id: 2)
            let turn = try await session.played.nextRootTurn()
            turn.windDownByHand()
            try await session.cancel().value
            let next = try await session.prompt("B", id: 3)
            await session.settle()
            #expect(session.lifecycle() == ["inserted 2", "user A", "running"])

            // Whatever the cancelled work fails with, it was cancelled.
            turn.fail(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
            await first.value
            try await session.played.nextRootTurn().finish("Done")
            await next.value
            #expect(session.lifecycle() == [
                "inserted 2", "user A", "running", "idle cancelled",
                "inserted 3", "user B", "running", "idle end_turn",
            ])
        }
    }

    @Test
    func aCancelWithoutWorkWritesNothing() async throws {
        try await ACPV2PromptTestSession.run { session in
            let handler = try await session.prompt("A", id: 2)
            try await session.played.nextRootTurn().finish("Done")
            await handler.value
            let trace = session.trace()
            try await session.cancel().value
            try await session.deliver("session/cancel", params: ["sessionId": .string("unknown")]).value
            await session.settle()
            #expect(session.trace() == trace)
        }
    }

    @Test
    func aCancelInTheStepOfTheInsertionDoesNotUndoIt() async throws {
        try await ACPV2PromptTestSession.run { session in
            for id in 2...11 {
                let handler = try await session.prompt("A", id: id)
                _ = try await session.bridge.deliverOnceTheQueueIsEmpty(session.message("session/cancel"))
                await handler.value
                #expect(session.messageID(ofPrompt: id) != nil)
                #expect(session.lifecycle().last == "idle cancelled")
            }
        }
    }

    /// The prompt left the queue of the session, and waits for the host.
    @Test(arguments: [false, true])
    func aPromptCancelledBeforeItsInsertionLeavesNoTrace(cancelsRequest: Bool) async throws {
        try await ACPV2PromptTestSession.run { session in
            let slotID = try #require(await session.bridge.slotIDForTesting(sessionID: session.sessionID))
            let reconfiguration = try await session.bridge.host.reserveReconfiguration(in: slotID)
            let handler = try await session.prompt("A", id: 2)
            await session.settle()
            // The cancellation writes the answer, not the handler of the prompt.
            if cancelsRequest {
                try await session.cancelRequest(2).value
            } else {
                try await session.cancel().value
            }
            await handler.value
            #expect(session.trace() == ["error 2 -32800"])

            // The wait left nothing behind: the next prompt runs once the
            // session is free.
            let next = try await session.prompt("B", id: 3)
            await session.settle()
            #expect(session.trace() == ["error 2 -32800"])
            await session.bridge.host.releaseReconfiguration(reconfiguration)
            try await session.played.nextRootTurn().finish("Done")
            await next.value
            #expect(session.lifecycle().dropFirst() == ["inserted 3", "user B", "running", "idle end_turn"])
        }
    }

    @Test
    func aCancelWithdrawsTheStartupOfferThePromptsWaitFor() async throws {
        try await ACPV2PromptTestSession.run { session in
            await session.bridge.offerTaskGraphsForTesting(sessionID: session.sessionID)
            let waiting = try await session.prompt("A", id: 2)
            await session.settle()
            #expect(session.trace().isEmpty)
            try await session.cancel()
            let next = try await session.prompt("B", id: 3)
            await waiting.value
            try await session.played.nextRootTurn().finish("Done")
            await next.value
            #expect(session.lifecycle() == ["error 2 -32800", "inserted 3", "user B", "running", "idle end_turn"])
        }
    }

    // MARK: - $/cancel_request

    @Test
    func aRequestCancellationDropsOnlyAPromptThatWaits() async throws {
        try await ACPV2PromptTestSession.run { session in
            let handlers = [
                try await session.prompt("A", id: 2),
                try await session.prompt("B", id: 3),
                try await session.prompt("C", id: 4),
            ]
            let first = try await session.played.nextRootTurn()
            // Inserted, unknown, and an id of another type: nothing to cancel.
            try await session.cancelRequest(2).value
            try await session.cancelRequest(99).value
            try await session.deliver("$/cancel_request", params: ["requestId": .string("3")]).value
            #expect(session.lifecycle() == ["inserted 2", "user A", "running"])
            try await session.cancelRequest(3).value
            await handlers[1].value
            first.finish("Done")
            try await session.played.nextRootTurn().finish("Done")
            for handler in handlers { await handler.value }

            #expect(session.lifecycle() == [
                "inserted 2", "user A", "running", "error 3 -32800", "idle end_turn",
                "inserted 4", "user C", "running", "idle end_turn",
            ])
        }
    }

    // MARK: - Every interleaving

    /// Prompts, cancellations, and request cancellations in a random order and
    /// at random distances. Whatever wins, `run` checks that each request has
    /// one answer, that each inserted message is reported with its id, and that
    /// the turns never overlap; here, that a prompt with an error left no trace.
    @Test(arguments: [1, 2, 3, 4, 5, 6] as [UInt64])
    func racingCancellationsNeverBreakTheRules(seed: UInt64) async throws {
        try await ACPV2PromptTestSession.run { session in
            var random = ACPV2TestRandom(seed: seed)
            let player = Task { await session.playEveryRootTurn() }
            var handlers: [Task<Void, Never>] = []
            var ids: [Int] = []
            for id in 2..<80 {
                switch Int.random(in: 0..<10, using: &random) {
                case 0..<6:
                    ids.append(id)
                    handlers.append(try await session.prompt("P\(id)", id: id, key: Bool.random(using: &random) ? "key \(id % 3)" : nil))
                case 6..<8:
                    handlers.append(try await session.cancel())
                default:
                    handlers.append(try await session.cancelRequest(ids.randomElement(using: &random) ?? 0))
                }
                for _ in 0..<Int.random(in: 0..<12, using: &random) { await Task.yield() }
            }
            for handler in handlers { await handler.value }
            player.cancel()

            for id in ids {
                let isInserted = session.messageID(ofPrompt: id) != nil
                #expect(isInserted || session.transport.errorCode(id: id) == -32800)
                #expect(isInserted || !session.trace().contains("user P\(id)"))
            }
        }
    }

    // MARK: - session/close

    @Test(arguments: ["session/close", "session/delete"])
    func aCloseEndsTheTurnBeforeItsAnswerAndWritesNothingAfterIt(method: String) async throws {
        try await ACPV2PromptTestSession.run { session in
            let handlers = [try await session.prompt("A", id: 2), try await session.prompt("B", id: 3)]
            let turn = try await session.played.nextRootTurn()
            let agent = try await session.played.startAgent("Worker")
            await turn.emit(.toolCallStarted(ACPV2PromptTestSession.toolCall("call_1")))
            let row = session.played.rowID(of: agent)
            await session.wait(for: "running [\(row)]")
            turn.windDownByHand()
            let close = try await session.deliver(method, id: .number(9), params: [:])
            await session.settle()
            #expect(!session.trace().contains("ok 9"), "the close waits for the turn")
            turn.finish("Too late")
            await close.value
            for handler in handlers { await handler.value }
            await agent.emit(.content("Late"))
            agent.finish("Late")
            await session.settle()

            let trace = session.trace()
            #expect(trace.contains("error 3 -32800"))
            #expect(trace.filter { !$0.hasPrefix("error") }.suffix(3) == [
                "tool call_1 cancelled", "idle cancelled [\(row)]", "ok 9",
            ])
            #expect(trace.last == "ok 9")
        }
    }

    @Test
    func closingAnIdleSessionReportsNoState() async throws {
        try await ACPV2PromptTestSession.run { session in
            try await session.deliver("session/close", id: .number(9), params: [:]).value
            #expect(session.trace() == ["ok 9"])
            try await session.prompt("A", id: 2).value
            #expect(session.trace() == ["ok 9", "error 2 -32002"])
        }
    }

    /// The runtime stops a sub-agent without waiting for it, so the request it
    /// waits on is cancelled by the close itself.
    @Test
    func aCloseWithdrawsThePermissionsOfTheSubAgentsBeforeItsAnswer() async throws {
        try await ACPV2PromptTestSession.run { session in
            try await session.prompt("/tasks", id: 2).value
            let agent = PlayedTurn(agentID: "agent", prompt: "") { _ in }
            let decision = await session.askPermission(
                "call_1", in: agent,
                delegatedIdentity: .init(agentID: "agent", rootSessionID: session.sessionID)
            )
            await session.transport.wait { session.trace().contains { $0.hasPrefix("ask ") } }
            try await session.deliver("session/close", id: .number(9), params: [:]).value
            #expect(await decision.value == nil)
            await session.settle()
            // The call that asked can still report its end before the answer.
            #expect(session.trace().contains { $0.hasPrefix("withdraw ") })
            #expect(session.trace().last == "ok 9")
        }
    }

    // MARK: - Shutdown

    @Test
    func aShutdownFreesEveryWaitWithoutWriting() async throws {
        try await ACPV2PromptTestSession.run { session in
            try await session.prompt("/tasks", id: 2).value
            let slotID = try #require(await session.bridge.slotIDForTesting(sessionID: session.sessionID))
            _ = try await session.bridge.host.reserveReconfiguration(in: slotID)
            // One waits for the host, one for the prompt before it, and one for
            // the answer of another request.
            let handlers = [
                try await session.prompt("A", id: 3),
                try await session.prompt("B", id: 4, key: "key"),
                try await session.prompt("B", id: 5, key: "key"),
            ]
            await session.settle()
            let trace = session.trace()
            await session.bridge.shutdown()
            for handler in handlers { await handler.value }
            #expect(session.trace() == trace)
        }
    }
}
