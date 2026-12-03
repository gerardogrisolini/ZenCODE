//
//  PlanCommandTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 01/07/26.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@ChatSessionActor
@Suite
struct PlanCommandTests {

    @Test
    func planningRuntimeStateTransitionsAcrossMultipleQuestionBlocks() throws {
        var state = PlanningCommandRuntimeState(
            goal: "  clarify shared routing  ",
            collectionID: UUID(uuidString: "00000000-0000-0000-0000-000000000123")!
        )
        #expect(state.goal == "clarify shared routing")
        #expect(!state.isAwaitingReply)
        let acceptedEarlyReply = state.recordReply("too early")
        #expect(!acceptedEarlyReply)

        state.recordPlannerOutput(
            "# Planner questions\n1. First decision?",
            agentID: "planner-1",
            revision: 4
        )
        #expect(state.isAwaitingReply)
        let acceptedFirstReply = state.recordReply("Use the recommended choice.")
        #expect(acceptedFirstReply)
        #expect(state.exchanges.count == 1)
        #expect(!state.isAwaitingReply)

        state.recordPlannerOutput(
            "Planner questions:\n1. Remaining decision?",
            agentID: "planner-1",
            revision: 5
        )
        let acceptedSecondReply = state.recordReply("Keep it runtime-only.")
        #expect(acceptedSecondReply)
        #expect(state.exchanges.map(\.userReply) == [
            "Use the recommended choice.",
            "Keep it runtime-only.",
        ])
    }

    @Test
    func plannerFreshnessReusesAvailableAuthorAndAllowsRecreationOnlyAfterClosure() throws {
        func snapshot(
            id: String,
            status: DirectSubAgentRuntime.Status,
            revision: UInt64,
            output: String
        ) -> DirectSubAgentRuntime.AgentSnapshot {
            DirectSubAgentRuntime.AgentSnapshot(
                id: id,
                rootSessionID: "planning-session",
                name: PlanningCommandKernel.planAuthorAgentName,
                profileID: AgentProfileRole.planner.rawValue,
                profileRole: .planner,
                status: status,
                pending: false,
                latestOutput: output,
                latestOutputRevision: revision,
                latestError: nil,
                createdAt: Date(timeIntervalSince1970: 1),
                updatedAt: Date(timeIntervalSince1970: Double(revision + 1))
            )
        }

        var state = PlanningCommandRuntimeState(goal: "reuse planner")
        state.recordPlannerOutput(
            "Planner questions\n1. Choice?",
            agentID: "planner-existing",
            revision: 2
        )
        let available = snapshot(
            id: "planner-existing",
            status: .idle,
            revision: 2,
            output: "Planner questions\n1. Choice?"
        )
        let availableBaseline = PlannerTurnBaseline(
            state: state,
            snapshots: [available],
            rootSessionID: "planning-session"
        )
        let improperReplacement = snapshot(
            id: "planner-replacement",
            status: .idle,
            revision: 1,
            output: "Replacement output"
        )
        #expect(PlanningCommandKernel.freshPlannerSnapshot(
            from: [available, improperReplacement],
            baseline: availableBaseline,
            rootSessionID: "planning-session"
        ) == nil)

        let updatedExisting = snapshot(
            id: "planner-existing",
            status: .idle,
            revision: 3,
            output: "Specifiche concordate\n\nImplementation plan\n1. Implement"
        )
        #expect(PlanningCommandKernel.freshPlannerSnapshot(
            from: [updatedExisting, improperReplacement],
            baseline: availableBaseline,
            rootSessionID: "planning-session"
        )?.id == "planner-existing")

        let closedBaseline = PlannerTurnBaseline(
            state: state,
            snapshots: [snapshot(
                id: "planner-existing",
                status: .closed,
                revision: 2,
                output: "Planner questions\n1. Choice?"
            )],
            rootSessionID: "planning-session"
        )
        #expect(PlanningCommandKernel.freshPlannerSnapshot(
            from: [improperReplacement],
            baseline: closedBaseline,
            rootSessionID: "planning-session"
        )?.id == "planner-replacement")
    }

    @Test
    func firstPlanningTurnAcceptsThePlannerFinalPlanAndDropsTheProgressPreamble() {
        func snapshot(
            revision: UInt64,
            output: String
        ) -> DirectSubAgentRuntime.AgentSnapshot {
            DirectSubAgentRuntime.AgentSnapshot(
                id: "planner-initial",
                rootSessionID: "planning-session",
                name: PlanningCommandKernel.planAuthorAgentName,
                profileID: AgentProfileRole.planner.rawValue,
                profileRole: .planner,
                status: .idle,
                pending: false,
                latestOutput: output,
                latestOutputRevision: revision,
                latestError: nil,
                createdAt: Date(timeIntervalSince1970: 1),
                updatedAt: Date(timeIntervalSince1970: 2)
            )
        }

        let initialBaseline = PlannerTurnBaseline(
            state: PlanningCommandRuntimeState(goal: "harden plan routing"),
            snapshots: [],
            rootSessionID: "planning-session"
        )
        let parentResponse = DirectAgentResponse(
            text: "Coordinator response must not be used.",
            stopReason: "stop",
            modelID: "coordinator"
        )
        let planText = "Specifiche concordate\n\nImplementation plan\n1. Implement"
        let finalPlan = snapshot(revision: 1, output: planText)

        // No mandatory first question: the Planner's plan is the turn result.
        let accepted = PlanningCommandKernel.plannerResponse(
            parentResponse: parentResponse,
            snapshots: [finalPlan],
            baseline: initialBaseline,
            rootSessionID: "planning-session"
        )
        #expect(accepted?.response.text == planText)
        #expect(accepted?.snapshot.id == "planner-initial")
        #expect(PlanningCommandKernel.isPlannerPlanResponse(planText))

        // The progress commentary before the plan headings is dropped.
        let narratedPlan = "Working on it.\n\n" + planText
        #expect(PlanningCommandKernel.plannerResponse(
            parentResponse: parentResponse,
            snapshots: [snapshot(revision: 2, output: narratedPlan)],
            baseline: initialBaseline,
            rootSessionID: "planning-session"
        )?.response.text == planText)

        // The same output revision the baseline already recorded is stale.
        var followUpState = PlanningCommandRuntimeState(goal: "harden plan routing")
        followUpState.recordPlannerOutput(planText, agentID: "planner-initial", revision: 2)
        #expect(!followUpState.isAwaitingReply)
        let followUpBaseline = PlannerTurnBaseline(
            state: followUpState,
            snapshots: [snapshot(revision: 2, output: planText)],
            rootSessionID: "planning-session"
        )
        #expect(PlanningCommandKernel.plannerResponse(
            parentResponse: parentResponse,
            snapshots: [snapshot(revision: 2, output: planText)],
            baseline: followUpBaseline,
            rootSessionID: "planning-session"
        ) == nil)
        #expect(PlanningCommandKernel.plannerResponse(
            parentResponse: parentResponse,
            snapshots: [snapshot(revision: 3, output: planText)],
            baseline: followUpBaseline,
            rootSessionID: "planning-session"
        )?.response.text == planText)
    }

    @Test
    func plannerQuestionsStayStrictAndTextWithoutPlanHeadingsIsADiscussion() {
        let invalidQuestions = [
            "Planner questions",
            "Planner questions\nWhich compatibility behavior is required?",
            "Planner questions: choose a behavior\n1. Which one?",
            "Planner questions\n1. Which one?\n\nPlanner questions:\n2. Another?",
            "Planner questions\n1. Which one?\n\nPlanner questions: duplicate\n2. Another?",
            "Planner questions\n1. Which one?\n\nSpecifiche concordate\nImplementation plan\n1. Implement",
            "Planner questions\n1. Which one?\n\n## Implementation plan:\n1. Implement",
            "Intro\nPlanner questions\n1. Which one?",
        ]
        for output in invalidQuestions {
            #expect(!PlanningCommandKernel.isPlannerQuestionResponse(output))
        }
        #expect(PlanningCommandKernel.isPlannerQuestionResponse(
            "\n# Planner questions:\n1) Which compatibility behavior is required?"
        ))

        let question = "Planner questions\n1. Which compatibility behavior is required?"
        let discussion = "I need one more detail before drafting the plan."
        #expect(!PlanningCommandKernel.isPlannerPlanResponse(question))
        #expect(!PlanningCommandKernel.isPlannerPlanResponse(discussion))
        #expect(PlanningCommandKernel.isPlannerPlanResponse(
            "Piano 1/2: First\n\nSpecifiche concordate\nImplementation plan\n1. Implement"
        ))
        #expect(PlanningCommandKernel.isPlannerPlanResponse(
            "## Implementation plan\n1. Implement"
        ))

        // Questions and headless text keep the discussion open; a plan closes it.
        var state = PlanningCommandRuntimeState(goal: "harden plan routing")
        state.recordPlannerOutput(question, agentID: "planner-1", revision: 1)
        #expect(state.isAwaitingReply)
        state.recordPlannerOutput(discussion, agentID: "planner-1", revision: 2)
        #expect(state.isAwaitingReply)
        #expect(state.pendingPlannerMessage == discussion)
        state.recordPlannerOutput(
            "Specifiche concordate\n\nImplementation plan\n1. Implement",
            agentID: "planner-1",
            revision: 3
        )
        #expect(!state.isAwaitingReply)
    }

    @Test
    func continuationPromptRelaysTheReplyToTheExistingPlannerAndRecreatesOnlyWhenMissing() {
        let planners = [
            AgentProfile(id: "planner", name: "Planner", role: .planner),
        ]
        var state = PlanningCommandRuntimeState(goal: "harden plan routing")
        state.recordPlannerOutput(
            "Planner questions\n1. Which compatibility behavior is required?",
            agentID: "planner-1",
            revision: 2
        )
        let recordedReply = state.recordReply("Keep existing clients compatible.")
        #expect(recordedReply)

        let continuation = PlanningCommandKernel.planContinuationPrompt(
            state: state,
            planners: planners
        )
        #expect(continuation.contains("Original planning goal: harden plan routing"))
        #expect(continuation.contains("Keep existing clients compatible."))
        #expect(continuation.contains("using agent id \"planner-1\""))
        #expect(continuation.contains(PlanningCommandKernel.plannerWaitInstruction))
        #expect(continuation.contains("Question block 1:"))
        #expect(continuation.contains("Operator reply 1:"))
        #expect(!continuation.contains("mandatory"))

        // Without a known Planner the runtime creates one and hands it the
        // existing transcript.
        var recreated = PlanningCommandRuntimeState(goal: "harden plan routing")
        recreated.recordPlannerOutput(
            "Planner questions\n1. Which compatibility behavior is required?",
            agentID: "",
            revision: 0
        )
        let recordedReplyWhenRecreating = recreated.recordReply("Keep existing clients compatible.")
        #expect(recordedReplyWhenRecreating)
        let recreation = PlanningCommandKernel.planContinuationPrompt(
            state: recreated,
            planners: planners
        )
        #expect(recreation.contains("Call agent.create once with one agent named \"plan-author\""))
        #expect(recreation.contains("profile \"planner\""))
        #expect(recreation.contains("Question block 1:"))
    }

    @Test
    func derivedPlanPointsPreserveNormalizationAndRejectEveryInvalidDependencyShape() throws {
        func text(firstDependencies: String, secondDependencies: String) -> String {
            """
            Specifiche concordate
            Keep the scope.

            Implementation plan
            1.   Inspect the workspace.\("  ")
               Keep existing constraints.
               Dependencies: \(firstDependencies)
            2. Validate the result.
               Dependencies: \(secondDependencies)
            """
        }
        let points = try #require(PlanningCommandKernel.planPoints(
            derivedFromFinalText: text(firstDependencies: "none", secondDependencies: "[1]"),
            identifierToken: "ab-1"
        ))
        #expect(points.map(\.id) == ["plan-ab1-1", "plan-ab1-2"])
        #expect(points.map(\.text) == [
            "Inspect the workspace.\nKeep existing constraints.", "Validate the result.",
        ])
        #expect(points.map(\.status) == [.pending, .pending])
        #expect(points.map(\.dependsOn) == [[], ["plan-ab1-1"]])
        #expect(points.allSatisfy { $0.hasExplicitDependencies })
        for (first, second) in [
            ("none", "0"), ("none", "-1"), ("none", "3"), ("none", "1, 1"),
            ("1", "none"), ("none", "2"), ("2", "1"), ("none", "invalid"),
        ] {
            #expect(PlanningCommandKernel.planPoints(
                derivedFromFinalText: text(firstDependencies: first, secondDependencies: second),
                identifierToken: "ab-1"
            ) == nil)
        }
    }
}
