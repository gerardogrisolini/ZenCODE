//
//  ChatCommandDispatchTests.swift
//  ZenCODE
//
//  The shared dispatcher of slash commands (`handleCommandLine(_:context:)`):
//  unknown, hidden, and channel-only commands, the routing of every shared
//  command onto its operation, the order of the channel's command steps
//  against the runtime and the closing notices, the ACP planning policy
//  (one case for each behavior ACP keeps), and the command fence that a
//  cancellation trips in the middle of `/goal` and of an approval.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite("Chat command dispatch")
struct ChatCommandDispatchTests {
    typealias Fixtures = ChatTestFixtures
    private typealias Roles = AgentProfileRoleTestSupport

    /// The system profiles a project without an agent association sees.
    static let catalog = ChatTestCatalog.hosted(
        agents: [Roles.developer, Roles.systemPlanner, Roles.systemReviewer]
    )

    /// The shared commands with three channel commands: one always visible,
    /// one hidden as unknown without the Builder agent, and one hidden with
    /// its own message.
    static let registry = ChatCommandRegistry(
        shared: ChatCommandRegistry.sharedDescriptors,
        channel: [
            (after: "/help", descriptors: [
                ChatCommandDescriptor(
                    command: "/quit",
                    summary: "close",
                    help: "/quit closes the session.",
                    scope: .channel
                ),
                ChatCommandDescriptor(
                    command: "/builder-only",
                    summary: "builder",
                    help: "/builder-only is for the Builder.",
                    scope: .channel,
                    availability: .builderAgent
                ),
                ChatCommandDescriptor(
                    command: "/builder-feature",
                    summary: "builder feature",
                    help: "/builder-feature is for the Builder.",
                    scope: .channel,
                    availability: .builderAgent,
                    hiddenMessage: "ZenCODE: only with the Builder agent.\n"
                ),
            ]),
        ]
    )

    /// An unapproved structured plan with two dependent points.
    private static func plan(id: String, goal: String = "Fix the parser") -> TerminalSessionPlan {
        TerminalSessionPlan(
            id: id,
            originalGoal: goal,
            consolidatedText: "1. Read the parser.\n2. Fix it.",
            createdAt: Date(timeIntervalSince1970: 1_000),
            points: [
                TerminalSessionPlanPoint(id: "\(id)-1", text: "Read the parser", hasExplicitDependencies: true),
                TerminalSessionPlanPoint(
                    id: "\(id)-2",
                    text: "Fix it",
                    dependsOn: ["\(id)-1"],
                    hasExplicitDependencies: true
                ),
            ]
        )
    }

    /// The ACP policy, with a `/review` prompt that names its inputs.
    private static func acpPolicy(
        savingAgent: AgentProfile? = nil,
        fallbackHistory: [AgentRuntimeMessage] = []
    ) -> ChatPlanningCommandPolicy {
        .acp(
            savingAgent: savingAgent,
            fallbackHistory: fallbackHistory,
            reviewPrompt: { request in
                "ACP REVIEW scope=\(request.scope) plan=\(request.approvedPlan?.id ?? "none") "
                    + "graph=\(request.taskGraph?.id ?? "none") reviewers=\(request.reviewers.count)"
            }
        )
    }

    @Test
    func acpPlanSavePromotesEveryPlanOfTheLatestAnswerInTheFallbackHistory() async throws {
        try await withChatHarness(catalog: Self.catalog, persistsTaskGraphs: true) { harness in
            let controller = harness.controller
            let answer = """
            Piano 1/2: Parser

            Specifiche concordate
            - Keep the public API.

            Implementation plan
            1. Read the parser.
               Dependencies: none

            Piano 2/2: Validation

            Specifiche concordate
            - Cover the regression.

            Implementation plan
            1. Add the regression test.
               Dependencies: none
            """
            let outcome = await controller.runPlanCommand(
                line: "/plan save",
                policy: Self.acpPolicy(fallbackHistory: [
                    Fixtures.message(.user, "Ship the parser fix"),
                    Fixtures.message(.assistant, answer),
                ])
            )

            let active = try #require(controller.activePlan)
            let next = try #require(controller.queuedPlans.first)
            #expect(controller.queuedPlans.count == 1)
            #expect(outcome == ChatCommandOutcome(notices: [.planSequenceSaved(planIDs: [active.id, next.id])]))
            #expect(active.originalGoal == "Piano 1/2: Parser — Ship the parser fix")
            #expect(next.originalGoal == "Piano 2/2: Validation — Ship the parser fix")
            let library = await harness.runtime.savedTaskPlans(workingDirectory: harness.workspace)
            #expect(library.map(\.graph.id) == [next.id, active.id])
        }
    }

    // MARK: - Fence

    @Test
    func aGoalSupersededAfterCreatingItsGraphRemovesTheGraph() async throws {
        try await withChatHarness(catalog: Self.catalog) { harness in
            let controller = harness.controller
            let fence = controller.beginCommandFence(sessionID: controller.sessionID)
            // The cancellation lands between the graph's creation and the
            // workflow's state.
            await harness.presenter.setSubmittedCommandHook { _ in
                controller.cancelActiveTurn()
            }

            let outcome = await controller.runGoalCommand(line: "/goal ship it", fence: fence)

            #expect(outcome == ChatCommandOutcome())
            #expect(!controller.isCurrent(fence))
            #expect(await harness.presenter.events == [.submittedCommand("/goal ship it")])
            #expect(controller.activeWorkflow == nil)
            let graph = try await harness.runtime.taskGraphSnapshot(sessionID: controller.sessionID, graphID: nil)
            #expect(graph == nil)
        }
    }

    @Test
    func anApprovalSupersededAfterActivatingTheGraphRollsItBack() async throws {
        try await withChatHarness(catalog: Self.catalog, persistsTaskGraphs: true) { harness in
            let controller = harness.controller
            let plan = Self.plan(id: "approved-plan")
            controller.activePlan = plan
            controller.pendingPlanApprovalPlanID = plan.id
            // A previous graph with the plan's ID, which the approval replaces.
            let previous = Fixtures.taskGraph(id: plan.id)
            try await harness.runtime.seedTaskGraph(previous, sessionID: controller.sessionID)
            let fence = controller.beginCommandFence(sessionID: controller.sessionID)
            await harness.runtime.setTaskGraphActivationHook { _ in
                controller.cancelActiveTurn()
            }

            let outcome = await controller.pendingReplyAction(
                for: "Ship the parser",
                fence: fence,
                policy: Self.acpPolicy()
            )

            #expect(outcome == ChatCommandOutcome())
            #expect(!controller.isCurrent(fence))
            // The plan stays unapproved; the Goal request was consumed before
            // the graph changed, as ACP always did.
            #expect(controller.activePlan == plan)
            #expect(controller.pendingPlanApprovalPlanID == nil)
            // The new graph is gone and the previous one is back.
            let restored = try #require(
                try await harness.runtime.taskGraphSnapshot(sessionID: controller.sessionID, graphID: plan.id)
            )
            #expect(restored.tasks.map(\.id) == previous.tasks.map(\.id))
            #expect(restored.source == previous.source)
            #expect(await harness.callNames() == ["activateTaskGraph", "restoreTaskGraph"])
        }
    }
}
