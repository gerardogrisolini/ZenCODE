//
//  PlanCommandTests+Collector.swift
//  ZenCODE
//
//  Plan command tests for the shared planning kernel: structured planner
//  responses, and the derivation of plan points and sections from the
//  Planner's final text.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

extension PlanCommandTests {
    @Test
    func sharedKernelRejectsTextTaskMismatchAndInvalidDependencyBootstrap() {
        let text = """
        Specifiche concordate
        - Keep compatibility.

        Implementation plan
        1. Implement shared routing.
           Dependencies: none
        2. Validate every frontend.
           Dependencies: 1
        """
        let coherent = [
            TerminalSessionPlanPoint(
                id: "plan-coherent-1",
                text: "Implement shared routing.",
                dependsOn: [],
                hasExplicitDependencies: true
            ),
            TerminalSessionPlanPoint(
                id: "plan-coherent-2",
                text: "Validate every frontend.",
                dependsOn: ["plan-coherent-1"],
                hasExplicitDependencies: true
            ),
        ]
        #expect(PlanningCommandKernel.structuredPlanOutputIsCoherent(
            text: text,
            points: coherent
        ))
        #expect(!PlanningCommandKernel.structuredPlanOutputIsCoherent(
            text: text,
            points: [coherent[0]]
        ))

        var wrongText = coherent
        wrongText[1] = TerminalSessionPlanPoint(
            id: "plan-coherent-2",
            text: "Publish a release instead.",
            dependsOn: ["plan-coherent-1"],
            hasExplicitDependencies: true
        )
        #expect(!PlanningCommandKernel.structuredPlanOutputIsCoherent(
            text: text,
            points: wrongText
        ))

        var wrongDependencies = coherent
        wrongDependencies[1] = TerminalSessionPlanPoint(
            id: "plan-coherent-2",
            text: "Validate every frontend.",
            dependsOn: [],
            hasExplicitDependencies: true
        )
        #expect(!PlanningCommandKernel.structuredPlanOutputIsCoherent(
            text: text,
            points: wrongDependencies
        ))

        var terminalStatus = coherent
        terminalStatus[0] = TerminalSessionPlanPoint(
            id: "plan-coherent-1",
            text: "Implement shared routing.",
            status: .completed,
            dependsOn: [],
            hasExplicitDependencies: true
        )
        #expect(!PlanningCommandKernel.structuredPlanOutputIsCoherent(
            text: text,
            points: terminalStatus
        ))

        var mixedToken = coherent
        mixedToken[1] = TerminalSessionPlanPoint(
            id: "plan-other-2",
            text: "Validate every frontend.",
            dependsOn: ["plan-coherent-1"],
            hasExplicitDependencies: true
        )
        #expect(!PlanningCommandKernel.structuredPlanOutputIsCoherent(
            text: text,
            points: mixedToken
        ))
        #expect(!PlanningCommandKernel.structuredPlanOutputIsCoherent(
            text: "1. Implement shared routing.",
            points: [coherent[0]]
        ))
        for invalidDependency in ["2", "1, 1", "3"] {
            #expect(!PlanningCommandKernel.structuredPlanOutputIsCoherent(
                text: text.replacingOccurrences(
                    of: "Dependencies: 1",
                    with: "Dependencies: \(invalidDependency)"
                ),
                points: coherent
            ))
        }

        let symbolText = """
        Specifiche concordate
        - Preserve concrete identifiers.

        Implementation plan
        1. Update `foo_bar.swift` and preserve C# behavior.
           Dependencies: none
        """
        let symbolPoint = TerminalSessionPlanPoint(
            id: "plan-symbol-1",
            text: "Update `foo_bar.swift` and preserve C# behavior.",
            dependsOn: [],
            hasExplicitDependencies: true
        )
        #expect(PlanningCommandKernel.structuredPlanOutputIsCoherent(
            text: symbolText,
            points: [symbolPoint]
        ))
        #expect(!PlanningCommandKernel.structuredPlanOutputIsCoherent(
            text: symbolText,
            points: [TerminalSessionPlanPoint(
                id: "plan-symbol-1",
                text: "Update foobar.swift and preserve C behavior.",
                dependsOn: [],
                hasExplicitDependencies: true
            )]
        ))

        let cyclic = [
            TerminalSessionPlanPoint(
                id: "plan-cycle-1",
                text: "Implement shared routing.",
                dependsOn: ["plan-cycle-2"],
                hasExplicitDependencies: true
            ),
            TerminalSessionPlanPoint(
                id: "plan-cycle-2",
                text: "Validate every frontend.",
                dependsOn: ["plan-cycle-1"],
                hasExplicitDependencies: true
            ),
        ]
        #expect(!PlanningCommandKernel.structuredPlanOutputIsCoherent(
            text: text,
            points: cyclic
        ))
    }

    private static let twoPlanPlannerFinalText = """
    Piano 1/2: Modello condiviso

    Specifiche concordate
    - Keep compatibility.

    Implementation plan
    1. Add the shared model.
       Dependencies: none
    2. Wire the TUI command.
       Dependencies: 1

    Piano 2/2: Validazione

    Specifiche concordate
    - Validate every frontend.

    Implementation plan
    1. Validate the ACP bridge.
       Dependencies: none
    """

    private static let twoPlanFirstSectionText = """
    Piano 1/2: Modello condiviso

    Specifiche concordate
    - Keep compatibility.

    Implementation plan
    1. Add the shared model.
       Dependencies: none
    2. Wire the TUI command.
       Dependencies: 1
    """

    private static let twoPlanSecondSectionText = """
    Piano 2/2: Validazione

    Specifiche concordate
    - Validate every frontend.

    Implementation plan
    1. Validate the ACP bridge.
       Dependencies: none
    """

    @Test
    func promotedMultiPlanResponseYieldsOnePlanPerSection() throws {
        let createdAt = Date(timeIntervalSince1970: 1_000)
        let messages = [
            AgentRuntimeMessage(role: .user, content: "Ship the shared routing"),
            AgentRuntimeMessage(role: .assistant, content: Self.twoPlanPlannerFinalText),
        ]

        let plans = PlanningCommandKernel.plansFromLatestAssistantMessage(
            in: messages,
            createdAt: createdAt
        )
        #expect(plans.count == 2)
        #expect(plans.map(\.originalGoal) == [
            "Piano 1/2: Modello condiviso — Ship the shared routing",
            "Piano 2/2: Validazione — Ship the shared routing",
        ])
        #expect(plans.map(\.consolidatedText) == [
            Self.twoPlanFirstSectionText,
            Self.twoPlanSecondSectionText,
        ])
        #expect(plans.map { $0.points.map(\.text) } == [
            ["Add the shared model.", "Wire the TUI command."],
            ["Validate the ACP bridge."],
        ])
        #expect(plans.allSatisfy { $0.id == PlanningCommandKernel.planID(from: $0.points) })
        #expect(Set(plans.map(\.id)).count == 2)
        #expect(plans.allSatisfy { $0.createdAt == createdAt && !$0.isApproved })
        #expect(plans[1].points.first?.dependsOn == [])
    }

    @Test
    func plannerTextPlansKeepTheirStructureOrFallBackToASingleTextOnlyPlan() throws {
        let createdAt = Date(timeIntervalSince1970: 2_000)

        // Every plan section keeps its own strict points.
        let sections = ChatSessionController.plans(
            fromPlannerText: Self.twoPlanPlannerFinalText,
            originalGoal: "Ship the shared routing",
            createdAt: createdAt
        )
        #expect(sections.count == 2)
        #expect(sections.map(\.originalGoal) == [
            "Piano 1/2: Modello condiviso — Ship the shared routing",
            "Piano 2/2: Validazione — Ship the shared routing",
        ])
        #expect(sections.map { $0.points.map(\.text) } == [
            ["Add the shared model.", "Wire the TUI command."],
            ["Validate the ACP bridge."],
        ])
        #expect(sections[0].points[1].dependsOn == [sections[0].points[0].id])

        // A final plan the strict parser refuses is still a plan: one text-only
        // plan, with no points and no error, that receives one task at approval.
        let textOnly = """
        Specifiche concordate
        - Keep compatibility.

        Implementation plan
        1. Add the shared model.
        2. Wire the TUI command.
        """
        let plans = ChatSessionController.plans(
            fromPlannerText: textOnly,
            originalGoal: "Ship the shared routing",
            createdAt: createdAt
        )
        let plan = try #require(plans.first)
        #expect(plans.count == 1)
        #expect(plan.originalGoal == "Ship the shared routing")
        #expect(plan.consolidatedText == textOnly)
        #expect(plan.points.isEmpty)
        #expect(!plan.isApproved)
        #expect(plan.createdAt == createdAt)
    }
}
