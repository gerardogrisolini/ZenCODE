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

    private static func model(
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

    private static func row(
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

    private static func agent(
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

    private static var everyRole: [AgentProfile] {
        AgentProfileRole.allCases.map { agent($0) }
    }

    /// Four models whose names the leaderboard knows, best first: capability
    /// 10, 8, 6, and 1 on the scale of `fourRows` (scores 2000, 1800, 1500, 1000).
    private static let alpha = model("p:alpha")
    private static let bravo = model("p:bravo")
    private static let charlie = model("p:charlie")
    private static let delta = model("p:delta")
    private static let fourRows = [
        row("alpha", 2000),
        row("bravo", 1800),
        row("charlie", 1500),
        row("delta", 1000)
    ]

    private static func assign(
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

    private static func profile(
        _ role: AgentProfileRole,
        in result: AgentBindingRanking.Result
    ) throws -> AgentProfile {
        try #require(result.agents.first { $0.role == role })
    }

    /// The model ids of a profile's bindings and its default; the profile
    /// keeps its bindings sorted by id, whatever the order they came in.
    private static func summary(_ profile: AgentProfile) -> (models: Set<String>, defaultID: String?) {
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
