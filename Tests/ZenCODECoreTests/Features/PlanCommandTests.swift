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
    func initialPlanningTurnRequiresPlannerQuestionsBeforeAcceptingFinalPlan() {
        func snapshot(revision: UInt64, output: String) -> DirectSubAgentRuntime.AgentSnapshot {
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
        let finalPlan = snapshot(
            revision: 1,
            output: "Specifiche concordate\n\nImplementation plan\n1. Implement"
        )
        #expect(PlanningCommandKernel.plannerResponse(
            parentResponse: parentResponse,
            snapshots: [finalPlan],
            baseline: initialBaseline,
            rootSessionID: "planning-session"
        ) == nil)

        let question = snapshot(
            revision: 2,
            output: "Planner questions\n1. Which compatibility behavior is required?"
        )
        #expect(PlanningCommandKernel.plannerResponse(
            parentResponse: parentResponse,
            snapshots: [question],
            baseline: initialBaseline,
            rootSessionID: "planning-session"
        )?.snapshot.id == "planner-initial")

        let invalidInitialOutputs = [
            "Planner questions",
            "Planner questions\nWhich compatibility behavior is required?",
            "Planner questions: choose a behavior\n1. Which one?",
            "Planner questions\n1. Which one?\n\nPlanner questions:\n2. Another?",
            "Planner questions\n1. Which one?\n\nPlanner questions: duplicate\n2. Another?",
            "Planner questions\n1. Which one?\n\nSpecifiche concordate\nImplementation plan\n1. Implement",
            "Planner questions\n1. Which one?\n\n## Implementation plan:\n1. Implement",
        ]
        for (offset, output) in invalidInitialOutputs.enumerated() {
            #expect(!PlanningCommandKernel.isPlannerQuestionResponse(output))
            #expect(PlanningCommandKernel.plannerResponse(
                parentResponse: parentResponse,
                snapshots: [snapshot(revision: UInt64(offset + 10), output: output)],
                baseline: initialBaseline,
                rootSessionID: "planning-session"
            ) == nil)
        }
        #expect(PlanningCommandKernel.isPlannerQuestionResponse(
            "\n# Planner questions:\n1) Which compatibility behavior is required?"
        ))
        // The raw validation stays strict about a preamble; only the
        // Planner-authored block extracted by `plannerResponse` is accepted.
        let narratedQuestions = "Intro\nPlanner questions\n1. Which one?"
        #expect(!PlanningCommandKernel.isPlannerQuestionResponse(narratedQuestions))
        #expect(PlanningCommandKernel.plannerResponse(
            parentResponse: parentResponse,
            snapshots: [snapshot(revision: 30, output: narratedQuestions)],
            baseline: initialBaseline,
            rootSessionID: "planning-session"
        )?.response.text == "Planner questions\n1. Which one?")

        var followUpState = PlanningCommandRuntimeState(goal: "harden plan routing")
        followUpState.recordPlannerOutput(
            question.latestOutput!,
            agentID: question.id,
            revision: question.latestOutputRevision
        )
        let recordedReply = followUpState.recordReply("Keep existing clients compatible.")
        #expect(recordedReply)
        let followUpBaseline = PlannerTurnBaseline(
            state: followUpState,
            snapshots: [question],
            rootSessionID: "planning-session"
        )
        #expect(PlanningCommandKernel.plannerResponse(
            parentResponse: parentResponse,
            snapshots: [snapshot(
                revision: 3,
                output: "Specifiche concordate\n\nImplementation plan\n1. Implement"
            )],
            baseline: followUpBaseline,
            rootSessionID: "planning-session"
        )?.response.text.hasPrefix("Specifiche concordate") == true)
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
