//
//  AgentBindingRankingTests+Variants.swift
//  ZenCODE
//

import Foundation
import Testing
@testable import ZenCODERuntime
@testable import ZenCODECore

extension AgentBindingRankingTests {
    // MARK: Reporter and Tester variants

    private static let economyModel = model(
        "p:econ",
        thinking: [.low, .high],
        defaultThinking: .low
    )

    private static func economyLeaderboard(
        highCost: Double?,
        lowCost: Double?
    ) -> [ArenaLeaderboardEntry] {
        [
            row("econ (high)", 1900, cost: highCost),
            row("econ (low)", 1500, cost: lowCost),
            row("floor", 1000),
            row("ceiling", 2000)
        ]
    }

    @Test
    func reporterAndTesterUseTheCheapestCompatibleVariant() throws {
        let result = Self.assign(
            [Self.economyModel],
            Self.economyLeaderboard(highCost: 5, lowCost: 0.5)
        )

        // The standard row is `high` (capability 9) and the others use it.
        #expect(result.ranked.first?.thinkingSelection == .high)
        #expect(result.ranked.first?.capability == 9)
        for role in [AgentProfileRole.developer, .builder, .planner, .reviewer, .generic] {
            let binding = try #require(try Self.profile(role, in: result).modelBindings.first)
            #expect(binding.thinkingSelection == .high)
            #expect(binding.capability == 9)
        }
        // Reporter and Tester use `low`: cheaper, capability 1 + round(4.5) = 6.
        for role in [AgentProfileRole.reporter, .tester] {
            let binding = try #require(try Self.profile(role, in: result).modelBindings.first)
            #expect(binding.thinkingSelection == .low)
            #expect(binding.capability == 6)
        }
    }

    @Test
    func withoutAnyCostTheLowestScoreIsTheEconomyVariant() throws {
        let result = Self.assign(
            [Self.economyModel],
            Self.economyLeaderboard(highCost: nil, lowCost: nil)
        )

        let binding = try #require(try Self.profile(.reporter, in: result).modelBindings.first)
        #expect(binding.thinkingSelection == .low)
        #expect(binding.capability == 6)
    }

    @Test
    func theSameCostGoesToTheBetterScore() throws {
        let result = Self.assign(
            [Self.economyModel],
            Self.economyLeaderboard(highCost: 1, lowCost: 1)
        )

        // `high` is capability 9: not lightweight, so it is the lowest score
        // of a single model, and still the variant chosen for the role.
        let binding = try #require(try Self.profile(.tester, in: result).modelBindings.first)
        #expect(binding.thinkingSelection == .high)
        #expect(binding.capability == 9)
    }

    @Test
    func theEconomyVariantIsChosenAmongTheCompatibleOnes() throws {
        // `high` is the cheapest but the model does not offer it.
        let model = Self.model("p:econ", thinking: [.low, .medium], defaultThinking: .low)
        let leaderboard = [
            Self.row("econ (high)", 1900, cost: 0.1),
            Self.row("econ (medium)", 1700, cost: 2),
            Self.row("econ (low)", 1500, cost: 1),
            Self.row("floor", 1000),
            Self.row("ceiling", 2000)
        ]

        let result = Self.assign([model], leaderboard)

        let binding = try #require(try Self.profile(.reporter, in: result).modelBindings.first)
        #expect(binding.thinkingSelection == .low)
        #expect(binding.capability == 6)
    }

    @Test
    func withNoCompatibleVariantReporterUsesTheBestScore() throws {
        let model = Self.model("p:econ", thinking: [.low], defaultThinking: .low)
        let leaderboard = [
            Self.row("econ (high)", 1900, cost: 0.1),
            Self.row("econ (max)", 1950, cost: 5),
            Self.row("floor", 1000)
        ]

        let result = Self.assign([model], leaderboard)

        let binding = try #require(try Self.profile(.reporter, in: result).modelBindings.first)
        // 1 + round(9 × 950 / 950) = 10: the best score, not the cheapest row.
        #expect(binding.capability == 10)
        #expect(result.ranked.first?.score == 1950)
    }

    @Test
    func reporterAndTesterOrderTheModelsByTheScoreOfTheirOwnVariant() throws {
        // `slow` has the best standard score but its cheap variant is worse
        // than the only variant of `plain`.
        let slow = Self.model("p:slow", thinking: [.low, .high], defaultThinking: .low)
        let plain = Self.model("p:plain")
        let leaderboard = [
            Self.row("slow (high)", 1600, cost: 9),
            Self.row("slow (low)", 1100, cost: 1),
            Self.row("plain", 1300, cost: 2),
            Self.row("floor", 1000),
            Self.row("ceiling", 2000)
        ]

        let result = Self.assign([slow, plain], leaderboard)

        #expect(result.ranked.map(\.model.id) == ["p:slow", "p:plain"])
        // slow(low) 1100 → capability 2, plain 1300 → 4: both are lightweight,
        // and the best of the two is the default.
        let summary = Self.summary(try Self.profile(.reporter, in: result))
        #expect(summary.models == ["p:slow", "p:plain"])
        #expect(summary.defaultID == "p:plain")
    }

    /// 1000…2000: three models in 1–3, three in 4–6, and two in 7–10.
    private static let bandRows = [
        row("tiny", 1000, cost: 0.1),
        row("small", 1100, cost: 0.01),
        row("weak", 1200, cost: 5),
        row("middle", 1400, cost: 0.2),
        row("unpriced", 1450),
        row("dear", 1500, cost: 1),
        row("strong", 1800, cost: 3),
        row("top", 2000, cost: 9)
    ]

    @Test
    func everyBandHasItsModelsInDeveloperReporterAndTester() throws {
        let result = Self.assign(Self.bandRows.map { Self.model("p:\($0.modelName)") }, Self.bandRows)

        #expect(result.ranked.map(\.capability) == [10, 8, 6, 5, 5, 3, 2, 1])
        // Every model from 4 up but the first of all.
        let developer = Self.summary(try Self.profile(.developer, in: result))
        #expect(developer.models == ["p:strong", "p:dear", "p:unpriced", "p:middle"])
        #expect(developer.defaultID == "p:strong")
        let assistant = Self.summary(try Self.profile(.generic, in: result))
        #expect(assistant.models == ["p:strong"])
        // The cheapest two of 1–3 and of 4–6, the lowest of 7–10.
        for role in [AgentProfileRole.reporter, .tester] {
            let summary = Self.summary(try Self.profile(role, in: result))
            #expect(summary.models == ["p:tiny", "p:small", "p:middle", "p:dear", "p:strong"])
            #expect(summary.defaultID == "p:dear")
        }
    }

    @Test
    func developerTakesEveryComplexModelButTheFirstAndDefaultsToTheLowest() throws {
        let rows = [
            Self.row("top", 2000),
            Self.row("second", 1900),
            Self.row("third", 1850),
            Self.row("lowest", 1700),
            Self.row("middle", 1400),
            Self.row("light", 1200),
            Self.row("tiny", 1000)
        ]

        let result = Self.assign(rows.map { Self.model("p:\($0.modelName)") }, rows)

        #expect(result.ranked.map(\.capability) == [10, 9, 9, 7, 5, 3, 1])
        let developer = Self.summary(try Self.profile(.developer, in: result))
        #expect(developer.models == ["p:second", "p:third", "p:lowest", "p:middle"])
        #expect(developer.defaultID == "p:lowest")
        let assistant = Self.summary(try Self.profile(.generic, in: result))
        #expect(assistant.models == ["p:lowest"])
    }

    @Test
    func developerTakesTheBestLightModelOnlyWhenThereIsNoOther() throws {
        // 1000…2000: 1200 → 3, 1100 → 2.
        let rows = [Self.row("light", 1200), Self.row("tiny", 1100), Self.row("lo", 1000), Self.row("hi", 2000)]

        let result = Self.assign([Self.model("p:tiny"), Self.model("p:light")], rows)

        #expect(result.ranked.map(\.capability) == [3, 2])
        let developer = Self.summary(try Self.profile(.developer, in: result))
        #expect(developer.models == ["p:light"])
        #expect(developer.defaultID == "p:light")
    }

    @Test
    func theComplexModelOfReporterIsTheLowestOnTheCheapestRowOfThatBand() throws {
        func model(_ name: String) -> AgentSettingsModelManifest {
            Self.model("p:\(name)", thinking: [.high, .max], defaultThinking: .high)
        }
        let leaderboard = [
            Self.row("base", 1000, cost: 0.1),
            Self.row("middle", 1400, cost: 0.2),
            Self.row("medium", 1450, cost: 0.3),
            // `high` is capability 6: only `max`, 7, is for complex work.
            Self.row("sonata (high)", 1500, cost: 1),
            Self.row("sonata (max)", 1700, cost: 4),
            // `high` is capability 8 and cheaper than `max`.
            Self.row("opera (high)", 1750, cost: 2),
            Self.row("opera (max)", 1900, cost: 8),
            Self.row("top", 2000, cost: 11)
        ]
        let others = ["base", "middle", "medium", "top"].map { Self.model("p:\($0)") } + [model("opera")]
        func complexBinding(_ models: [AgentSettingsModelManifest]) throws -> AgentModelBinding {
            let profile = try Self.profile(.reporter, in: Self.assign(models, leaderboard))
            #expect(profile.modelBindings.count == 4)
            return try #require(profile.modelBindings.first { ($0.capability ?? 0) >= 7 })
        }

        let sonata = try complexBinding(others + [model("sonata")])
        #expect(sonata.modelID == "p:sonata")
        #expect(sonata.capability == 7)
        #expect(sonata.thinkingSelection == .max)
        let opera = try complexBinding(others)
        #expect(opera.modelID == "p:opera")
        #expect(opera.capability == 8)
        #expect(opera.thinkingSelection == .high)
    }

    @Test
    func aLocalModelIsLeftOutAndItsBindingsStay() throws {
        let runtime = try AgentDS4RuntimeManifest(rootDirectory: "/tmp/ds4")
        let local = Self.model("p:bravo", ds4Runtime: runtime)
        let kept = AgentModelBinding(id: "mine", modelID: "p:bravo", capability: 4)

        let result = Self.assign(
            [Self.alpha, local, Self.charlie, Self.delta],
            Self.fourRows,
            to: [Self.agent(.developer, bindings: [kept]), Self.agent(.reporter)]
        )

        #expect(result.conflict == nil)
        #expect(result.ranked.map(\.model.id) == ["p:alpha", "p:charlie", "p:delta"])
        #expect(result.unranked == [local])
        #expect(try Self.profile(.developer, in: result).modelBindings.contains(kept))
        #expect(!Self.summary(try Self.profile(.reporter, in: result)).models.contains("p:bravo"))
    }

    // MARK: Preservation

    @Test
    func bindingsOfRankedModelsAreReplacedAndTheOthersStayAfterThem() throws {
        let unknown = AgentModelBinding(id: "p:unknown", modelID: "p:unknown", capability: 3)
        let oldAlpha = AgentModelBinding(id: "p:alpha", modelID: "p:alpha", thinkingSelection: .low, capability: 1)
        let oldBravo = AgentModelBinding(id: "p:bravo", modelID: "p:bravo", capability: 2)
        let builder = Self.agent(.builder, bindings: [unknown, oldAlpha, oldBravo], defaultBindingID: "p:unknown")

        let result = Self.assign(
            [Self.alpha, Self.bravo, Self.model("p:unknown")],
            Self.fourRows,
            to: [builder]
        )

        let updated = try #require(result.agents.first)
        // Builder takes only the first model: bravo's old binding goes too.
        #expect(Set(updated.modelBindings.map(\.modelID)) == ["p:alpha", "p:unknown"])
        let alpha = try #require(updated.modelBindings.first { $0.modelID == "p:alpha" })
        #expect(alpha.capability == 10)
        #expect(alpha.thinkingSelection == nil)
        #expect(updated.modelBindings.first { $0.modelID == "p:unknown" } == unknown)
        // The default is the one of the policy, not the old one.
        #expect(updated.defaultModelBinding?.id == "p:alpha")
        #expect(result.unranked.map(\.id) == ["p:unknown"])
    }

    @Test
    func bindingsOfModelsOutsideTheCatalogStay() throws {
        let orphan = AgentModelBinding(id: "gone", modelID: "gone", capability: 4)
        let developer = Self.agent(.developer, bindings: [orphan], defaultBindingID: "gone")

        let result = Self.assign([Self.alpha], Self.fourRows, to: [developer])

        let updated = try #require(result.agents.first)
        #expect(Set(updated.modelBindings.map(\.modelID)) == ["gone", "p:alpha"])
        #expect(updated.defaultModelBinding?.id == "p:alpha")
    }

    @Test
    func withoutRankedModelsEveryAgentKeepsItsBindingsAndDefault() throws {
        let first = AgentModelBinding(id: "p:one", modelID: "p:one", capability: 4)
        let second = AgentModelBinding(id: "p:two", modelID: "p:two", capability: 6)
        let agents = [
            Self.agent(.developer, bindings: [first, second], defaultBindingID: "p:two"),
            Self.agent(.builder)
        ]

        let result = Self.assign([Self.model("p:one"), Self.model("p:two")], Self.fourRows, to: agents)

        #expect(result.agents == agents)
        #expect(result.agents[0].defaultModelBindingID == "p:two")
        #expect(result.ranked.isEmpty)
        #expect(result.unranked.map(\.id) == ["p:one", "p:two"])
    }

    @Test
    func theAliasesOfTheCatalogSelectWhatIsReplaced() throws {
        // `llmID` and `modelID` are accepted wherever the setup accepts them.
        let rankedByLLM = Self.model("p:alpha", modelID: "alpha-real", llmID: "alpha-llm")
        let unranked = Self.model("p:other", modelID: "other-real", llmID: "other-llm")
        let bindings = [
            AgentModelBinding(id: "old-1", modelID: "ALPHA-LLM"),
            AgentModelBinding(id: "old-2", modelID: "alpha-real"),
            AgentModelBinding(id: "old-3", modelID: "other-llm"),
            AgentModelBinding(id: "old-4", modelID: "other-real")
        ]
        let developer = Self.agent(.developer, bindings: bindings, defaultBindingID: "old-3")

        let result = Self.assign(
            [rankedByLLM, unranked],
            [Self.row("alpha-real", 1500), Self.row("floor", 1000)],
            to: [developer]
        )

        let updated = try #require(result.agents.first)
        #expect(Set(updated.modelBindings.map(\.id)) == ["p:alpha", "old-3", "old-4"])
        #expect(result.unranked == [unranked])
    }

    @Test
    func aBindingThatAlsoNamesAnUnrankedModelIsNotRemoved() throws {
        // `shared` is the `llmID` of a ranked model and of one that is not.
        let ranked = Self.model("p:ranked", modelID: "ranked-name", llmID: "shared")
        let unranked = Self.model("p:copy", modelID: "copy-name", llmID: "shared")
        let developer = Self.agent(
            .developer,
            bindings: [
                AgentModelBinding(id: "ambiguous", modelID: "shared"),
                AgentModelBinding(id: "plain", modelID: "ranked-name")
            ],
            defaultBindingID: "ambiguous"
        )

        let result = Self.assign(
            [ranked, unranked],
            [Self.row("ranked-name", 1500), Self.row("floor", 1000)],
            to: [developer]
        )

        let updated = try #require(result.agents.first)
        #expect(result.unranked == [unranked])
        // `plain` names only the ranked model and is replaced; `ambiguous`
        // could be the other one, so nothing removes it.
        #expect(Set(updated.modelBindings.map(\.id)) == ["p:ranked", "ambiguous"])
    }

    @Test
    func theOtherFieldsOfEveryProfileAreUntouched() throws {
        let agents = Self.everyRole
        let result = Self.assign([Self.alpha, Self.bravo], Self.fourRows, to: agents)

        #expect(result.agents.count == agents.count)
        for (before, after) in zip(agents, result.agents) {
            #expect(after.id == before.id)
            #expect(after.name == before.name)
            #expect(after.instructions == before.instructions)
            #expect(after.role == before.role)
            #expect(after.tools == before.tools)
            #expect(after.readOnly == before.readOnly)
        }
    }

    @Test
    func anEmptyLeaderboardOrCatalogChangesNothing() {
        let agents = [Self.agent(.developer, bindings: [AgentModelBinding(modelID: "p:old")])]

        #expect(Self.assign([Self.alpha], [], to: agents).agents == agents)
        #expect(Self.assign([], Self.fourRows, to: agents).agents == agents)
        #expect(Self.assign([Self.alpha], [], to: agents).unranked.count == 1)
        #expect(Self.assign([Self.alpha], [], to: agents).conflict == nil)
    }
}
