//
//  AgentBindingRankingTests+Saving.swift
//  ZenCODE
//

import Foundation
import Testing
@testable import ZenCODERuntime
@testable import ZenCODECore

extension AgentBindingRankingTests {
    // MARK: Resolution and the save

    private static func resolved(
        _ profile: AgentProfile,
        _ models: [AgentSettingsModelManifest]
    ) -> ResolvedAgentProfileBindings {
        AgentDelegationCatalog.resolvedBindings(for: profile, snapshot: .available(models: models))
    }

    @Test
    func everyNewBindingResolvesToItsModelAndSurvivesTheSave() throws {
        let models = [Self.delta, Self.alpha, Self.charlie, Self.bravo]

        let result = Self.assign(models, Self.fourRows)

        #expect(result.conflict == nil)
        let expected: [AgentProfileRole: (count: Int, defaultModelID: String)] = [
            .developer: (2, "p:bravo"),
            .builder: (1, "p:alpha"),
            .planner: (2, "p:alpha"),
            .reviewer: (2, "p:alpha"),
            .generic: (1, "p:bravo"),
            .reporter: (3, "p:charlie"),
            .tester: (3, "p:charlie")
        ]
        for (role, policy) in expected {
            let profile = try Self.profile(role, in: result)
            #expect(profile.modelBindings.count == policy.count, "bindings of \(role)")
            #expect(profile.defaultModelBinding?.modelID == policy.defaultModelID, "default of \(role)")
            // Sorted by id, whatever the catalog and the score order.
            #expect(profile.modelBindings.map(\.id) == profile.modelBindings.map(\.id).sorted())
            let resolution = Self.resolved(profile, models)
            #expect(resolution.staleBindings.isEmpty, "stale bindings of \(role)")
            #expect(resolution.bindings.allSatisfy { $0.canonicalModelID == $0.binding.modelID })
        }
        #expect(try Self.profile(.developer, in: result).modelBindings.map(\.id)
            == ["p:bravo", "p:charlie"])
        // The save keeps every binding and every default as they are.
        #expect(AgentProfileBindingReconciler.reconciledAgents(result.agents, models: models) == result.agents)
    }

    @Test
    func aKeptBindingThatSortsFirstDoesNotTakeTheDefault() throws {
        let other = Self.model("p:other")
        let kept = AgentModelBinding(id: "a-first", modelID: "p:other", capability: 3)
        let developer = Self.agent(.developer, bindings: [kept], defaultBindingID: "a-first")

        let result = Self.assign([Self.alpha, Self.bravo, other], Self.fourRows, to: [developer])

        #expect(result.conflict == nil)
        let updated = try #require(result.agents.first)
        #expect(updated.modelBindings.map(\.id) == ["a-first", "p:bravo"])
        #expect(updated.defaultModelBinding?.modelID == "p:bravo")
        let saved = try #require(
            AgentProfileBindingReconciler.reconciledAgents([updated], models: [Self.alpha, Self.bravo, other]).first
        )
        #expect(saved.modelBindings.count == 2)
        #expect(saved.defaultModelBinding?.modelID == "p:bravo")
    }

    @Test
    func anAliasIsReplacedOnlyWhenItsProviderPicksTheRankedModel() throws {
        // Two providers serve a model with the same `llmID`; only A is ranked.
        let rankedA = Self.model("pa:alpha", modelID: "alpha", llmID: "shared", provider: "ProviderA")
        let otherB = Self.model("pb:beta", modelID: "beta", llmID: "shared", provider: "ProviderB")
        let models = [rankedA, otherB]
        func alias(_ id: String, _ model: AgentSettingsModelManifest?) -> AgentModelBinding {
            AgentModelBinding(
                id: id,
                modelID: "shared",
                modelProvider: model.flatMap(ZenCODEAgentProfileSetupRunner.modelProviderTitle(for:)),
                capability: 4
            )
        }
        let absent = AgentModelBinding(id: "gone", modelID: "gone", capability: 2)
        // A profile keeps one binding for each model reference: one alias each.
        let agents = [
            Self.agent(.developer, bindings: [alias("alias-a", rankedA), absent], defaultBindingID: "alias-a"),
            Self.agent(.reviewer, bindings: [alias("alias-b", otherB)], defaultBindingID: "alias-b"),
            Self.agent(.tester, bindings: [alias("either", nil)], defaultBindingID: "either")
        ]

        let result = Self.assign(models, [Self.row("alpha", 2000), Self.row("floor", 1000)], to: agents)

        #expect(result.conflict == nil)
        #expect(result.unranked == [otherB])
        let developer = try Self.profile(.developer, in: result)
        let reviewer = try Self.profile(.reviewer, in: result)
        let tester = try Self.profile(.tester, in: result)
        // The alias of A goes; B's alias, the ambiguous one, and the absent one stay.
        #expect(developer.modelBindings.map(\.id) == ["gone", "pa:alpha"])
        #expect(reviewer.modelBindings.map(\.id) == ["alias-b", "pa:alpha"])
        #expect(tester.modelBindings.map(\.id) == ["either", "pa:alpha"])
        for profile in result.agents {
            #expect(profile.defaultModelBinding?.modelID == "pa:alpha")
        }
        #expect(Self.resolved(developer, models).staleBindings.map(\.binding.id) == ["gone"])
        #expect(Set(Self.resolved(reviewer, models).bindings.map(\.canonicalModelID)) == ["pa:alpha", "pb:beta"])
        #expect(Self.resolved(tester, models).staleBindings.map(\.binding.id) == ["either"])
        // Had the alias of A stayed next to the new binding, both would be
        // duplicates of A and the save would drop them.
        let saved = AgentProfileBindingReconciler.reconciledAgents(result.agents, models: models)
        #expect(saved.map { $0.modelBindings.map(\.modelID) } == [["pa:alpha"], ["pb:beta", "pa:alpha"], ["pa:alpha"]])
        #expect(saved.map { $0.defaultModelBinding?.modelID } == ["pa:alpha", "pa:alpha", "pa:alpha"])
    }

    @Test
    func bindingsThatDoNotResolveAndOldDuplicatesOfOtherModelsDoNotBlock() throws {
        let other = Self.model("p:other", llmID: "other-llm")
        let models = [Self.alpha, Self.bravo, other]
        // Two names of one model that is not ranked: duplicates before the action.
        let kept = [
            AgentModelBinding(id: "gone", modelID: "elsewhere:gone", capability: 2),
            AgentModelBinding(id: "x-1", modelID: "p:other", capability: 3),
            AgentModelBinding(id: "x-2", modelID: "other-llm", capability: 4)
        ]
        let developer = Self.agent(.developer, bindings: kept, defaultBindingID: "x-1")
        let staleBefore = Set(Self.resolved(developer, models).staleBindings.map(\.binding.id))

        let result = Self.assign(models, Self.fourRows, to: [developer])

        #expect(result.conflict == nil)
        let updated = try #require(result.agents.first)
        #expect(updated.modelBindings.count == 4)
        #expect(updated.modelBindings.map(\.id) == ["gone", "p:bravo", "x-1", "x-2"])
        #expect(updated.defaultModelBinding?.modelID == "p:bravo")
        #expect(staleBefore == ["gone", "x-1", "x-2"])
        #expect(Set(Self.resolved(updated, models).staleBindings.map(\.binding.id)) == staleBefore)
    }

    // MARK: Conflicts

    @Test(arguments: [
        // The kept model sorts before the new one, so normalization kept it
        // and lost the new binding; then after it, and the kept one was lost.
        ("P:ALPHA", "p:aaa"),
        ("p:alpha", "p:zulu")
    ])
    func aKeptBindingWithTheIDOfANewOneIsAConflict(keptID: String, keptModelID: String) throws {
        // A binding edited by hand keeps its old id for another model.
        let kept = AgentModelBinding(id: keptID, modelID: keptModelID, capability: 3)
        let agents = [Self.agent(.builder, bindings: [kept], defaultBindingID: keptID)]

        let result = Self.assign([Self.alpha, Self.model(keptModelID)], Self.fourRows, to: agents)

        #expect(result.agents == agents)
        #expect(result.ranked.map(\.model.id) == ["p:alpha"])
        #expect(
            result.conflict == "profile 'builder' keeps binding '\(keptID)' for model '\(keptModelID)', "
                + "the id of the new binding for model 'p:alpha'"
        )
        let builder = try #require(result.agents.first)
        #expect(builder.modelBindings.count == 1)
        #expect(builder.defaultModelBinding?.modelID == keptModelID)
    }

    @Test
    func aKeptBindingWithTheModelReferenceOfANewOneIsAConflict() throws {
        // `a` is the id of the ranked model and the `llmID` of another one,
        // which the kept binding picks by its provider.
        let ranked = Self.model("a", modelID: "a-model", provider: "ProviderA")
        let other = Self.model("c", modelID: "c-model", llmID: "a", provider: "ProviderC")
        let kept = AgentModelBinding(id: "mine", modelID: "a", modelProvider: "ProviderC", capability: 3)
        let agents = [Self.agent(.builder, bindings: [kept], defaultBindingID: "mine")]

        let result = Self.assign(
            [ranked, other],
            [Self.row("a-model", 2000), Self.row("floor", 1000)],
            to: agents
        )

        #expect(result.agents == agents)
        #expect(
            result.conflict == "profile 'builder' keeps binding 'mine' for reference 'a', "
                + "the model of the new binding 'a'"
        )
    }

    @Test
    func aNewBindingWhoseReferenceIsAmbiguousIsAConflictAndTheOldOneStays() throws {
        // One provider: `alpha` is the id of the ranked model and the
        // `modelID` of another one.
        let ranked = Self.model("alpha", modelID: "alpha-x")
        let legacy = Self.model("legacy", modelID: "alpha")
        let models = [ranked, legacy]
        let old = AgentModelBinding(id: "old", modelID: "alpha-x", capability: 7)
        let agents = [Self.agent(.builder, bindings: [old], defaultBindingID: "old")]

        let result = Self.assign(models, [Self.row("alpha-x", 2000), Self.row("floor", 1000)], to: agents)

        #expect(result.ranked.map(\.model.id) == ["alpha"])
        #expect(result.unranked == [legacy])
        #expect(
            AgentDelegationCatalog.catalogModel(
                for: AgentModelBinding(id: "alpha", modelID: "alpha", modelProvider: "Fixture"),
                in: models
            ) == .failure(.ambiguousModelReference(["alpha", "legacy"]))
        )
        #expect(result.conflict == "the new binding 'alpha' of profile 'builder' does not resolve to model 'alpha' alone")
        #expect(result.agents == agents)
        #expect(result.agents.first?.defaultModelBinding?.modelID == "alpha-x")
    }

    @Test
    func twoNewBindingsThatNormalizationWouldMergeAreAConflict() throws {
        // Two catalog ids that differ only in case: the profile would keep one.
        let lower = Self.model("p:alpha", modelID: "alpha")
        let upper = Self.model("P:ALPHA", modelID: "alpha")
        let agents = [Self.agent(.planner)]

        let result = Self.assign([lower, upper], Self.fourRows, to: agents)

        #expect(result.agents == agents)
        let conflict = try #require(result.conflict)
        #expect(conflict.hasPrefix("profile 'planner' would lose binding "))
    }

    @Test
    func aConflictInOneProfileLeavesEveryProfileUnchanged() throws {
        let other = Self.model("p:other")
        let agents = [
            Self.agent(.developer, bindings: [AgentModelBinding(id: "p:alpha", modelID: "p:alpha", capability: 1)]),
            Self.agent(.planner),
            Self.agent(.builder, bindings: [AgentModelBinding(id: "p:alpha", modelID: "p:other", capability: 3)])
        ]

        let result = Self.assign([Self.alpha, Self.bravo, other], Self.fourRows, to: agents)

        // The developer and the planner alone would take the ranking.
        #expect(Self.assign([Self.alpha, Self.bravo, other], Self.fourRows, to: Array(agents.prefix(2))).conflict == nil)
        #expect(result.agents == agents)
        let conflict = try #require(result.conflict)
        #expect(conflict.contains("profile 'builder'"))
        #expect(conflict.contains("'p:alpha'"))
        #expect(!conflict.hasSuffix("."))
        #expect(ZenCODEAgentProfileSetupRunner.outcomeDescription(for: result.agents) == "2 bindings on 2 of 3 agents")
    }

    // MARK: The setup action

    private struct Offline: LocalizedError {
        var errorDescription: String? { "the network is unreachable" }
    }

    @Test
    func aFailedDownloadSaysWhyAndLeavesTheAgentsAlone() async {
        let agents = [Self.agent(.developer, bindings: [AgentModelBinding(modelID: "p:old")])]
        var output = ""

        let result = await ZenCODEAgentProfileSetupRunner.assignBindingsFromRanking(
            to: agents,
            models: [Self.alpha],
            write: { output += $0 },
            fetch: { throw Offline() }
        )

        #expect(result == agents)
        #expect(
            output == "\nDownloading the Arena agent leaderboard…\n"
                + "\nArena ranking unavailable: the network is unreachable; bindings unchanged.\n\n"
        )
    }

    @Test
    func anErrorTextFromTheServerCannotCarryControlCharacters() async {
        struct Hostile: LocalizedError {
            var errorDescription: String? { "bad\u{1B}[2J\r\u{7}\u{202E}text" }
        }
        var output = ""

        _ = await ZenCODEAgentProfileSetupRunner.assignBindingsFromRanking(
            to: Self.everyRole,
            models: [Self.alpha],
            write: { output += $0 },
            fetch: { throw Hostile() }
        )

        #expect(!output.contains("\u{1B}"))
        #expect(!output.contains("\r"))
        #expect(!output.contains("\u{7}"))
        #expect(!output.contains("\u{202E}"))
        #expect(output.contains("Arena ranking unavailable: bad"))
        #expect(output.hasSuffix("; bindings unchanged.\n\n"))
    }

    @Test
    func noConfiguredModelInTheLeaderboardLeavesTheAgentsAlone() async {
        let agents = [Self.agent(.builder, bindings: [AgentModelBinding(modelID: "p:old")])]
        var output = ""

        let result = await ZenCODEAgentProfileSetupRunner.assignBindingsFromRanking(
            to: agents,
            models: [Self.model("p:mystery")],
            write: { output += $0 },
            fetch: { Self.fourRows }
        )

        #expect(result == agents)
        #expect(
            output == "\nDownloading the Arena agent leaderboard…\n"
                + "\nNo configured model is in the Arena agent leaderboard; bindings unchanged.\n\n"
        )
    }

    @Test
    func aSuccessListsTheRankingTheKeptModelsTheSourceAndTheOutcome() async throws {
        let thinker = Self.model("p:alpha", thinking: [.low, .high], defaultThinking: .low)
        let mystery = Self.model("p:mystery")
        let leaderboard = [
            Self.row("alpha (high)", 2000, date: "2025-11-30"),
            Self.row("bravo", 1000, date: "2025-12-02"),
            Self.row("charlie", 1500)
        ]
        var output = ""

        let agents = await ZenCODEAgentProfileSetupRunner.assignBindingsFromRanking(
            to: Self.everyRole,
            models: [thinker, Self.bravo, mystery],
            write: { output += $0 },
            fetch: { leaderboard }
        )

        func title(_ model: AgentSettingsModelManifest) -> String {
            ZenCODEAgentProfileSetupRunner.bindingDisplayTitle(
                AgentModelBinding(
                    modelID: model.id,
                    modelProvider: ZenCODEAgentProfileSetupRunner.modelProviderTitle(for: model)
                )
            )
        }
        let outcome = ZenCODEAgentProfileSetupRunner.outcomeDescription(for: agents)
        #expect(
            output == "\nDownloading the Arena agent leaderboard…\n"
                + "\n1. \(title(thinker)) · alpha · 2000.00 · capability 10/10 · thinking High"
                + "\n2. \(title(Self.bravo)) · bravo · 1000.00 · capability 1/10 · thinking —"
                + "\nNot ranked (bindings kept): \(title(mystery))"
                + "\nSource: Arena agent leaderboard (arena.ai), published 2025-12-02, CC BY 4.0"
                + "\nAssigned from the Arena ranking: \(outcome).\n\n"
        )
        // Seven roles: two for planner, reviewer, reporter, and tester, one for
        // the others (bravo, 1, is too weak for developer).
        #expect(outcome == "11 bindings on 7 of 7 agents")
        let builder = try #require(agents.first { $0.role == .builder })
        #expect(builder.modelBindings.map(\.modelID) == ["p:alpha"])
    }

    @Test
    func withoutAPublishDateTheSourceLineSaysNothingOfIt() async {
        var output = ""

        _ = await ZenCODEAgentProfileSetupRunner.assignBindingsFromRanking(
            to: Self.everyRole,
            models: [Self.alpha],
            write: { output += $0 },
            fetch: { Self.fourRows }
        )

        #expect(output.contains("\nSource: Arena agent leaderboard (arena.ai), CC BY 4.0\n"))
        #expect(!output.contains("published"))
    }

    @Test
    func theRemoteNamesAndDatesAreShownWithoutControlCharacters() async {
        let leaderboard = [
            Self.row("alpha\u{1B}\u{202E}", 2000, date: "2025-12-01\u{1B}]0;title\u{7}"),
            Self.row("floor", 1000)
        ]
        var output = ""

        _ = await ZenCODEAgentProfileSetupRunner.assignBindingsFromRanking(
            to: Self.everyRole,
            models: [Self.alpha],
            write: { output += $0 },
            fetch: { leaderboard }
        )

        #expect(output.contains("Source: Arena agent leaderboard (arena.ai), published 2025-12-01"))
        for forbidden in ["\u{1B}", "\u{7}", "\u{202E}", "\r"] {
            #expect(!output.contains(forbidden))
        }
    }

    @Test
    func theOutcomeCountsBindingsAndAgents() {
        let one = AgentModelBinding(modelID: "p:one")
        let two = AgentModelBinding(modelID: "p:two")

        #expect(
            ZenCODEAgentProfileSetupRunner.outcomeDescription(for: [Self.agent(.developer, bindings: [one])])
                == "1 binding on 1 of 1 agent"
        )
        #expect(
            ZenCODEAgentProfileSetupRunner.outcomeDescription(
                for: [Self.agent(.developer, bindings: [one, two]), Self.agent(.builder), Self.agent(.planner, bindings: [one])]
            ) == "3 bindings on 2 of 3 agents"
        )
        #expect(
            ZenCODEAgentProfileSetupRunner.outcomeDescription(for: [])
                == "0 bindings on 0 of 0 agents"
        )
    }
}
