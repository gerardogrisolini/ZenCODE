//
//  AgentBindingRankingTests.swift
//  ZenCODE
//

import Foundation
import Testing
@testable import ZenCODERuntime
@testable import ZenCODECore

/// "Assign from Arena ranking": the matching of the configured models to the
/// leaderboard names, the variant and the capability of each binding, the
/// policy of every role, what happens to the bindings that are already there,
/// the conflicts that leave every agent unchanged, how the result resolves and
/// survives the save, and the setup action that prints the outcome. The leaderboards and the
/// models are synthetic, the download is a closure, and the terminal is a
/// string: nothing here reaches the network, a terminal, or the disk.
@Suite
struct AgentBindingRankingTests {
    // MARK: Fixtures

    static func model(
        _ id: String,
        modelID: String? = nil,
        title: String? = nil,
        llmID: String? = nil,
        provider: String = "Fixture",
        thinking: [AgentThinkingSelection] = [],
        defaultThinking: AgentThinkingSelection? = nil,
        ds4Runtime: AgentDS4RuntimeManifest? = nil
    ) -> AgentSettingsModelManifest {
        AgentSettingsModelManifest(
            id: id,
            kind: .remoteAPI,
            title: title,
            llmID: llmID,
            modelID: modelID ?? id,
            provider: AgentRemoteProvider(
                id: provider.lowercased(),
                name: provider,
                baseURL: "https://\(provider.lowercased()).example.invalid/v1",
                modelID: modelID ?? id
            ),
            thinkingOptions: thinking.isEmpty ? nil : thinking,
            defaultThinkingSelection: defaultThinking,
            ds4Runtime: ds4Runtime
        )
    }

    static func row(
        _ name: String,
        _ score: Double,
        cost: Double? = nil,
        date: String? = nil,
        by organization: String? = nil,
        margin: Double? = nil
    ) -> ArenaLeaderboardEntry {
        ArenaLeaderboardEntry(
            modelName: name,
            organization: organization,
            score: score,
            scoreInterval: margin.map { score - $0...score + $0 },
            rank: 1,
            publishDate: date,
            costPerTask: cost
        )
    }

    static func agent(
        _ role: AgentProfileRole,
        bindings: [AgentModelBinding] = [],
        defaultBindingID: String? = nil
    ) -> AgentProfile {
        AgentProfile(
            id: role.rawValue,
            name: role.title,
            instructions: "Instructions of \(role.title)",
            role: role,
            tools: ["local.read"],
            modelBindings: bindings,
            defaultModelBindingID: defaultBindingID
        )
    }

    static var everyRole: [AgentProfile] {
        AgentProfileRole.allCases.map { agent($0) }
    }

    /// Four models whose names the leaderboard knows, best first: capability
    /// 10, 8, 6, and 1 on the scale of `fourRows` (scores 2000, 1800, 1500, 1000).
    static let alpha = model("p:alpha")
    static let bravo = model("p:bravo")
    static let charlie = model("p:charlie")
    static let delta = model("p:delta")
    static let fourRows = [
        row("alpha", 2000),
        row("bravo", 1800),
        row("charlie", 1500),
        row("delta", 1000)
    ]

    static func assign(
        _ models: [AgentSettingsModelManifest],
        _ leaderboard: [ArenaLeaderboardEntry],
        to agents: [AgentProfile]? = nil
    ) -> AgentBindingRanking.Result {
        AgentBindingRanking.assign(
            to: agents ?? everyRole,
            models: models,
            leaderboard: leaderboard
        )
    }

    static func profile(
        _ role: AgentProfileRole,
        in result: AgentBindingRanking.Result
    ) throws -> AgentProfile {
        try #require(result.agents.first { $0.role == role })
    }

    /// The model ids of a profile's bindings and its default; the profile
    /// keeps its bindings sorted by id, whatever the order they came in.
    static func summary(_ profile: AgentProfile) -> (models: Set<String>, defaultID: String?) {
        (Set(profile.modelBindings.map(\.modelID)), profile.defaultModelBinding?.id)
    }

    // MARK: Names

    @Test(arguments: [
        ("claude-opus-4-5-20251101 (high)", "claude-opus-4-5-20251101", AgentThinkingSelection.high),
        ("m (MAX)", "m", .max),
        ("m (xHigh)", "m", .xhigh),
        ("m (Medium)", "m", .medium),
        ("m (low)", "m", .low),
        ("m (minimal)", "m", .minimal),
        ("  m  ( high )  ", "m", .high),
        ("m (a) (low)", "m (a)", .low)
    ])
    func theFinalParenthesisGivesTheLevel(
        raw: String,
        name: String,
        level: AgentThinkingSelection
    ) {
        let parsed = AgentBindingRanking.parse(arenaModelName: raw)

        #expect(parsed.name == name)
        #expect(parsed.level == level)
    }

    @Test(arguments: [
        ("m (thinking)", "m"),
        ("m (ultra)", "m"),
        ("m (off)", "m"),
        ("m ()", "m"),
        ("m", "m"),
        ("m (unclosed", "m (unclosed"),
        ("gpt-5)", "gpt-5)")
    ])
    func anUnknownLabelGivesNoLevelButTheParenthesisGoes(raw: String, name: String) {
        let parsed = AgentBindingRanking.parse(arenaModelName: raw)

        #expect(parsed.name == name)
        #expect(parsed.level == nil)
    }

    @Test(arguments: [
        ("Claude-Opus  4.5", "claude opus 4 5"),
        ("Gémini_2.5/Pro", "gemini 2 5 pro"),
        ("ÅNGSTRÖM  v2", "angstrom v2"),
        ("  --a--b--  ", "a b"),
        ("openrouter:anthropic/claude", "openrouter anthropic claude"),
        ("  ", ""),
        ("---", "")
    ])
    func keysAreLowercaseWithoutDiacriticsAndOneSpaceBetweenRuns(raw: String, key: String) {
        #expect(AgentBindingRanking.normalizedKey(raw) == key)
    }

    @Test(arguments: [
        ("claude opus 4 5 20251101", "claude opus 4 5", "20251101"),
        ("gemini 2 5 pro 0506", "gemini 2 5 pro", "0506"),
        ("claude opus 4 5", "claude opus 4 5", nil),
        ("gpt 5", "gpt 5", nil),
        ("model 123", "model 123", nil),
        ("model 12345", "model 12345", nil),
        ("model 202511", "model 202511", nil),
        ("model 2025x", "model 2025x", nil),
        ("2025 model", "2025 model", nil),
        ("20251101", "20251101", nil)
    ])
    func aFinalFourOrEightDigitTokenIsTheDate(key: String, base: String, token: String?) {
        let split = AgentBindingRanking.splitDateToken(key)

        #expect(split.base == base)
        #expect(split.dateToken == token)
    }

    @Test
    func theCatalogKeysAreTheNameInTheModelIDAndTheTitle() {
        #expect(AgentBindingRanking.catalogKeys(for: Self.model("a", modelID: "claude-opus-4.5"))
            == ["claude opus 4 5"])
        #expect(AgentBindingRanking.catalogKeys(for: Self.model("a", modelID: "claude:claude-opus-4-5"))
            == ["claude opus 4 5"])
        #expect(AgentBindingRanking.catalogKeys(for: Self.model("a", modelID: "anthropic/claude-opus-4.5"))
            == ["claude opus 4 5"])
        #expect(AgentBindingRanking.catalogKeys(for: Self.model("a", modelID: "openrouter:anthropic/claude-opus-4.5"))
            == ["claude opus 4 5"])
        #expect(AgentBindingRanking.catalogKeys(for: Self.model("a", modelID: "m", title: "Claude Opus 4.5"))
            == ["m", "claude opus 4 5"])
        // The same name twice is one key, and no key carries the provider.
        #expect(AgentBindingRanking.catalogKeys(for: Self.model("a", modelID: "acme/m", title: "M"))
            == ["m"])
    }

    @Test(arguments: [
        // A tag is not part of the name.
        ("deepseek/deepseek-r1:free", "deepseek r1"),
        ("deepseek/deepseek-r1-0528:free", "deepseek r1 0528"),
        ("openrouter:deepseek/deepseek-r1:free", "deepseek r1"),
        ("openrouter:deepseek-r1:free", "deepseek r1"),
        // A size is: another size is another model.
        ("qwen3:32b", "qwen3 32b"),
        ("ollama:qwen3:32B", "qwen3 32b"),
        ("library/qwen3:0.6b", "qwen3 0 6b"),
        ("qwen3:32b-q4_K_M", "qwen3 32b q4 k m")
    ])
    func aTagIsNotPartOfTheNameUnlessItIsASize(modelID: String, key: String) {
        #expect(AgentBindingRanking.catalogKeys(for: Self.model("a", modelID: modelID)) == [key])
    }

    // MARK: Order

    @Test
    func theRankedModelsAreOrderedByScoreWhateverTheCatalogOrder() {
        let result = Self.assign(
            [Self.delta, Self.alpha, Self.charlie, Self.bravo],
            Self.fourRows
        )

        #expect(result.ranked.map(\.model.id) == ["p:alpha", "p:bravo", "p:charlie", "p:delta"])
    }

    @Test
    func aTieKeepsTheCatalogOrder() {
        let leaderboard = [Self.row("alpha", 1500), Self.row("bravo", 1500), Self.row("charlie", 1000)]

        #expect(
            Self.assign([Self.alpha, Self.bravo, Self.charlie], leaderboard).ranked.map(\.model.id)
                == ["p:alpha", "p:bravo", "p:charlie"]
        )
        #expect(
            Self.assign([Self.bravo, Self.alpha, Self.charlie], leaderboard).ranked.map(\.model.id)
                == ["p:bravo", "p:alpha", "p:charlie"]
        )
    }

    /// `gpt-6.1-terra` 1500 and `gpt-6.2-sol` 1450 between a best and a lowest
    /// model: 6 and 5 on 1000…2000, by score.
    private static func order(
        terra: ArenaLeaderboardEntry,
        sol: ArenaLeaderboardEntry,
        others: [ArenaLeaderboardEntry] = []
    ) -> [String] {
        let rows = [row("top", 2000), terra, sol, row("tiny", 1000)] + others
        return assign(rows.map { model("p:\($0.modelName)") }, rows).ranked
            .map { "\($0.arenaName) \($0.capability)" }
    }

    @Test
    func theNewerVersionOfAnOrganizationWinsATieWithinTheMargins() throws {
        let rows = [
            Self.row("top", 2000, by: "acme", margin: 10),
            Self.row("GPT-6.1 Terra", 1500, cost: 1, by: "openai", margin: 40),
            Self.row("GPT-6.2 Sol", 1450, cost: 2, by: "openai", margin: 40),
            Self.row("tiny", 1000, by: "acme", margin: 10)
        ]

        let result = Self.assign(rows.map { Self.model("p:\($0.modelName)") }, rows)

        // They swap the places, and so the capabilities; each keeps its own score.
        #expect(result.ranked.map(\.arenaName) == ["top", "GPT-6.2 Sol", "GPT-6.1 Terra", "tiny"])
        #expect(result.ranked.map(\.capability) == [10, 6, 5, 1])
        #expect(result.ranked.map(\.score) == [2000, 1450, 1500, 1000])
        // Reporter and Tester follow the same order.
        let reporter = try Self.profile(.reporter, in: result)
        #expect(reporter.defaultModelBinding?.modelID == "p:GPT-6.2 Sol")
        #expect(reporter.defaultModelBinding?.capability == 6)
    }

    @Test
    func theScoreDecidesWhenTheTieRuleDoesNotApply() {
        let byScore = ["top 10", "GPT-6.1 Terra 6", "GPT-6.2 Sol 5", "tiny 1"]
        func terra(by organization: String? = "openai", margin: Double? = 40) -> ArenaLeaderboardEntry {
            Self.row("GPT-6.1 Terra", 1500, by: organization, margin: margin)
        }
        func sol(by organization: String? = "openai", margin: Double? = 40) -> ArenaLeaderboardEntry {
            Self.row("GPT-6.2 Sol", 1450, by: organization, margin: margin)
        }

        // Margins that do not touch, another organization, missing columns.
        #expect(Self.order(terra: terra(margin: 20), sol: sol(margin: 20)) == byScore)
        #expect(Self.order(terra: terra(), sol: sol(by: "acme")) == byScore)
        #expect(Self.order(terra: terra(by: nil), sol: sol(by: nil)) == byScore)
        #expect(Self.order(terra: terra(margin: nil), sol: sol()) == byScore)
        // The same version, and a name without one.
        #expect(Self.order(terra: terra(), sol: Self.row("GPT-6.1 Sol", 1450, by: "openai", margin: 40))
            == ["top 10", "GPT-6.1 Terra 6", "GPT-6.1 Sol 5", "tiny 1"])
        #expect(Self.order(terra: terra(), sol: Self.row("Sol", 1450, by: "openai", margin: 40))
            == ["top 10", "GPT-6.1 Terra 6", "Sol 5", "tiny 1"])
    }

    @Test
    func aTieMovesNeitherTheOtherOrganizationsNorPastABetterModel() {
        let terra = Self.row("GPT-6.1 Terra", 1500, by: "openai", margin: 100)
        let sol = Self.row("GPT-6.2 Sol", 1450, by: "openai", margin: 10)

        // A model of another organization keeps the place between the two.
        #expect(Self.order(terra: terra, sol: sol, others: [Self.row("other-9", 1480, by: "acme", margin: 100)])
            == ["top 10", "GPT-6.2 Sol 6", "other-9 5", "GPT-6.1 Terra 5", "tiny 1"])
        // `GPT-6 Mid` is better than Sol beyond the margins, so Sol stays
        // below it, although it ties with Terra.
        #expect(Self.order(terra: terra, sol: sol, others: [Self.row("GPT-6 Mid", 1480, by: "openai", margin: 10)])
            == ["top 10", "GPT-6.1 Terra 6", "GPT-6 Mid 5", "GPT-6.2 Sol 5", "tiny 1"])
    }

    // MARK: Policies

    private func expectPolicies(
        models: [AgentSettingsModelManifest],
        _ expected: [AgentProfileRole: (models: Set<String>, defaultID: String)],
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let result = Self.assign(models, Self.fourRows)

        for (role, policy) in expected {
            let profile = try Self.profile(role, in: result)
            let summary = Self.summary(profile)
            #expect(summary.models == policy.models, "bindings of \(role)", sourceLocation: sourceLocation)
            #expect(summary.defaultID == policy.defaultID, "default of \(role)", sourceLocation: sourceLocation)
        }
    }

    @Test
    func theFourModelPolicyOfEveryRole() throws {
        try expectPolicies(
            models: [Self.alpha, Self.bravo, Self.charlie, Self.delta],
            [
                // alpha, the best, is left to the roles below; delta (1) is too weak.
                .developer: (["p:bravo", "p:charlie"], "p:bravo"),
                .builder: (["p:alpha"], "p:alpha"),
                .planner: (["p:alpha", "p:bravo"], "p:alpha"),
                .reviewer: (["p:alpha", "p:bravo"], "p:alpha"),
                .generic: (["p:bravo"], "p:bravo"),
                // delta (1), charlie (6), and the lowest in 7–10, bravo (8).
                .reporter: (["p:bravo", "p:charlie", "p:delta"], "p:charlie"),
                .tester: (["p:bravo", "p:charlie", "p:delta"], "p:charlie")
            ]
        )
    }

    @Test
    func theTwoModelPolicyOfEveryRole() throws {
        try expectPolicies(
            models: [Self.delta, Self.alpha],
            [
                // alpha is the only one in 7–10, so Developer keeps it.
                .developer: (["p:alpha"], "p:alpha"),
                .builder: (["p:alpha"], "p:alpha"),
                .planner: (["p:alpha", "p:delta"], "p:alpha"),
                .reviewer: (["p:alpha", "p:delta"], "p:alpha"),
                .generic: (["p:alpha"], "p:alpha"),
                .reporter: (["p:alpha", "p:delta"], "p:delta"),
                .tester: (["p:alpha", "p:delta"], "p:delta")
            ]
        )
    }

    @Test
    func theSingleModelPolicyOfEveryRole() throws {
        // bravo has capability 8: nobody is lightweight, so the lowest score
        // is the only reporter and tester binding, which is bravo itself.
        try expectPolicies(
            models: [Self.bravo],
            Dictionary(
                uniqueKeysWithValues: AgentProfileRole.allCases.map {
                    ($0, (models: Set(["p:bravo"]), defaultID: "p:bravo"))
                }
            )
        )
    }

    @Test
    func reporterAndTesterTakeOnlyTheLowestScoreWhenNoModelIsLightweight() throws {
        // alpha 10 and bravo 8 on a scale that goes down to 1000.
        let result = Self.assign([Self.alpha, Self.bravo], Self.fourRows)

        for role in [AgentProfileRole.reporter, .tester] {
            let summary = Self.summary(try Self.profile(role, in: result))
            #expect(summary.models == ["p:bravo"])
            #expect(summary.defaultID == "p:bravo")
        }
    }

    @Test
    func sixIsStandardWorkAndSevenIsComplexWork() throws {
        // On 1000…2000: 1610 → 1 + round(5.49) = 6, 1620 → 1 + round(5.58) = 7.
        let models = [Self.model("p:six"), Self.model("p:seven")]
        let leaderboard = [Self.row("six", 1610), Self.row("seven", 1620), Self.row("lo", 1000), Self.row("hi", 2000)]

        let result = Self.assign(models, leaderboard)

        #expect(result.ranked.map(\.capability) == [7, 6])
        let summary = Self.summary(try Self.profile(.reporter, in: result))
        #expect(summary.models == ["p:six", "p:seven"])
        #expect(summary.defaultID == "p:six")
    }

    @Test
    func theBindingCarriesTheCatalogIdentityProviderThinkingAndCapability() throws {
        let model = Self.model("p:alpha", thinking: [.low, .high], defaultThinking: .low)
        let leaderboard = [Self.row("alpha (high)", 2000), Self.row("floor", 1000)]

        let result = Self.assign([model], leaderboard)

        let binding = try #require(try Self.profile(.builder, in: result).modelBindings.first)
        #expect(binding.id == "p:alpha")
        #expect(binding.modelID == "p:alpha")
        #expect(binding.modelProvider == ZenCODEAgentProfileSetupRunner.modelProviderTitle(for: model))
        #expect(binding.modelProvider == "Fixture")
        #expect(binding.thinkingSelection == .high)
        #expect(binding.capability == 10)
    }
}
