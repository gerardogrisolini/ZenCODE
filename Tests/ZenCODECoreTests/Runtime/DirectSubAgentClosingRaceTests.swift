//
//  DirectSubAgentClosingRaceTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/12/26.
//
//  An agent that is closed while its turn ends: whoever comes first decides, and
//  the other changes nothing.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct DirectSubAgentClosingRaceTests {
    private static let root = StreamTestAgents.root

    /// Only an agent that works, whatever its kind, and only for its own session.
    @Test func onlyAWorkingAgentOfTheSessionIsClosed() async throws {
        try await StreamTestAgents.run { agents in
            let runtime = agents.runtime
            #expect(await runtime.closeAgentIfWorking(id: "agent_unknown", rootSessionID: Self.root) == false)
            try await agents.activateGraph()
            let turn = try await agents.start(["taskID": .string("a")])
            #expect(await runtime.closeAgentIfWorking(id: turn.agentID, rootSessionID: "other") == false)
            #expect(!turn.cancelled.isSet)

            // Its end is being recorded, and then it rests.
            let (reached, release) = (StreamTestValue<Void>(), StreamTestValue<Void>())
            agents.log.hold(at: { $0.kind == .turnEnded(.completed) }, reached: reached, until: release)
            turn.finish()
            await reached.pass()
            #expect(await runtime.closeAgentIfWorking(id: turn.agentID, rootSessionID: Self.root) == false)
            // More work is waiting: that is stopped with the agent.
            try await runtime.queuePrompt("Next.", for: turn.agentID)
            #expect(await runtime.closeAgentIfWorking(id: turn.agentID, rootSessionID: Self.root))
            release.open()
            #expect(try await agents.snapshot(turn.agentID).status == .closed)
            #expect(agents.turns.all.count == 1)
            #expect(await runtime.closeAgentIfWorking(id: turn.agentID, rootSessionID: Self.root) == false)

            let working = try await agents.start(["taskID": .string("b")])
            #expect(await runtime.closeAgentIfWorking(id: working.agentID, rootSessionID: Self.root))
            #expect(working.cancelled.isSet)
            #expect(try await agents.snapshot(working.agentID).status == .closed)
            let task = try await agents.orchestrator.task(sessionID: Self.root, taskID: "b").task
            #expect(task.statusReason == "Delegated sub-agent closed.")
        }
    }

    /// The close comes while the answer of the turn is on its way to the operator,
    /// between the two writes that record the end: an agent without a task would
    /// be idle again, and one whose attempt completed would be back in standby.
    @Test(arguments: [nil, "a"])
    func anAgentClosedWhileItsTurnEndsStaysClosed(taskID: String?) async throws {
        try await StreamTestAgents.run { agents in
            let runtime = agents.runtime
            if taskID != nil { try await agents.activateGraph() }
            let first = try await agents.start(taskID.map { ["taskID": .string($0)] } ?? [:])
            let agentID = first.agentID
            first.finish()
            _ = try await agents.log.untilTurnEnd()

            try await runtime.queuePrompt("Report.", for: agentID, repliesToOperator: true)
            let turn = try await agents.turns.next()
            let loop = try #require(await runtime.agents[agentID]?.runTask)
            let closing = StreamTestValue<Task<Bool, Never>>()
            // Called in the middle of the delivery, which the loop waits for: the
            // close is in the queue of the runtime before the loop is.
            _ = await runtime.sharedChat.deliverySignal.observe(
                participantID: AgentSharedChat.operatorID(for: Self.root)
            ) {
                closing.set(.success(Task.immediate { await runtime.closeAgent(id: agentID) }))
            }
            turn.finish("Reported.")
            #expect(try await closing.get().value)
            await loop.value
            let agent = try await agents.snapshot(agentID)
            #expect(agent.status == .closed)
            #expect(agent.latestOutput == "Reported.")
            #expect(agents.log.all.last == .turn(2, .turnStarted(.direct("Report."))))
        }
    }
}
