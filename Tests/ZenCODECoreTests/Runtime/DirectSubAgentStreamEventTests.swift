//
//  DirectSubAgentStreamEventTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  What the stream event handler is told of the turns of a delegated agent.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct DirectSubAgentStreamEventTests {
    private struct Failure: LocalizedError {
        var errorDescription: String? { "The provider is down." }
    }

    private static let toolCall = DirectAgentToolCall(
        id: "call_1", name: "local.read", argumentsObject: ["path": "a"], argumentsJSON: "{}"
    )

    // MARK: - Order

    @Test func aTurnIsToldInItsRealOrder() async throws {
        try await StreamTestAgents.run { agents in
            let window = DirectAgentContextWindowStatus(
                usedTokens: 10, maxTokens: 100, modelID: "test-model", isApproximate: false
            )
            let turn = try await agents.start()
            await turn.emit(.thought("Let me "))
            await turn.emit(.thought("see."))
            await turn.emit(.content("Reading."))
            await turn.emit(.toolCallStarted(Self.toolCall))
            await turn.emit(.toolCallCompleted(Self.toolCall, DirectAgentToolResult(output: "x", summary: "x")))
            await turn.emit(.contextWindow(window))
            await turn.emit(.status("Not told."))
            await turn.emit(.content("Found it."))
            turn.finish("Reading.Found it.")

            #expect(try await agents.log.untilTurnEnd() == [
                .turn(1, .turnStarted(.assignment("Do the work."))),
                .turn(1, .thought("Let me ")),
                .turn(1, .thought("see.")),
                .turn(1, .content("Reading.")),
                .toolStarted("call_1"),
                .toolCompleted("call_1"),
                .turn(1, .contextWindow(window)),
                .turn(1, .content("Found it.")),
                .turn(1, .turnEnded(.completed)),
            ])
        }
    }

    @Test func theEventNamesItsAgentAndItsRootSession() async throws {
        try await StreamTestAgents.run { agents in
            let events = Mutex<[DirectSubAgentStreamEvent]>([])
            agents.log.onEvent { event in events.withLock { $0.append(event) } }
            let turn = try await agents.start()
            turn.finish()
            _ = try await agents.log.untilTurnEnd()
            let told = events.withLock(\.self)
            #expect(!told.isEmpty)
            #expect(told.allSatisfy { $0.agentID == turn.agentID && $0.rootSessionID == StreamTestAgents.root })
        }
    }

    /// The end finds the agent as the turn left it, also after the first turn,
    /// which releases the reservation of the agent.
    @Test func theSnapshotIsFinalWhenTheEndIsTold() async throws {
        try await StreamTestAgents.run { agents in
            let runtime = agents.runtime
            let (snapshots, sink) = AsyncStream<DirectSubAgentRuntime.AgentSnapshot>.makeStream()
            agents.log.onEvent { event in
                guard case .turnEnded = event.kind else { return }
                for snapshot in await runtime.snapshots(for: [event.agentID]) { sink.yield(snapshot) }
            }
            var ends = snapshots.makeAsyncIterator()

            let turn = try await agents.start()
            turn.finish("The answer.")
            let completed = try #require(await ends.next())
            #expect(completed.status == .idle)
            #expect(!completed.pending)
            #expect(completed.executionRevision == 1)
            #expect(completed.completedExecutionRevision == 1)
            #expect(completed.latestOutput == "The answer.")

            try await runtime.queuePrompt("Again.", for: turn.agentID)
            try await agents.turns.next().fail(Failure())
            let failed = try #require(await ends.next())
            #expect(failed.status == .failed)
            #expect(!failed.pending)
            #expect(failed.executionRevision == 2)
            #expect(failed.completedExecutionRevision == 1)
        }
    }

    @Test func theNextEventWaitsForTheHandler() async throws {
        try await StreamTestAgents.run { agents in
            let reached = StreamTestValue<Void>()
            let release = StreamTestValue<Void>()
            agents.log.hold(at: { $0.kind == .content("a") }, reached: reached, until: release)
            let turn = try await agents.start()
            let firstReturned = StreamTestValue<Void>()
            let emission = Task {
                await turn.emit(.content("a"))
                firstReturned.open()
                await turn.emit(.content("b"))
            }
            await reached.pass()
            // The runtime itself is free: only the turn waits.
            #expect(try await agents.snapshot(turn.agentID).status == .running)
            #expect(!firstReturned.isSet)
            #expect(agents.log.all.last == .turn(1, .content("a")))
            release.open()
            await emission.value
            #expect(agents.log.all.last == .turn(1, .content("b")))
        }
    }

    // MARK: - What a turn answers

    @Test func everyTurnKeepsTheOriginOfItsPrompt() async throws {
        try await StreamTestAgents.run { agents in
            let turn = try await agents.start()
            try await agents.runtime.queuePrompt("Second.", for: turn.agentID)
            try await agents.runtime.queuePrompt("Third.", for: turn.agentID, origin: .assignment)
            turn.finish()
            try await agents.turns.next().finish()
            // Queued behind "Third.", whose failure drops it with its origin.
            try await agents.runtime.queuePrompt("Dropped.", for: turn.agentID, origin: .sharedChat)
            try await agents.turns.next().fail(Failure())
            for _ in 0..<3 { _ = try await agents.log.untilTurnEnd() }
            try await agents.runtime.queuePrompt("Fourth.", for: turn.agentID)
            try await agents.turns.next().finish()
            _ = try await agents.log.untilTurnEnd()

            #expect(agents.log.all == [
                .turn(1, .turnStarted(.assignment("Do the work."))),
                .turn(1, .turnEnded(.completed)),
                .turn(2, .turnStarted(.direct("Second."))),
                .turn(2, .turnEnded(.completed)),
                .turn(3, .turnStarted(.assignment("Third."))),
                .turn(3, .turnEnded(.failed("The provider is down."))),
                .turn(4, .turnStarted(.direct("Fourth."))),
                .turn(4, .turnEnded(.completed)),
            ])
        }
    }

    @Test func aLiveMessageStartsATurnOfTheSharedChat() async throws {
        try await StreamTestAgents.run { agents in
            let agentID = try await agents.create()
            _ = try await agents.runtime.sendSharedChatMessage(
                text: "Hello.", destination: .direct([agentID]), rootSessionID: StreamTestAgents.root
            )
            let turn = try await agents.turns.next()
            #expect(turn.prompt.contains("Hello."))
            turn.finish()
            #expect(try await agents.log.untilTurnEnd() == [
                .turn(1, .turnStarted(.sharedChat)),
                .turn(1, .turnEnded(.completed)),
            ])
        }
    }

    // MARK: - How a turn ends

    /// A retry queued while the end is being told starts only after it.
    @Test func aRetryStartsOnceTheFailureWasTold() async throws {
        try await StreamTestAgents.run { agents in
            let reached = StreamTestValue<Void>()
            let release = StreamTestValue<Void>()
            agents.log.hold(
                at: { $0.kind == .turnEnded(.failed("The provider is down.")) },
                reached: reached,
                until: release
            )
            let turn = try await agents.start()
            turn.fail(Failure())
            await reached.pass()
            try await agents.runtime.queuePrompt("Retry.", for: turn.agentID)
            #expect(try await agents.snapshot(turn.agentID).status == .queued)
            #expect(agents.log.all.count == 2)
            release.open()
            let retry = try await agents.turns.next()
            #expect(retry.prompt == "Retry.")
            retry.finish()
            _ = try await agents.log.untilTurnEnd()
            #expect(try await agents.log.untilTurnEnd() == [
                .turn(2, .turnStarted(.direct("Retry."))),
                .turn(2, .turnEnded(.completed)),
            ])
        }
    }

    @Test func aTurnOfATaskEndsOnceItsTaskIsSettled() async throws {
        try await StreamTestAgents.run { agents in
            try await agents.activateGraph()
            let completed = try await agents.start(["taskID": .string("a")])
            completed.finish()
            #expect(try await agents.log.untilTurnEnd() == [
                .turn(1, .turnStarted(.assignment("Do the work."))),
                .turn(1, .turnEnded(.completed)),
            ])
            #expect(try await agents.snapshot(completed.agentID).status == .standby)

            let failed = try await agents.start(["taskID": .string("b")])
            failed.fail(Failure())
            #expect(try await agents.log.untilTurnEnd() == [
                .turn(1, .turnStarted(.assignment("Do the work."))),
                .turn(1, .turnEnded(.failed("The provider is down."))),
            ])
            #expect(try await agents.snapshot(failed.agentID).status == .failed)
        }
    }

    /// The release that a standby turn waited for closes the agent right after
    /// the turn: the end comes first.
    @Test func aStandbyTurnTellsItsEndBeforeItsRelease() async throws {
        try await StreamTestAgents.run { agents in
            try await agents.activateGraph()
            let attempt = try await agents.start(["taskID": .string("a")])
            attempt.finish()
            _ = try await agents.log.untilTurnEnd()
            _ = try await agents.runtime.sendSharedChatMessage(
                text: "One more thing.", destination: .direct([attempt.agentID]), rootSessionID: StreamTestAgents.root
            )
            let followUp = try await agents.turns.next()
            await agents.runtime.releaseStandbyAgents(rootSessionID: StreamTestAgents.root, graphID: nil)
            let runtime = agents.runtime
            let status = Mutex<DirectSubAgentRuntime.Status?>(nil)
            agents.log.onEvent { event in
                guard case .turnEnded = event.kind else { return }
                let current = await runtime.snapshots(for: [event.agentID]).first?.status
                status.withLock { $0 = current }
            }
            followUp.finish()
            #expect(try await agents.log.untilTurnEnd() == [
                .turn(2, .turnStarted(.sharedChat)),
                .turn(2, .turnEnded(.completed)),
            ])
            try await agents.waitForSnapshot(attempt.agentID) { $0.status == .closed }
            #expect(status.withLock(\.self) == .standby)
            #expect(agents.log.all.count == 4)
        }
    }

    /// The prompt of an agent whose task attempt is over never reaches a model.
    @Test func aDeniedTurnIsNotTold() async throws {
        try await StreamTestAgents.run { agents in
            try await agents.activateGraph()
            let turn = try await agents.start(["taskID": .string("a")])
            turn.fail(Failure())
            _ = try await agents.log.untilTurnEnd()
            try await agents.runtime.queuePrompt("Too late.", for: turn.agentID)
            try await agents.waitForSnapshot(turn.agentID) {
                $0.latestError == "Task attempt is no longer active."
            }
            #expect(agents.log.all.count == 2)
            #expect(agents.turns.all.count == 1)
        }
    }

    @Test func nothingIsToldAfterAClose() async throws {
        try await StreamTestAgents.run { agents in
            let turn = try await agents.start()
            await turn.emit(.content("Before."))
            turn.onCancellation(throw: nil)
            let loop = try #require(await agents.runtime.agents[turn.agentID]?.runTask)
            #expect(await agents.runtime.closeAgent(id: turn.agentID))
            await turn.emit(.content("After."))
            turn.finish()
            await loop.value
            #expect(agents.log.all == [
                .turn(1, .turnStarted(.assignment("Do the work."))),
                .turn(1, .content("Before.")),
            ])
        }
    }

    // MARK: - Without a handler

    @Test func aTurnThatStartedWithoutAHandlerIsNeverTold() async throws {
        try await StreamTestAgents.run(installsHandler: false) { agents in
            let turn = try await agents.start()
            await turn.emit(.content("Unheard."))
            #expect(await agents.runtime.agents[turn.agentID]?.streamedExecutionRevision == nil)
            await agents.runtime.updateSubAgentStreamEventHandler(agents.log.streamHandler)
            await turn.emit(.content("Still unheard."))
            turn.finish()
            try await agents.runtime.queuePrompt("Next.", for: turn.agentID)
            try await agents.turns.next().finish()
            #expect(try await agents.log.untilTurnEnd() == [
                .turn(2, .turnStarted(.direct("Next."))),
                .turn(2, .turnEnded(.completed)),
            ])
        }
    }

    // MARK: - What the turn runs with

    @Test func aTurnKnowsItsAgentAndTheSnapshotItsDirectory() async throws {
        try await StreamTestAgents.run { agents in
            // The creator's identity does not reach the agent it creates.
            let turn = try await DelegatedAgentContext.$agentID.withValue("creator") {
                try await agents.start()
            }
            #expect(turn.contextAgentID == turn.agentID)
            #expect(DelegatedAgentContext.agentID == nil)
            let directory = try #require(await agents.snapshot(turn.agentID).workingDirectory)
            #expect(directory.standardizedFileURL.path == agents.workspace.standardizedFileURL.path)
        }
    }
}
