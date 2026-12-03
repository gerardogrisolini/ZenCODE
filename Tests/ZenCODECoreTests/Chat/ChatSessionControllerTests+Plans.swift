//
//  ChatSessionControllerTests+Plans.swift
//  ZenCODE
//
//  Controller tests for the /plan and /goal workflow turns, with the planner
//  fixtures they script and the plan-turn fence helper.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

extension ChatSessionControllerTests {
    // MARK: - /plan

    @Test
    func firstPlanTurnWithoutTodoWritesRecordsThePlannerPlanAndHidesTheCoordinator() async throws {
        try await withHarness { harness in
            // `/plan <goal>` opened the discussion: no Planner turn ran yet.
            harness.controller.stateStore.withLock {
                $0.commandState.planBrainstorming = PlanningCommandRuntimeState(goal: planGoal)
            }
            let sessionID = harness.sessionID
            await harness.runtime.append { call in
                await call.onEvent(.thought("Drafting the plan."))
                await call.onEvent(.content("COORDINATOR INTERNAL FINAL"))
                await call.runtime.setPlannerSnapshots([
                    plannerSnapshot(
                        rootSessionID: sessionID,
                        revision: 1,
                        output: "Planner preamble that must not survive.\n\n" + plannerFinalPlan
                    ),
                ])
                return DirectAgentResponse(
                    text: "COORDINATOR INTERNAL FINAL",
                    stopReason: "end_turn",
                    modelID: "coordinator-model"
                )
            }

            let result = try await harness.controller.runTurn(
                harness.request("Plan the chat controller", purpose: .plan(originalGoal: planGoal))
            )

            // Coordinator content is never presented; thoughts still are.
            let events = await harness.presenter.events
            #expect(!events.contains { if case .content = $0 { true } else { false } })
            #expect(events == [
                .turnWillStart(prompt: "Plan the chat controller"),
                .thought("Drafting the plan."),
                .modelTurnDidReturn,
                .turnWillFinish,
            ])

            // The Planner's final plan needs no todo.write and no prior
            // question: its own text replaces the coordinator response, with
            // the progress preamble removed.
            #expect(result.response.text == plannerFinalPlan)
            #expect(result.response.modelID == "planner-model")
            #expect(result.finalAssistantBlock == plannerFinalPlan)

            let plan = try #require(harness.controller.commandState.activePlan)
            #expect(!plan.isApproved)
            #expect(plan.originalGoal == planGoal)
            #expect(plan.consolidatedText == plannerFinalPlan)
            #expect(plan.points.map(\.text) == [
                "Extract the shared chat controller.",
                "Cover the controller with scripted tests.",
            ])
            #expect(plan.points.map(\.status) == [.pending, .pending])
            let allExplicitDependencies = plan.points.allSatisfy { $0.hasExplicitDependencies }
            #expect(allExplicitDependencies)
            #expect(plan.points[1].dependsOn == [plan.points[0].id])
            #expect(plan.id == PlanningCommandKernel.planID(from: plan.points))
            #expect(harness.controller.commandState.planBrainstorming == nil)
            #expect(harness.controller.commandState.queuedPlans.isEmpty)

            // The runtime history carries the Planner output, not the coordinator's.
            let replaced = await harness.runtime.replacedHistories
            #expect(replaced.count == 1)
            #expect(replaced.first?.last?.content == plannerFinalPlan)
            #expect(harness.controller.history.last?.content == plannerFinalPlan)

            let transcript = harness.controller.transcript
            #expect(transcript.contains { $0.role == .assistant && $0.content == plannerFinalPlan })
            #expect(!transcript.contains { $0.content.contains("COORDINATOR INTERNAL") })
        }
    }

    @Test
    func multiPlanTurnWithoutTodoWritesRecordsTheFirstPlanAndQueuesTheOthersThenASinglePlanClearsTheQueue() async throws {
        try await withHarness { harness in
            try await seedPlannerDiscussion(harness)
            let sessionID = harness.sessionID
            await harness.runtime.append { call in
                await call.runtime.setPlannerSnapshots([
                    plannerSnapshot(rootSessionID: sessionID, revision: 2, output: plannerTwoPlanFinalPlan),
                ])
                return DirectAgentResponse(text: "COORDINATOR", stopReason: "end_turn", modelID: "coordinator-model")
            }

            let result = try await harness.controller.runTurn(
                harness.request("Plan the chat controller", purpose: .plan(originalGoal: planGoal))
            )

            #expect(result.response.text == plannerTwoPlanFinalPlan)
            let active = try #require(harness.controller.activePlan)
            #expect(!active.isApproved)
            #expect(active.originalGoal == "Piano 1/2: Shared controller — \(planGoal)")
            #expect(active.consolidatedText == plannerTwoPlanFirstSection)
            #expect(active.points.map(\.text) == [
                "Extract the shared chat controller.",
                "Cover the controller with scripted tests.",
            ])
            #expect(active.points[1].dependsOn == [active.points[0].id])
            let queued = harness.controller.queuedPlans
            #expect(queued.count == 1)
            #expect(queued.first?.originalGoal == "Piano 2/2: Channels — \(planGoal)")
            #expect(queued.first?.consolidatedText == plannerTwoPlanSecondSection)
            #expect(queued.first?.points.map(\.text) == ["Wire the ACP bridge to the controller."])
            #expect(queued.first?.isApproved == false)
            #expect(Set([active.id, queued.first?.id].compactMap { $0 }).count == 2)
            #expect(harness.controller.commandState.planBrainstorming == nil)
            // The whole sequence is the Planner output in the history.
            #expect(harness.controller.history.last?.content == plannerTwoPlanFinalPlan)

            // A later single plan replaces the active plan and clears the queue.
            try await seedPlannerDiscussion(harness)
            await harness.runtime.append { call in
                await call.runtime.setPlannerSnapshots([
                    plannerSnapshot(rootSessionID: sessionID, revision: 2, output: plannerFinalPlan),
                ])
                return DirectAgentResponse(text: "COORDINATOR", stopReason: "end_turn", modelID: "coordinator-model")
            }
            _ = try await harness.controller.runTurn(
                harness.request("Plan it again", purpose: .plan(originalGoal: planGoal))
            )

            let single = try #require(harness.controller.activePlan)
            #expect(single.originalGoal == planGoal)
            #expect(single.consolidatedText == plannerFinalPlan)
            #expect(single.points.map(\.text) == [
                "Extract the shared chat controller.",
                "Cover the controller with scripted tests.",
            ])
            #expect(harness.controller.queuedPlans.isEmpty)
        }
    }

    @Test
    func planWithoutDependencyLinesIsRecordedAsATextOnlyPlanWithoutAnError() async throws {
        try await withHarness { harness in
            try await seedPlannerDiscussion(harness)
            let sessionID = harness.sessionID
            await harness.runtime.append { call in
                await call.runtime.setPlannerSnapshots([
                    plannerSnapshot(
                        rootSessionID: sessionID,
                        revision: 2,
                        output: plannerPlanWithoutDependencies
                    ),
                ])
                return DirectAgentResponse(text: "COORDINATOR", stopReason: "end_turn", modelID: "coordinator-model")
            }

            let result = try await harness.controller.runTurn(
                harness.request("Plan the chat controller", purpose: .plan(originalGoal: planGoal))
            )

            #expect(result.response.text == plannerPlanWithoutDependencies)
            let plan = try #require(harness.controller.activePlan)
            #expect(!plan.isApproved)
            #expect(plan.originalGoal == planGoal)
            #expect(plan.consolidatedText == plannerPlanWithoutDependencies)
            // A text-only plan receives its single task at approval.
            #expect(plan.points.isEmpty)
            #expect(harness.controller.queuedPlans.isEmpty)
            #expect(harness.controller.commandState.planBrainstorming == nil)
            #expect(harness.controller.history.last?.content == plannerPlanWithoutDependencies)
        }
    }

    @Test
    func plannerTextWithoutPlanHeadingsKeepsTheDiscussionAwaitingTheAnswer() async throws {
        try await withHarness { harness in
            try await seedPlannerDiscussion(harness)
            let sessionID = harness.sessionID
            await harness.runtime.append { call in
                await call.runtime.setPlannerSnapshots([
                    plannerSnapshot(
                        rootSessionID: sessionID,
                        revision: 2,
                        output: plannerDiscussionOnly
                    ),
                ])
                return DirectAgentResponse(text: "COORDINATOR", stopReason: "end_turn", modelID: "coordinator-model")
            }

            let result = try await harness.controller.runTurn(
                harness.request("Plan the chat controller", purpose: .plan(originalGoal: planGoal))
            )

            // No plan is recorded: the Planner's message is a discussion.
            #expect(result.response.text == plannerDiscussionOnly)
            #expect(harness.controller.activePlan == nil)
            let discussion = try #require(harness.controller.commandState.planBrainstorming)
            #expect(discussion.isAwaitingReply)
            #expect(discussion.pendingPlannerMessage == plannerDiscussionOnly)
            #expect(discussion.exchanges.map(\.userReply) == ["All Apple platforms."])
            #expect(harness.controller.history.last?.content == plannerDiscussionOnly)

            // The next user line is relayed to that same Planner.
            let outcome = await harness.controller.pendingReplyAction(
                for: "Keep the ACP bridge compatible."
            )
            guard case let .startTurn(prompt, purpose, _) = try #require(outcome?.action) else {
                Issue.record("a Planner discussion awaiting a reply must route the line to its Planner")
                return
            }
            #expect(purpose == .plan(originalGoal: planGoal))
            #expect(prompt.contains("using agent id \"plan-author-1\""))
            #expect(prompt.contains("Keep the ACP bridge compatible."))
            #expect(prompt.contains("Question block 1:"))
        }
    }

    @Test
    func aPlannerStillPendingAtTheEndOfTheTurnIsAwaitedAndItsOutputIsUsed() async throws {
        try await withHarness { harness in
            try await seedPlannerDiscussion(harness)
            let sessionID = harness.sessionID
            let settled = plannerSnapshot(rootSessionID: sessionID, revision: 2, output: plannerFinalPlan)
            await harness.runtime.append { call in
                await call.runtime.setPlannerSnapshots([
                    plannerSnapshot(
                        rootSessionID: sessionID,
                        revision: 1,
                        output: "",
                        pending: true,
                        status: .running
                    ),
                ])
                return DirectAgentResponse(text: "COORDINATOR", stopReason: "end_turn", modelID: "coordinator-model")
            }
            await harness.runtime.setSubAgentSnapshotReadHook { _ in
                await harness.runtime.setPlannerSnapshots([settled])
            }

            let result = try await harness.controller.runTurn(
                harness.request("Plan the chat controller", purpose: .plan(originalGoal: planGoal))
            )

            #expect(result.response.text == plannerFinalPlan)
            #expect(try #require(harness.controller.activePlan).consolidatedText == plannerFinalPlan)
            #expect(await harness.runtime.subAgentSnapshotReadCount >= 2)
        }
    }

    // MARK: - /goal

    @Test
    func workflowTurnWithAnOpenGraphContinuesAutomaticallyWithTheContinuationPrompt() async throws {
        try await withHarness { harness in
            let goal = "Ship the chat controller"
            let graph = try await harness.runtime.taskOrchestrator.createGraph(
                sessionID: harness.sessionID,
                id: "workflow_chat_controller",
                source: .workflow,
                state: .active,
                tasks: [],
                originalGoal: goal
            )
            harness.controller.stateStore.withLock {
                $0.commandState.activeWorkflow = WorkflowCommandRuntimeState(
                    goal: goal,
                    graphID: graph.id
                )
            }
            let sessionID = harness.sessionID
            let question = "Which target should I use?"
            await harness.runtime.append { call in
                // The graph stays running: no clarification, no completion.
                await call.onEvent(.content("Planning the work."))
                return DirectAgentResponse(text: "Planning the work.", stopReason: "end_turn", modelID: "m")
            }
            await harness.runtime.append { call in
                let orchestrator = call.runtime.taskOrchestrator
                let current = try #require(try await orchestrator.graphSnapshot(
                    sessionID: sessionID,
                    graphID: graph.id
                ))
                try await orchestrator.updateWorkflow(
                    sessionID: sessionID,
                    graphID: graph.id,
                    state: .awaitingUser,
                    message: question,
                    expectedRevision: current.revision
                )
                await call.onEvent(.content(question))
                return DirectAgentResponse(text: question, stopReason: "end_turn", modelID: "m")
            }
            let instructions = CallCounter()
            let attachment = AgentRuntimeAttachment(
                kind: .image,
                data: Data([0x01]),
                contentType: "image/png",
                originalFilename: "shot.png"
            )

            let result = try await harness.controller.runTurn(harness.request(
                "Start the goal",
                purpose: .workflow(originalGoal: goal, graphID: graph.id),
                attachments: [attachment],
                turnInstructionProvider: { "instruction-\(instructions.next())" }
            ))

            let prompts = await harness.runtime.prompts
            #expect(prompts.count == 2)
            #expect(prompts.first == "Start the goal")
            #expect(prompts.last == PlanningCommandKernel.workflowAutomaticContinuationPrompt(
                goal: goal,
                graph: graph
            ))
            #expect(prompts.last?.contains("Continue the active /goal workflow automatically") == true)
            #expect(prompts.last?.contains("Active workflow task graph: \(graph.id)") == true)
            // Attachments belong to the first request only, and the turn
            // instruction is evaluated again for the continuation.
            #expect(await harness.runtime.attachmentCounts == [1, 0])
            #expect(await harness.runtime.turnInstructions == ["instruction-1", "instruction-2"])

            #expect(await harness.presenter.events == [
                .turnWillStart(prompt: "Start the goal"),
                .content("Planning the work."),
                .modelTurnDidReturn,
                .continueAutomatically,
                .content(question),
                .modelTurnDidReturn,
                .turnWillFinish,
                .workflowNotice(.awaitingReply(graphID: graph.id, pendingTaskCount: 0)),
            ])
            #expect(result.finalAssistantBlock == question)
            let workflow = try #require(harness.controller.commandState.activeWorkflow)
            #expect(workflow.isAwaitingReply)
            #expect(workflow.pendingSignal?.transcriptMessage == question)
        }
    }

    /// Changing the session or cancelling the active turn fences the plan turn.
    @Test(arguments: [false, true])
    func changingTheSessionDuringAPlanTurnDoesNotRecordThePlannerPlan(cancelling: Bool) async throws {
        try await runFencedPlanTurn { harness in
            if cancelling {
                harness.controller.cancelActiveTurn()
            } else {
                harness.controller.sessionID = "another-session"
            }
        }
    }

    /// Runs a `/plan` turn parked mid-flight, applies `invalidate`, then lets
    /// it finish: the obsolete turn must fail as cancelled and record no plan.
    private func runFencedPlanTurn(
        invalidate: @escaping @Sendable @ChatSessionActor (ChatControllerHarness) -> Void
    ) async throws {
        try await withHarness { harness in
            try await seedPlannerDiscussion(harness)
            let sessionID = harness.sessionID
            let gate = TurnGate()
            await harness.runtime.append { call in
                try await gate.parkUntilReleased()
                await call.runtime.setPlannerSnapshots([
                    plannerSnapshot(rootSessionID: sessionID, revision: 2, output: plannerFinalPlan),
                ])
                return DirectAgentResponse(text: "COORDINATOR", stopReason: "end_turn", modelID: "m")
            }
            let request = harness.request("Plan the chat controller", purpose: .plan(originalGoal: planGoal))
            let controller = harness.controller
            let turn = Task { try await controller.runTurn(request) }

            await gate.waitUntilParked()
            invalidate(harness)
            gate.release()

            do {
                _ = try await turn.value
                Issue.record("an invalidated /plan turn must not succeed")
            } catch let failure as ChatTurnFailure {
                #expect(failure.isCancellation)
            }
            #expect(harness.controller.commandState.activePlan == nil)
            #expect(harness.controller.commandState.planBrainstorming == nil)
            #expect(await harness.runtime.replacedHistories.isEmpty)
            #expect(harness.controller.transcript.isEmpty)
        }
    }
}

// MARK: - Fixtures

private let planGoal = "Extract the shared chat controller"

private let plannerQuestion = """
Planner questions
1. Which platforms must the controller support?
"""

private let plannerFinalPlan = """
Specifiche concordate
- The controller is shared by the terminal, ACP, and headless channels.

Implementation plan
1. Extract the shared chat controller.
   Dependencies: none
2. Cover the controller with scripted tests.
   Dependencies: 1
"""

/// A final plan the strict point parser refuses: no `Dependencies:` line.
private let plannerPlanWithoutDependencies = """
Specifiche concordate
- The controller is shared by the terminal, ACP, and headless channels.

Implementation plan
1. Extract the shared chat controller.
2. Cover the controller with scripted tests.
"""

/// Planner text without any plan heading: a discussion awaiting the user.
private let plannerDiscussionOnly = """
Before drafting the plan I need to confirm the supported platforms.
"""

private let plannerTwoPlanFirstSection = """
Piano 1/2: Shared controller

Specifiche concordate
- The controller is shared by the terminal, ACP, and headless channels.

Implementation plan
1. Extract the shared chat controller.
   Dependencies: none
2. Cover the controller with scripted tests.
   Dependencies: 1
"""

private let plannerTwoPlanSecondSection = """
Piano 2/2: Channels

Specifiche concordate
- Every channel adopts the controller.

Implementation plan
1. Wire the ACP bridge to the controller.
   Dependencies: none
"""

/// A two-plan Planner output: one `Piano N/2` section per plan.
private let plannerTwoPlanFinalPlan = plannerTwoPlanFirstSection + "\n\n" + plannerTwoPlanSecondSection

private func plannerSnapshot(
    rootSessionID: String,
    revision: UInt64,
    output: String,
    pending: Bool = false,
    status: DirectSubAgentRuntime.Status = .idle
) -> DirectSubAgentRuntime.AgentSnapshot {
    DirectSubAgentRuntime.AgentSnapshot(
        id: "plan-author-1",
        rootSessionID: rootSessionID,
        name: PlanningCommandKernel.planAuthorAgentName,
        profileID: AgentProfileRole.planner.rawValue,
        profileRole: .planner,
        status: status,
        pending: pending,
        modelID: "planner-model",
        latestOutput: output,
        latestOutputRevision: revision,
        latestError: nil,
        createdAt: Date(timeIntervalSince1970: 1),
        updatedAt: Date(timeIntervalSince1970: Double(revision + 1))
    )
}

/// Leaves the controller in the middle of a `/plan` discussion: an earlier
/// Planner turn asked a question and the user answered, so the next output
/// belongs to the same Planner. The sub-agent is reported idle at revision 1.
@ChatSessionActor
private func seedPlannerDiscussion(_ harness: ChatControllerHarness) async throws {
    var discussion = PlanningCommandRuntimeState(goal: planGoal)
    discussion.recordPlannerOutput(plannerQuestion, agentID: "plan-author-1", revision: 1)
    let didRecordReply = discussion.recordReply("All Apple platforms.")
    #expect(didRecordReply)
    harness.controller.stateStore.withLock { $0.commandState.planBrainstorming = discussion }
    await harness.runtime.setPlannerSnapshots([
        plannerSnapshot(rootSessionID: harness.sessionID, revision: 1, output: plannerQuestion),
    ])
}

private final class CallCounter: Sendable {
    private let storage = Mutex(0)

    func next() -> Int {
        storage.withLock { value in
            value += 1
            return value
        }
    }
}
