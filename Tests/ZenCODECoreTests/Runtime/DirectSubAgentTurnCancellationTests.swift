//
//  DirectSubAgentTurnCancellationTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  The cancellation of a delegated agent's turn alone: how the turn ends, and
//  what the agent can still do.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODERuntime

struct DirectSubAgentTurnCancellationTests {
    private struct Failure: Error {}

    private static let root = StreamTestAgents.root

    // MARK: - What the agent can still do

    @Test func aCancelledTurnLeavesTheAgentReusable() async throws {
        try await StreamTestAgents.run { agents in
            let runtime = agents.runtime
            let handlerWasCancelled = Mutex<Bool?>(nil)
            agents.log.onEvent { event in
                guard event.kind == .turnEnded(.cancelled) else { return }
                handlerWasCancelled.withLock { $0 = Task.isCancelled }
            }
            let turn = try await agents.start()
            await turn.emit(.thought("Hm."))
            try await runtime.queuePrompt("Dropped.", for: turn.agentID)
            // The reservation of a working agent refuses an active graph.
            await #expect(throws: SessionTaskOrchestratorError.self) { try await agents.activateGraph() }
            let wait = Task {
                await runtime.waitForAgents(
                    arguments: ["id": .string(turn.agentID), "timeoutSeconds": .number(900)],
                    rootSessionID: Self.root
                )
            }

            #expect(await runtime.cancelAgentTurn(id: turn.agentID, rootSessionID: Self.root) == 1)
            let waited = await wait.value
            #expect(waited.contains("status=idle pending=false"))
            #expect(waited.contains("latest_error: Turn cancelled by the operator."))
            #expect(try await agents.log.untilTurnEnd() == [
                .turn(1, .turnStarted(.assignment("Do the work."))),
                .turn(1, .thought("Hm.")),
                .turn(1, .turnEnded(.cancelled)),
            ])
            #expect(handlerWasCancelled.withLock(\.self) == false)

            let cancelled = try await agents.snapshot(turn.agentID)
            #expect(cancelled.status == .idle)
            #expect(cancelled.latestError == "Turn cancelled by the operator.")
            #expect(cancelled.currentThought == nil)
            #expect(cancelled.executionRevision == 1)
            #expect(cancelled.completedExecutionRevision == 0)
            #expect(try await agents.backend(turn.agentID).shutdowns == 0)
            try await agents.activateGraph()

            try await runtime.queuePrompt("Next.", for: turn.agentID)
            #expect(try await agents.snapshot(turn.agentID).latestError == nil)
            let next = try await agents.turns.next()
            #expect(next.prompt == "Next.")
            #expect(!next.startedCancelled)
            next.finish("The answer.")
            #expect(try await agents.log.untilTurnEnd() == [
                .turn(2, .turnStarted(.direct("Next."))),
                .turn(2, .turnEnded(.completed)),
            ])
            let completed = try await agents.snapshot(turn.agentID)
            #expect(completed.latestOutput == "The answer.")
            #expect(completed.executionRevision == 2)
            #expect(completed.completedExecutionRevision == 2)
        }
    }

    /// The agent never rested: its reservation lasts until the prompt that came
    /// after the cancellation is answered.
    @Test func aPromptThatComesAfterTheCancellationKeepsTheReservation() async throws {
        try await StreamTestAgents.run { agents in
            let turn = try await agents.start()
            turn.onCancellation(throw: nil)
            #expect(await agents.runtime.cancelAgentTurn(id: turn.agentID, rootSessionID: Self.root) == 1)
            await turn.cancelled.pass()
            try await agents.runtime.queuePrompt("Next.", for: turn.agentID)
            turn.fail(CancellationError())

            let next = try await agents.turns.next()
            #expect(!next.startedCancelled)
            #expect(try await agents.snapshot(turn.agentID).latestError == nil)
            await #expect(throws: SessionTaskOrchestratorError.self) { try await agents.activateGraph() }
            next.finish()
            _ = try await agents.log.untilTurnEnd()
            _ = try await agents.log.untilTurnEnd()
            try await agents.activateGraph()
            #expect(agents.log.all == [
                .turn(1, .turnStarted(.assignment("Do the work."))),
                .turn(1, .turnEnded(.cancelled)),
                .turn(2, .turnStarted(.direct("Next."))),
                .turn(2, .turnEnded(.completed)),
            ])
        }
    }

    @Test func aMessageLeftInTheMailboxStartsATurn() async throws {
        try await StreamTestAgents.run { agents in
            let turn = try await agents.start()
            _ = try await agents.runtime.sendSharedChatMessage(
                text: "Are you there?", destination: .direct([turn.agentID]), rootSessionID: Self.root
            )
            #expect(await agents.runtime.cancelAgentTurn(id: turn.agentID, rootSessionID: Self.root) == 1)
            let next = try await agents.turns.next()
            #expect(next.prompt.contains("Are you there?"))
            next.finish()
            _ = try await agents.log.untilTurnEnd()
            #expect(try await agents.log.untilTurnEnd() == [
                .turn(2, .turnStarted(.sharedChat)),
                .turn(2, .turnEnded(.completed)),
            ])
        }
    }

    // MARK: - Task agents

    @Test func aCancelledTurnCancelsTheAttemptOfAGraphThatIsNoLongerCurrent() async throws {
        try await StreamTestAgents.run { agents in
            let graph = try await agents.orchestrator.createTasks(
                sessionID: Self.root, tasks: [TaskDefinition(id: "a", title: "A")]
            )
            let turn = try await agents.start(["taskID": .string("a")])
            let loop = await agents.runtime.agents[turn.agentID]?.runTask
            _ = try await agents.orchestrator.createGraph(
                sessionID: Self.root, id: "next", source: .manual,
                tasks: [TaskDefinition(id: "b", title: "B")], archivePreviousCurrent: false
            )

            turn.fail(CancellationError())
            await loop?.value

            let task = try await agents.orchestrator.task(sessionID: Self.root, taskID: "a", graphID: graph.id).task
            #expect(task.attempts.map(\.status) == [.cancelled])
        }
    }

    // MARK: - One outcome

    @Test func aResponseThatIsAlreadyThereWins() async throws {
        try await StreamTestAgents.run { agents in
            let turn = try await agents.start()
            turn.onCancellation(throw: nil)
            #expect(await agents.runtime.cancelAgentTurn(id: turn.agentID, rootSessionID: Self.root) == 1)
            await turn.cancelled.pass()
            try await agents.runtime.queuePrompt("Next.", for: turn.agentID)
            turn.finish("The answer.")
            #expect(try await agents.log.untilTurnEnd() == [
                .turn(1, .turnStarted(.assignment("Do the work."))),
                .turn(1, .turnEnded(.completed)),
            ])
            // The cancelled task runs no other turn, and cancels none.
            let next = try await agents.turns.next()
            #expect(!next.startedCancelled)
            #expect(try await agents.snapshot(turn.agentID).completedExecutionRevision == 1)
            next.finish()
            #expect(try await agents.log.untilTurnEnd().last == .turn(2, .turnEnded(.completed)))
        }
    }

    @Test func whateverACancelledTurnThrowsItIsCancelled() async throws {
        try await StreamTestAgents.run { agents in
            let turn = try await agents.start()
            turn.onCancellation(throw: Failure())
            #expect(await agents.runtime.cancelAgentTurn(id: turn.agentID, rootSessionID: Self.root) == 1)
            #expect(try await agents.log.untilTurnEnd().last == .turn(1, .turnEnded(.cancelled)))
            #expect(try await agents.snapshot(turn.agentID).status == .idle)
        }
    }

    /// The close takes the turn over: as always, it tells nothing.
    @Test func aCloseDuringTheCancellationEndsTheAgent() async throws {
        try await StreamTestAgents.run { agents in
            let turn = try await agents.start()
            turn.onCancellation(throw: nil)
            let loop = try #require(await agents.runtime.agents[turn.agentID]?.runTask)
            #expect(await agents.runtime.cancelAgentTurn(id: turn.agentID, rootSessionID: Self.root) == 1)
            #expect(await agents.runtime.closeAgent(id: turn.agentID))
            turn.fail(CancellationError())
            await loop.value
            #expect(agents.log.all == [.turn(1, .turnStarted(.assignment("Do the work.")))])
            let closed = try await agents.snapshot(turn.agentID)
            #expect(closed.status == .closed)
            #expect(closed.latestError == nil)
        }
    }

    /// The end of the turn is being told when the cancellation comes.
    @Test func aCancellationAfterTheEndChangesNothing() async throws {
        try await StreamTestAgents.run { agents in
            let reached = StreamTestValue<Void>()
            let release = StreamTestValue<Void>()
            agents.log.hold(at: { $0.kind == .turnEnded(.completed) }, reached: reached, until: release)
            let turn = try await agents.start()
            turn.finish()
            await reached.pass()
            #expect(await agents.runtime.cancelAgentTurn(id: turn.agentID, rootSessionID: Self.root) == nil)
            release.open()
            #expect(!turn.cancelled.isSet)
            try await agents.runtime.queuePrompt("Next.", for: turn.agentID)
            try await agents.turns.next().finish()
            _ = try await agents.log.untilTurnEnd()
            #expect(try await agents.log.untilTurnEnd().last == .turn(2, .turnEnded(.completed)))
            #expect(try await agents.snapshot(turn.agentID).latestError == nil)
        }
    }

    /// Whichever comes first, the turn ends once and the agent takes the next.
    @Test func aCancellationRacingWithTheEndLeavesOneOutcome() async throws {
        try await StreamTestAgents.run { agents in
            let agentID = try await agents.create()
            for revision in 1...60 as ClosedRange<UInt64> {
                try await agents.runtime.queuePrompt("Work.", for: agentID)
                let turn = try await agents.turns.next()
                #expect(!turn.startedCancelled)
                async let cancelled = agents.runtime.cancelAgentTurn(id: agentID, rootSessionID: Self.root)
                async let finished: Void = turn.finish()
                let (cancelledRevision, _) = await (cancelled, finished)
                #expect(cancelledRevision == nil || cancelledRevision == revision)
                let told = try await agents.log.untilTurnEnd()
                #expect(told.count == 2)
                #expect(told.first == .turn(revision, .turnStarted(.direct("Work."))))
                #expect(told.last == .turn(revision, .turnEnded(.completed))
                    || (cancelledRevision != nil && told.last == .turn(revision, .turnEnded(.cancelled))))
            }
            #expect(agents.log.all.count == 120)
        }
    }

    // MARK: - Tool calls

    /// A call that failed because of the cancellation says so: not one that failed
    /// before it, also when it is only told now, and not one that succeeded.
    @Test func aCallSaysWhetherTheCancellationStoppedIt() async throws {
        try await StreamTestAgents.run { agents in
            let cancelled = Mutex<[String]>([])
            await agents.runtime.updateSubAgentToolEventHandler { event in
                if event.isCancelled { cancelled.withLock { $0.append(event.toolCall.id) } }
            }
            let failure = DirectAgentToolResult(output: "Tool error: No", summary: "", status: .failed)
            func complete(_ id: String, _ result: DirectAgentToolResult, in turn: StreamTestTurn) async {
                let call = DirectAgentToolCall(id: id, name: "local.read", argumentsObject: [:], argumentsJSON: "{}")
                await turn.emit(.toolCallStarted(call))
                await turn.emit(.toolCallCompleted(call, result))
            }
            let turn = try await agents.start()
            turn.onCancellation(throw: nil)
            await complete("before", failure, in: turn)
            #expect(await agents.runtime.cancelAgentTurn(id: turn.agentID, rootSessionID: Self.root) == 1)
            await complete("told late", failure.ended(afterCancellation: false), in: turn)
            await complete("stopped", failure.ended(afterCancellation: true), in: turn)
            await complete("unknown", failure, in: turn)
            await complete("succeeded", DirectAgentToolResult(output: "", summary: ""), in: turn)
            turn.fail(CancellationError())
            _ = try await agents.log.untilTurnEnd()

            try await agents.runtime.queuePrompt("Next.", for: turn.agentID)
            let next = try await agents.turns.next()
            await complete("later", failure, in: next)
            next.finish()
            _ = try await agents.log.untilTurnEnd()
            #expect(cancelled.withLock(\.self) == ["stopped", "unknown"])
        }
    }

    /// The executor knows when a call ended, whenever that is told.
    @Test func aResultSaysWhetherItsTurnWasCancelled() async throws {
        let executor = DirectToolExecutor(
            subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
        )
        let call = DirectAgentToolCall(
            id: "a", name: "local.read", argumentsObject: ["path": "missing.txt"], argumentsJSON: ""
        )
        let workspace = FileManager.default.temporaryDirectory
        let gate = StreamTestValue<Void>()
        let task = Task {
            await gate.pass()
            return await executor.execute(sessionID: nil, toolCall: call, workingDirectory: workspace)
        }
        task.cancel()
        gate.open()
        #expect(await task.value.endedAfterCancellation == true)
        let result = await executor.execute(sessionID: nil, toolCall: call, workingDirectory: workspace)
        #expect(result.isFailure)
        #expect(result.endedAfterCancellation == false)
        #expect(result.withElapsed(nil).withExecJobRecordID("job").replacing(modelOutput: "").endedAfterCancellation == false)
        #expect(DirectAgentToolResult(output: "", summary: "").endedAfterCancellation == nil)
    }

    // MARK: - Before the model is called

    /// The agent has not started the turn yet: it ends without the model.
    @Test func aQueuedTurnIsCancelledWithoutTheModel() async throws {
        try await StreamTestAgents.run { agents in
            let reached = StreamTestValue<Void>()
            let release = StreamTestValue<Void>()
            agents.log.hold(at: { $0.kind == .turnEnded(.completed) }, reached: reached, until: release)
            let turn = try await agents.start()
            try await agents.runtime.queuePrompt("Second.", for: turn.agentID)
            try await agents.runtime.queuePrompt("Third.", for: turn.agentID)
            turn.finish()
            await reached.pass()
            #expect(try await agents.snapshot(turn.agentID).status == .queued)
            #expect(await agents.runtime.cancelAgentTurn(id: turn.agentID, rootSessionID: Self.root) == 2)
            try await agents.runtime.queuePrompt("Fourth.", for: turn.agentID)
            release.open()

            let next = try await agents.turns.next()
            #expect(next.prompt == "Fourth.")
            #expect(!next.startedCancelled)
            next.finish()
            for _ in 0..<3 { _ = try await agents.log.untilTurnEnd() }
            #expect(agents.log.all == [
                .turn(1, .turnStarted(.assignment("Do the work."))),
                .turn(1, .turnEnded(.completed)),
                .turn(2, .turnStarted(.direct("Second."))),
                .turn(2, .turnEnded(.cancelled)),
                .turn(3, .turnStarted(.direct("Fourth."))),
                .turn(3, .turnEnded(.completed)),
            ])
            try await agents.activateGraph()
        }
    }

    @Test func aTurnThatIsStartingIsCancelledWithoutTheModel() async throws {
        try await StreamTestAgents.run { agents in
            let reached = StreamTestValue<Void>()
            let release = StreamTestValue<Void>()
            agents.log.hold(at: { _ in true }, reached: reached, until: release)
            let agentID = try await agents.create(["prompt": .string("Do the work.")])
            await reached.pass()
            #expect(await agents.runtime.cancelAgentTurn(id: agentID, rootSessionID: Self.root) == 1)
            release.open()
            #expect(try await agents.log.untilTurnEnd().last == .turn(1, .turnEnded(.cancelled)))
            #expect(agents.turns.all.isEmpty)
            #expect(try await agents.snapshot(agentID).status == .idle)
        }
    }

    // MARK: - What it refuses

    @Test func onlyAWorkingAgentOfTheSessionWithoutATaskIsCancelled() async throws {
        try await StreamTestAgents.run { agents in
            let runtime = agents.runtime
            let turn = try await agents.start()
            #expect(await runtime.cancelAgentTurn(id: turn.agentID, rootSessionID: "other") == nil)
            #expect(await runtime.cancelAgentTurn(id: "agent_unknown", rootSessionID: Self.root) == nil)
            #expect(!turn.cancelled.isSet)
            turn.finish()
            _ = try await agents.log.untilTurnEnd()
            #expect(await runtime.cancelAgentTurn(id: turn.agentID, rootSessionID: Self.root) == nil)
            #expect(try await agents.snapshot(turn.agentID).latestError == nil)
            #expect(await runtime.closeAgent(id: turn.agentID))
            #expect(await runtime.cancelAgentTurn(id: turn.agentID, rootSessionID: Self.root) == nil)

            try await agents.activateGraph()
            let attempt = try await agents.start(["taskID": .string("a")])
            #expect(await runtime.cancelAgentTurn(id: attempt.agentID, rootSessionID: Self.root) == nil)
            #expect(!attempt.cancelled.isSet)
            #expect(try await agents.snapshot(attempt.agentID).status == .running)
        }
    }
}
