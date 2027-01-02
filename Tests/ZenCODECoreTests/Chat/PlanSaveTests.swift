//
//  PlanSaveTests.swift
//  ZenCODECoreTests
//

import Foundation
import Testing
@testable import ZenCODERuntime

/// `/plan save` stores the latest complete version of the plan in the
/// conversation, over the saved copy of that plan only.
@Suite
struct PlanSaveTests {
    private static let request = "Cache the parsed documents"

    private static let cachePlan = """
    Specifiche concordate
    - Cache parsed documents by content hash.

    Implementation plan
    1. Add a cache keyed by content hash to the parser.
    Dependencies: none
    """

    private static let invoicePlan = """
    Specifiche concordate
    - Export monthly invoices to PDF files.

    Implementation plan
    1. Render every invoice with the print layout.
    Dependencies: none
    """

    @Test("A revised plan replaces the saved copy and keeps its id and goal")
    func aRevisionReplacesTheSavedCopy() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            await Self.converse(controller, Self.request, Self.cachePlan)
            _ = await Self.save(controller)
            let id = try #require(await controller.activePlan?.id)

            // The earlier text stays verbatim: only a point is added after it.
            let revised = Self.cachePlan + "\n2. Cover the cache invalidation with a test.\nDependencies: 1"
            await Self.converse(controller, "Add a test step", "Ecco il piano aggiornato:\n\n" + revised)
            let notices = await Self.save(controller)

            #expect(notices == [.savedPlansUpdated(planIDs: [id], removedPlanIDs: [])])
            let saved = await Self.savedPlans(controller, in: fixture)
            #expect(saved.map(\.graph.id) == [id])
            let plan = try #require(saved.first?.snapshot.plan)
            #expect(plan.consolidatedText == revised)
            #expect(plan.originalGoal == Self.request)
            #expect(plan.points.map(\.id) == ["\(id)-1", "\(id)-2"])
            #expect(plan.points.map(\.dependsOn) == [[], ["\(id)-1"]])
            #expect(saved.first?.graph.tasks.map(\.id).sorted() == ["\(id)-1", "\(id)-2"])
            let active = await controller.activePlan
            #expect(active?.id == id)
            #expect(active?.consolidatedText == revised)

            // Without an active plan, the next revision is still the saved one.
            _ = await controller.runPlanCommand(line: "/plan clear")
            #expect(await controller.activePlan == nil)
            let documented = revised + "\n3. Document the cache.\nDependencies: 2"
            await Self.converse(controller, "Add a documentation step", documented)
            let cleared = await Self.save(controller)

            #expect(cleared == [.savedPlansUpdated(planIDs: [id], removedPlanIDs: [])])
            let resaved = await Self.savedPlans(controller, in: fixture)
            #expect(resaved.map(\.graph.id) == [id])
            #expect(resaved.map(\.snapshot.plan.consolidatedText) == [documented])
        }
    }

    @Test("A different plan written later does not overwrite the saved one")
    func aDifferentPlanIsSavedBesideTheFirst() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            await Self.converse(controller, Self.request, Self.cachePlan)
            _ = await Self.save(controller)
            let cacheID = try #require(await controller.activePlan?.id)

            await Self.converse(controller, "Now plan the invoice export", Self.invoicePlan)
            let notices = await Self.save(controller)
            let invoiceID = try #require(await controller.activePlan?.id)

            #expect(invoiceID != cacheID)
            #expect(notices == [.planSaved(planID: invoiceID)])
            let saved = await Self.savedPlans(controller, in: fixture)
            #expect(saved.map(\.graph.id) == [cacheID, invoiceID])
            #expect(saved.map(\.snapshot.plan.consolidatedText) == [Self.cachePlan, Self.invoicePlan])
            #expect(saved.map(\.snapshot.plan.originalGoal) == [Self.request, "Now plan the invoice export"])
        }
    }

    @Test("A rewritten section of a sequence updates only that plan")
    func aRewrittenSectionUpdatesOnePlanOfTheSequence() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            let first = """
            Piano 1/3: Storage
            Specifiche concordate
            - Keep the documents in a store.

            Implementation plan
            1. Add the document store.
            Dependencies: none
            """
            let second = "Piano 2/3: Cache\n" + Self.cachePlan
            let third = """
            Piano 3/3: Metrics
            Specifiche concordate
            - Report the cache hit rate.

            Implementation plan
            1. Count cache hits and misses.
            Dependencies: none
            """
            await Self.converse(controller, Self.request, [first, second, third].joined(separator: "\n\n"))
            _ = await Self.save(controller)
            let ids = await Self.savedPlans(controller, in: fixture).map(\.graph.id)
            #expect(ids.count == 3)

            let bounded = second + "\n2. Evict the least recently used entry.\nDependencies: 1"
            await Self.converse(controller, "Bound the cache", "Ho aggiornato il secondo piano:\n\n" + bounded)
            let notices = await Self.save(controller)

            #expect(notices == [.savedPlansUpdated(planIDs: ids, removedPlanIDs: [])])
            var saved = await Self.savedPlans(controller, in: fixture)
            #expect(saved.map(\.graph.id) == ids)
            #expect(saved.map(\.snapshot.plan.consolidatedText) == [first, bounded, third])
            #expect(saved.dropFirst().first?.snapshot.plan.originalGoal == "Piano 2/3: Cache — \(Self.request)")
            let activeID = await controller.activePlan?.id
            let queuedIDs = await controller.queuedPlans.map(\.id)
            #expect([activeID] + queuedIDs == ids)

            // The whole sequence again, with only its second plan changed.
            let oldest = second + "\n2. Evict the oldest entry.\nDependencies: 1"
            await Self.converse(controller, "Evict by age", [first, oldest, third].joined(separator: "\n\n"))
            _ = await Self.save(controller)
            saved = await Self.savedPlans(controller, in: fixture)
            #expect(saved.map(\.graph.id) == ids)
            #expect(saved.map(\.snapshot.plan.consolidatedText) == [first, oldest, third])
        }
    }

    @Test("A later reply with only a changed point keeps the last complete plan and says so")
    func aPartialReplyIsReportedAndNotSaved() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            await Self.converse(controller, Self.request, Self.cachePlan)
            await Self.converse(
                controller,
                "Bound the cache",
                "Ho cambiato solo il punto 2:\n\nImplementation plan\n2. Evict old entries.\nDependencies: 1"
            )
            let notices = await Self.save(controller)
            let id = try #require(await controller.activePlan?.id)

            #expect(notices == [.planSaved(planID: id), .planSaveIgnoredLaterReplies])
            let saved = await Self.savedPlans(controller, in: fixture)
            #expect(saved.map(\.graph.id) == [id])
            #expect(saved.map(\.snapshot.plan.consolidatedText) == [Self.cachePlan])
            let activeText = await controller.activePlan?.consolidatedText
            #expect(activeText == Self.cachePlan)
        }
    }

    /// One exchange of the conversation, as a turn leaves it in the transcript.
    private static func converse(
        _ controller: ChatSessionController,
        _ prompt: String,
        _ reply: String
    ) async {
        await controller.appendTranscript(contentsOf: [
            AgentRuntimeMessage(role: .user, content: prompt),
            AgentRuntimeMessage(role: .assistant, content: reply),
        ])
    }

    private static func save(_ controller: ChatSessionController) async -> [ChatSessionNotice] {
        await controller.runPlanCommand(line: "/plan save").notices
    }

    /// The project's library, oldest save first.
    private static func savedPlans(
        _ controller: ChatSessionController,
        in fixture: ChatFixture
    ) async -> [SavedTaskPlan] {
        await controller.runtime.taskOrchestrator
            .savedTaskPlans(workingDirectory: fixture.workspace)
            .reversed()
    }
}
