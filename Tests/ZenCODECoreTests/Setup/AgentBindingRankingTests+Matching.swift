//
//  AgentBindingRankingTests+Matching.swift
//  ZenCODE
//

import Foundation
import Testing
@testable import ZenCODERuntime
@testable import ZenCODECore

extension AgentBindingRankingTests {
    // MARK: Matching

    @Test(arguments: [
        "claude-opus-4.5",
        "claude:claude-opus-4-5",
        "anthropic/claude-opus-4.5",
        "openrouter:anthropic/claude-opus-4.5",
        "anthropic/claude-opus-4.5:free"
    ])
    func aModelIsMatchedByTheNameInItsModelID(modelID: String) throws {
        let model = Self.model("catalog-id", modelID: modelID)

        let result = Self.assign([model], [Self.row("Claude-Opus-4-5", 1500)])

        #expect(result.ranked.map(\.model) == [model])
        #expect(result.unranked.isEmpty)
    }

    @Test
    func aSizeTagMatchesOnlyTheNameWithThatSize() {
        let model = Self.model("catalog-id", modelID: "qwen3:32b")

        #expect(Self.assign([model], [Self.row("Qwen3-32B", 1500)]).ranked.map(\.model) == [model])
        #expect(Self.assign([model], [Self.row("Qwen3", 1500), Self.row("Qwen3-8B", 1400)]).ranked.isEmpty)
    }

    @Test
    func theTitleMatchesWhenTheModelIDDoesNot() {
        let model = Self.model("catalog-id", modelID: "ds-17", title: "Claude Opus 4.5")

        let result = Self.assign([model], [Self.row("claude-opus-4-5", 1500)])

        #expect(result.ranked.map(\.model) == [model])
    }

    @Test
    func aNameWithAnotherModelIsNotMatched() {
        let result = Self.assign(
            [Self.model("p:claude-opus-4-5"), Self.model("p:mystery")],
            [
                // A later version, another major version, and other families.
                Self.row("claude-opus-4-6", 1500), Self.row("claude-opus-3-9", 1400),
                Self.row("claude-sonnet-4-4", 1350), Self.row("opus", 1300)
            ]
        )

        #expect(result.ranked.isEmpty)
        #expect(result.unranked.map(\.id) == ["p:claude-opus-4-5", "p:mystery"])
    }

    @Test(arguments: [
        ("claude opus 5 6", "claude opus #", [5, 6]),
        ("claude opus 5", "claude opus #", [5]),
        ("gpt 6 2 sol", "gpt # sol", [6, 2]),
        ("deepseek v4 1 flash", "deepseek # flash", [4, 1]),
        // Only the first run of numbers is the version.
        ("nano 5 large 2", "nano # large 2", [5])
    ])
    func theVersionIsTheFirstRunOfShortNumbers(key: String, family: String, version: [Int]) throws {
        let split = try #require(AgentBindingRanking.splitVersion(key))

        #expect(split.family == family)
        #expect(split.version == version)
    }

    @Test(arguments: ["claude opus", "model 2025", "qwen3 32b", "5 6", ""])
    func aKeyWithoutAVersionHasNone(key: String) {
        #expect(AgentBindingRanking.splitVersion(key) == nil)
    }

    @Test
    func aModelNewerThanTheLeaderboardUsesItsLatestEarlierVersion() throws {
        let newer = Self.model("p:claude-opus-5-6")
        let rows = [
            Self.row("Claude Opus 5", 1200),
            Self.row("Claude-Opus-5.5-20260101", 1400),
            Self.row("Claude-Opus-5.5-20260601", 1500),
            Self.row("Claude Opus 5.7", 1900)
        ]

        let earlier = try #require(Self.assign([newer], rows).ranked.first)
        #expect(earlier.arenaName == "Claude-Opus-5.5-20260601")
        #expect(earlier.version == .earlier)

        // Its own row wins as soon as there is one.
        let own = try #require(Self.assign([newer], rows + [Self.row("Claude Opus 5.6", 1300)]).ranked.first)
        #expect(own.arenaName == "Claude Opus 5.6")
        #expect(own.version == .same)
    }

    @Test
    func aNameWithoutAVersionUsesTheLatestOne() throws {
        let rows = [
            Self.row("DeepSeek-V4-Flash", 1900),
            Self.row("DeepSeek-V4.1-Flash-20261017 (Max)", 1400),
            Self.row("DeepSeek-V4.1-Flash-20261214 (Max)", 1500),
            Self.row("DeepSeek-V4.1-Pro", 1800)
        ]
        func ranked(_ modelID: String, _ rows: [ArenaLeaderboardEntry]) throws -> AgentBindingRanking.RankedModel {
            try #require(Self.assign([Self.model("deepseek:x", modelID: modelID)], rows).ranked.first)
        }

        let latest = try ranked("deepseek-flash", rows)
        #expect(latest.arenaName == "DeepSeek-V4.1-Flash-20261214")
        #expect(latest.version == .latest)
        // A date in the name still picks its own row.
        #expect(try ranked("deepseek-flash-1017", rows).arenaName == "DeepSeek-V4.1-Flash-20261017")
        // A row with the very same name wins.
        let same = try ranked("deepseek-flash", rows + [Self.row("DeepSeek Flash", 1000)])
        #expect(same.arenaName == "DeepSeek Flash")
        #expect(same.version == .same)
        // Another family is another model.
        #expect(Self.assign([Self.model("deepseek:x", modelID: "deepseek-nano")], rows).ranked.isEmpty)
    }

    @Test
    func theReportSaysWhenTheRowIsTheOneOfAnotherVersion() async {
        var output = ""

        _ = await ZenCODEAgentProfileSetupRunner.assignBindingsFromRanking(
            to: Self.everyRole,
            models: [Self.model("p:nova-5-6"), Self.model("p:nova-5-5"), Self.model("p:nova")],
            write: { output += $0 },
            fetch: { [Self.row("Nova 5.5", 1500)] }
        )

        #expect(output.contains("nova-5-6 · Nova 5.5 (earlier version) · 1500.00"))
        #expect(output.contains("nova-5-5 · Nova 5.5 · 1500.00"))
        #expect(output.contains("nova · Nova 5.5 (latest version) · 1500.00"))
    }

    @Test
    func anIdenticalNameBeatsTheDateStage() {
        let result = Self.assign(
            [Self.model("p:model-x")],
            [Self.row("model-x-20250101", 1900), Self.row("model-x", 1000), Self.row("filler", 2000)]
        )

        #expect(result.ranked.first?.arenaName == "model-x")
        #expect(result.ranked.first?.score == 1000)
    }

    @Test
    func theProviderIsNotPartOfTheKeyAndCannotWinOverTheDatedName() {
        // With the provider in the key, `acme claude opus 4 5` would be an
        // exact name and win over the right one, which has a date.
        let result = Self.assign(
            [Self.model("acme/claude-opus-4-5")],
            [Self.row("acme-claude-opus-4-5", 1900), Self.row("claude-opus-4-5-20251101", 1500)]
        )

        #expect(result.ranked.first?.arenaName == "claude-opus-4-5-20251101")
    }

    @Test(arguments: [
        ("claude-sonnet-4", "claude-sonnet-4-20250514"),
        ("claude-sonnet-4-20250514", "claude-sonnet-4-20250514"),
        ("claude-sonnet-4-0514", "claude-sonnet-4-20250514"),
        ("claude-sonnet-4-20250514", "claude-sonnet-4-0514"),
        ("claude-sonnet-4-20250101", "claude-sonnet-4-20250514")
    ])
    func theDateTokenIsRemovedFromBothSidesWhenNoNameIsIdentical(
        modelID: String,
        arenaName: String
    ) {
        let result = Self.assign([Self.model("p:\(modelID)")], [Self.row(arenaName, 1500)])

        #expect(result.ranked.first?.arenaName == arenaName)
    }

    @Test(arguments: [
        ("m", "m-20251101"),
        ("m-0514", "m-20250514"),
        ("m-20250514", "m-20250514"),
        ("m-1231", "m-20251101"),
        ("m-0101", "m-20240101")
    ])
    func severalDatedNamesPreferTheOneEndingWithTheCatalogDateThenTheGreatest(
        modelID: String,
        expected: String
    ) {
        let leaderboard = [
            Self.row("m-20250514", 1500),
            Self.row("m-20251101", 1600),
            Self.row("m-20240101", 1400)
        ]

        let result = Self.assign([Self.model("p:\(modelID)")], leaderboard)

        #expect(result.ranked.first?.arenaName == expected)
    }

    @Test
    func theArenaNameShownComesFromTheChosenRowNotTheFirstOfTheGroup() throws {
        // `Name-X (low)` and `name x (high)` are one name with two levels.
        let model = Self.model("p:name-x", thinking: [.low, .high], defaultThinking: .low)

        let result = Self.assign(
            [model],
            [Self.row("Name-X (low)", 1200), Self.row("name x (high)", 1800), Self.row("floor", 1000)]
        )

        let ranked = try #require(result.ranked.first)
        #expect(ranked.arenaName == "name x")
        #expect(ranked.score == 1800)
        #expect(ranked.thinkingSelection == .high)
    }

    // MARK: Variants and thinking

    @Test
    func theBestCompatibleRowGivesTheScoreAndTheThinkingLevel() throws {
        let model = Self.model("p:m", thinking: [.low, .high], defaultThinking: .low)
        let leaderboard = [
            Self.row("m (max)", 1900),
            Self.row("m (high)", 1400),
            Self.row("m (low)", 1300),
            Self.row("floor", 1000)
        ]

        let ranked = try #require(Self.assign([model], leaderboard).ranked.first)

        // `max` is not offered by the model.
        #expect(ranked.score == 1400)
        #expect(ranked.thinkingSelection == .high)
    }

    @Test
    func aRowWithoutALevelIsCompatibleAndGetsTheModelDefaultThinking() throws {
        let model = Self.model("p:m", thinking: [.low, .high], defaultThinking: .high)
        let leaderboard = [Self.row("m", 1500), Self.row("m (low)", 1400), Self.row("floor", 1000)]

        let ranked = try #require(Self.assign([model], leaderboard).ranked.first)

        #expect(ranked.score == 1500)
        #expect(ranked.thinkingSelection == .high)
    }

    @Test
    func aModelThatDoesNotThinkGetsNoThinkingWhateverTheRow() throws {
        let leaderboard = [Self.row("m (high)", 1500), Self.row("floor", 1000)]

        let ranked = try #require(Self.assign([Self.model("p:m")], leaderboard).ranked.first)

        #expect(ranked.score == 1500)
        #expect(ranked.thinkingSelection == nil)
    }

    @Test
    func withNoCompatibleRowTheBestScoreWinsAndTheModelDefaultIsUsed() throws {
        let model = Self.model("p:m", thinking: [.low], defaultThinking: .low)
        let leaderboard = [Self.row("m (high)", 1500), Self.row("m (max)", 1450), Self.row("floor", 1000)]

        let ranked = try #require(Self.assign([model], leaderboard).ranked.first)

        #expect(ranked.score == 1500)
        #expect(ranked.thinkingSelection == model.thinkingSelection(for: .high))
        #expect(ranked.thinkingSelection == .low)
    }

    // MARK: Capability

    @Test
    func capabilityRunsFromOneToTenAcrossTheWholeLeaderboard() throws {
        let result = Self.assign(
            [Self.alpha, Self.bravo, Self.charlie, Self.delta],
            Self.fourRows
        )

        // 1 + round(9 × (score − 1000) / 1000): 10, 7.2 → 8, 4.5 → 6, 1.
        #expect(result.ranked.map(\.capability) == [10, 8, 6, 1])
        #expect(result.ranked.map(\.score) == [2000, 1800, 1500, 1000])
    }

    @Test
    func theScaleCountsEveryRowIncludingTheOnesNoModelMatches() throws {
        let leaderboard = [Self.row("alpha", 1500), Self.row("other", 2000), Self.row("another", 1000)]

        let ranked = try #require(Self.assign([Self.alpha], leaderboard).ranked.first)

        #expect(ranked.capability == 6)
    }

    @Test
    func theScaleCountsTheRowsOfEveryThinkingLevel() throws {
        // The highest row of the leaderboard is a level the model does not offer.
        let model = Self.model("p:m", thinking: [.low], defaultThinking: .low)
        let leaderboard = [Self.row("m (low)", 1500), Self.row("m (max)", 2000), Self.row("floor", 1000)]

        let ranked = try #require(Self.assign([model], leaderboard).ranked.first)

        #expect(ranked.capability == 6)
    }

    @Test(arguments: [
        // All close to the top of the leaderboard, where its scale gives 9 and 10.
        ([1900.0, 1950, 2000], [10, 6, 1]),
        // Nothing in the middle: the nearest model moves, up or down.
        ([1000, 1100, 1900, 2000], [10, 9, 4, 1]),
        ([1000, 1050, 1700, 2000], [10, 6, 1, 1]),
        // The same score is the same capability.
        ([1000, 1100, 1100, 2000], [10, 4, 4, 1])
    ])
    func threeDifferentScoresCoverTheThreeBands(scores: [Double], expected: [Int]) {
        let names = scores.indices.map { "m\($0)" }
        let rows = zip(names, scores).map { Self.row($0, $1) }

        let result = Self.assign(names.map { Self.model("p:\($0)") }, rows + [Self.row("other", 0)])

        #expect(result.ranked.map(\.capability) == expected)
        for band in [1...3, 4...6, 7...10] {
            #expect(result.ranked.contains { band.contains($0.capability) })
        }
    }

    @Test
    func theLowestModelIsAtMostThreeEvenWithALowerVariant() throws {
        // The scale starts at base (low): base (high) would be 6 on it.
        let base = Self.model("p:base", thinking: [.low, .high], defaultThinking: .low)
        let models = [base, Self.model("p:mid"), Self.model("p:top")]
        let leaderboard = [
            Self.row("base (low)", 1000, cost: 1),
            Self.row("base (high)", 1500, cost: 2),
            Self.row("mid", 1600, cost: 3),
            Self.row("top", 2000, cost: 4)
        ]

        let result = Self.assign(models, leaderboard)

        #expect(result.ranked.map(\.capability) == [10, 6, 3])
        let binding = try #require(
            try Self.profile(.reporter, in: result).modelBindings.first { $0.id == "p:base" }
        )
        #expect(binding.thinkingSelection == .low)
        #expect(binding.capability == 1)
    }

    @Test
    func twoDifferentScoresStayOnTheScaleOfTheLeaderboard() {
        let result = Self.assign(
            [Self.model("p:a"), Self.model("p:b"), Self.model("p:c")],
            [Self.row("a", 2000), Self.row("b", 1900), Self.row("c", 1900), Self.row("floor", 1000)]
        )

        #expect(result.ranked.map(\.capability) == [10, 9, 9])
    }

    @Test
    func equalScoresGiveFive() throws {
        let leaderboard = [Self.row("alpha", 1500), Self.row("bravo", 1500)]

        let result = Self.assign([Self.alpha, Self.bravo], leaderboard)

        #expect(result.ranked.map(\.capability) == [5, 5])
    }

    @Test
    func aSingleRowGivesFive() throws {
        let ranked = try #require(Self.assign([Self.alpha], [Self.row("alpha", 1500)]).ranked.first)

        #expect(ranked.capability == 5)
    }

    @Test
    func nonFiniteScoresNeitherCrashNorSpreadTheScale() throws {
        let leaderboard = [
            Self.row("alpha", .infinity),
            Self.row("bravo", .nan),
            Self.row("charlie", 1000),
            Self.row("delta", 2000),
            Self.row("echo", -.infinity)
        ]
        let models = [Self.alpha, Self.bravo, Self.charlie, Self.delta, Self.model("p:echo")]

        let result = Self.assign(models, leaderboard)

        let capabilities = Dictionary(
            uniqueKeysWithValues: result.ranked.map { ($0.model.id, $0.capability) }
        )
        #expect(capabilities["p:alpha"] == 5)
        #expect(capabilities["p:bravo"] == 5)
        #expect(capabilities["p:echo"] == 5)
        #expect(capabilities["p:charlie"] == 1)
        #expect(capabilities["p:delta"] == 10)
    }

    @Test
    func aSpreadThatOverflowsKeepsTheEndsAndTheMiddle() throws {
        let huge = Double.greatestFiniteMagnitude
        // max − min overflows; the ratio does not: 0 is 4.5 → 6, huge / 2 is 6.75 → 8.
        let leaderboard = [
            Self.row("alpha", huge),
            Self.row("bravo", -huge),
            Self.row("charlie", 0),
            Self.row("delta", huge / 2)
        ]

        let result = Self.assign([Self.alpha, Self.bravo, Self.charlie, Self.delta], leaderboard)

        #expect(result.ranked.map(\.model.id) == ["p:alpha", "p:delta", "p:charlie", "p:bravo"])
        #expect(result.ranked.map(\.capability) == [10, 8, 6, 1])
    }

    @Test
    func aNumeratorThatOverflowsOverAFiniteSpreadKeepsTheScale() throws {
        let huge = Double.greatestFiniteMagnitude
        // The spread, huge / 2, is finite; 9 × (score − min) is not for the
        // first two: 9 → 10 and 4.5 → 6.
        let leaderboard = [Self.row("alpha", huge / 2), Self.row("bravo", huge / 4), Self.row("charlie", 0)]

        let result = Self.assign([Self.alpha, Self.bravo, Self.charlie], leaderboard)

        #expect(result.ranked.map(\.capability) == [10, 6, 1])
    }

    @Test
    func fractionalScoresBelowAndAboveZeroKeepTheMidpointsOfTheFormula() throws {
        // On −0.375…1.875 (spread 2.25): −0.25 is 9 × 0.125 / 2.25 = 0.5 → 1,
        // 0.75 is 9 × 1.125 / 2.25 = 4.5 → 5, both exact.
        let leaderboard = [
            Self.row("alpha", 1.875),
            Self.row("bravo", 0.75),
            Self.row("charlie", -0.25),
            Self.row("delta", -0.375)
        ]

        let result = Self.assign([Self.alpha, Self.bravo, Self.charlie, Self.delta], leaderboard)

        #expect(result.ranked.map(\.capability) == [10, 6, 2, 1])
    }
}
