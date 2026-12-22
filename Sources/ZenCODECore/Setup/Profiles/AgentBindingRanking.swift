//
//  AgentBindingRanking.swift
//  ZenCODE
//
//  Matches the configured models to the Arena agent leaderboard and assigns
//  the ranked bindings to the agent profiles, by role. Pure: no network, no
//  terminal, no disk.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// "Assign from Arena ranking": the models of the catalog that the Arena agent
/// leaderboard knows, ordered by score, become the model bindings of the agents
/// according to a policy for each role. Everything here is a function of its
/// arguments.
enum AgentBindingRanking {
    /// Which version of a model its leaderboard row is for.
    enum MatchedVersion: Equatable {
        /// The one the model names.
        case same
        /// An earlier one: the leaderboard does not know the model yet.
        case earlier
        /// The latest one: the model names no version, like the API names that
        /// always serve the current one.
        case latest
    }

    /// A configured model found in the leaderboard, with the row that stands
    /// for it: the Arena name and the score of that row, the capability of its
    /// place (see ``places(of:)``), and the thinking level the model uses for it.
    struct RankedModel: Equatable {
        let model: AgentSettingsModelManifest
        /// The Arena model name of the row, without the final parenthesis.
        let arenaName: String
        let version: MatchedVersion
        let score: Double
        /// 1–10, see ``CapabilityScale``.
        let capability: Int
        /// `costPerTask` of the row.
        let costPerTask: Double?
        let thinkingSelection: AgentThinkingSelection?
    }

    struct Result {
        /// The agents with the new bindings; the same count and order. With a
        /// `conflict`, the agents exactly as they were given.
        let agents: [AgentProfile]
        /// The matched models with their standard row, best first (see
        /// ``places(of:)``).
        let ranked: [RankedModel]
        /// The configured models the leaderboard does not know and the ones that
        /// run locally, in catalog order.
        let unranked: [AgentSettingsModelManifest]
        /// Why no agent was changed although some model is ranked: a short
        /// English sentence without final punctuation that names the profile
        /// and the binding or model at fault. `nil` when the bindings were
        /// assigned, or when no model is ranked.
        let conflict: String?
    }

    /// The capabilities for simple, standard, and complex work: the ranges of
    /// task complexity that delegation routes by.
    static let simpleBand = 1...3
    static let standardBand = 4...6
    static let complexBand = 7...10

    /// Replaces, in every agent, the bindings of the ranked models with the
    /// ones the policy of its role selects.
    ///
    /// - Each model is matched to a leaderboard name (see ``catalogKeys(for:)``,
    ///   ``normalizedKey(_:)``, ``splitDateToken(_:)``), or to the one of an
    ///   earlier version of it, or of the latest version when it names none
    ///   (``splitVersion(_:)``). The rows of that name are its variants, one for
    ///   each thinking level. A model that runs locally is not matched: the
    ///   leaderboard measures the hosted one.
    /// - The standard row is the highest score among the rows without a level
    ///   or with a level the model offers (`availableThinkingSelections`), and
    ///   the highest of all the rows when none is compatible. Reporter and
    ///   Tester use the compatible row with the lowest `costPerTask` (the lowest
    ///   score when none has a cost), or the standard row when none is compatible.
    /// - The models are ordered by score, but between two of the same
    ///   organization that the leaderboard cannot tell apart the newer version
    ///   goes first (see ``places(of:)``).
    /// - A binding takes its capability from the score of its place, on the scale
    ///   of the matched models, so that some model covers each of the bands 1–3,
    ///   4–6, and 7–10 (see ``CapabilityScale``).
    /// - A binding the agent already has is replaced when it resolves to a
    ///   ranked model as delegation and the save resolve it
    ///   (``AgentDelegationCatalog/catalogModel(for:in:)``: every identifier of
    ///   the catalog, then the provider of the binding). The others stay: a
    ///   binding of a model that is not ranked, of a model that is not
    ///   configured, or whose reference is ambiguous. Without new bindings the
    ///   agent is returned as it is, with its default; otherwise the default is
    ///   the one the policy sets.
    /// - Every profile is checked before anything changes: no binding is lost
    ///   when the profile normalizes them (one id or one model reference for
    ///   each), the default is the one of the policy, every new binding
    ///   resolves to its own model alone, every kept binding that resolved
    ///   still resolves to the same model, and the save (which keeps the
    ///   resolved bindings only) keeps the new ones and the default. A
    ///   failure in any profile is the `conflict` of the result, and then no
    ///   agent changes.
    static func assign(
        to agents: [AgentProfile],
        models: [AgentSettingsModelManifest],
        leaderboard: [ArenaLeaderboardEntry]
    ) -> Result {
        let groups = groups(of: leaderboard)

        var matched: [Variants] = []
        var unranked: [AgentSettingsModelManifest] = []
        for model in models {
            guard !runsLocally(model), let match = match(for: model, in: groups) else {
                unranked.append(model)
                continue
            }
            matched.append(variants(of: model, in: match.group, version: match.version))
        }
        let scale = CapabilityScale(leaderboard: leaderboard.map(\.score), models: matched)
        let standardPlaces = places(of: matched.map(\.standard))
        var highest = Array(repeating: 0, count: matched.count)
        for place in standardPlaces {
            highest[place.index] = scale.capability(ofStandard: place.score)
        }
        let standard = standardPlaces.map { place in
            ranked(matched[place.index], by: matched[place.index].standard, capability: highest[place.index])
        }
        let economy = places(of: matched.map(\.economy)).map { place in
            let variants = matched[place.index]
            let isStandard = variants.economy.entry.score == variants.standard.entry.score
            return ranked(
                variants,
                by: variants.economy,
                capability: isStandard
                    ? highest[place.index]
                    : scale.capability(of: place.score, atMost: highest[place.index])
            )
        }

        let rankedKeys = Set(standard.map { identityKey($0.model.id) })
        var updated: [AgentProfile] = []
        for agent in agents {
            guard let selection = selection(for: agent.role, standard: standard, economy: economy) else {
                updated.append(agent)
                continue
            }
            do throws(Conflict) {
                updated.append(
                    try assigned(selection, to: agent, rankedKeys: rankedKeys, models: models)
                )
            } catch {
                return Result(agents: agents, ranked: standard, unranked: unranked, conflict: error.reason)
            }
        }
        return Result(agents: updated, ranked: standard, unranked: unranked, conflict: nil)
    }

    // MARK: - Assignment

    /// A profile that cannot take the bindings of the ranking without losing
    /// or misrouting one.
    private struct Conflict: Error {
        let reason: String
    }

    /// `agent` with the bindings of `selection` in place of the ones that
    /// resolve to a ranked model, after the checks described in
    /// ``assign(to:models:leaderboard:)``.
    private static func assigned(
        _ selection: Selection,
        to agent: AgentProfile,
        rankedKeys: Set<String>,
        models: [AgentSettingsModelManifest]
    ) throws(Conflict) -> AgentProfile {
        let profileName = "profile '\(agent.id)'"
        let new = selection.models.map { (binding: binding(for: $0), model: $0.model) }
        let defaultBinding = binding(for: selection.defaultModel)
        let kept = agent.modelBindings.filter { old in
            guard case let .success(model) = AgentDelegationCatalog.catalogModel(for: old, in: models) else {
                return true
            }
            return !rankedKeys.contains(identityKey(model.id))
        }

        // `AgentProfile` keeps one binding for each id and for each model
        // reference, so a kept binding that shares either with a new one
        // would push one of the two out.
        for (binding, model) in new {
            if let other = kept.first(where: { bindingKey($0.id) == bindingKey(binding.id) }) {
                throw Conflict(
                    reason: "\(profileName) keeps binding '\(other.id)' for model '\(other.modelID)', "
                        + "the id of the new binding for model '\(model.id)'"
                )
            }
            if let other = kept.first(where: { bindingKey($0.modelID) == bindingKey(binding.modelID) }) {
                throw Conflict(
                    reason: "\(profileName) keeps binding '\(other.id)' for reference '\(other.modelID)', "
                        + "the model of the new binding '\(binding.id)'"
                )
            }
        }

        let intended = new.map(\.binding) + kept
        let profile = ZenCODEAgentProfileSetupRunner.profile(
            basedOn: agent,
            modelBindings: intended,
            defaultModelBindingID: defaultBinding.id
        )
        if let lost = intended.first(where: { !profile.modelBindings.contains($0) }) {
            throw Conflict(reason: "\(profileName) would lose binding '\(lost.id)' for model '\(lost.modelID)'")
        }
        guard profile.modelBindings.count == intended.count,
              profile.defaultModelBinding == defaultBinding else {
            throw Conflict(reason: "\(profileName) would not default to model '\(selection.defaultModel.model.id)'")
        }

        let snapshot = AgentDelegationCatalogSnapshot.available(models: models)
        let before = AgentDelegationCatalog.resolvedBindings(for: agent, snapshot: snapshot)
        let after = AgentDelegationCatalog.resolvedBindings(for: profile, snapshot: snapshot)
        func resolves(_ binding: AgentModelBinding, to modelID: String) -> Bool {
            after.bindings.contains {
                $0.binding == binding && identityKey($0.canonicalModelID) == identityKey(modelID)
            }
        }
        for (binding, model) in new where !resolves(binding, to: model.id) {
            throw Conflict(
                reason: "the new binding '\(binding.id)' of \(profileName) "
                    + "does not resolve to model '\(model.id)' alone"
            )
        }
        // The baseline: what resolved before still resolves to the same model.
        // Kept bindings that did not resolve (models that are not configured,
        // ambiguous references, duplicates) are not this action's concern.
        for old in before.bindings where kept.contains(old.binding) && !resolves(old.binding, to: old.canonicalModelID) {
            throw Conflict(
                reason: "binding '\(old.bindingID)' of \(profileName) "
                    + "would no longer resolve to model '\(old.canonicalModelID)'"
            )
        }

        // The save keeps only the resolved bindings, in their routing form,
        // with the same default id.
        let saved = ZenCODEAgentProfileSetupRunner.profile(
            basedOn: profile,
            modelBindings: after.bindings.map(\.routingBinding),
            defaultModelBindingID: profile.defaultModelBindingID
        )
        for (binding, model) in new where !saved.modelBindings.contains(where: {
            $0.id == binding.id && identityKey($0.modelID) == identityKey(model.id)
        }) {
            throw Conflict(reason: "\(profileName) would lose binding '\(binding.id)' when saved")
        }
        guard saved.defaultModelBinding?.id == defaultBinding.id else {
            throw Conflict(
                reason: "\(profileName) would not default to model '\(selection.defaultModel.model.id)' when saved"
            )
        }
        return profile
    }

    private static let identifierLocale = Locale(identifier: "en_US_POSIX")

    /// A model identity as ``AgentDelegationCatalog`` compares it: trimmed,
    /// without case and diacritics.
    private static func identityKey(_ value: String) -> String {
        value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: identifierLocale)
            .lowercased(with: identifierLocale)
    }

    /// A binding id or model reference as ``AgentProfile`` compares them when
    /// it normalizes its bindings: trimmed and lowercase.
    private static func bindingKey(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    // MARK: - Order

    /// A place in the order of the models: the index of the row that takes it,
    /// and the score that gives its capability.
    private struct Place {
        var index: Int
        let score: Double
    }

    /// The places of `rows`, one for each model, best first.
    ///
    /// The order is the one of the scores; the catalog order settles a tie. Two
    /// models of one organization whose score intervals overlap are a tie too, as
    /// far as the leaderboard can tell, and the one with the newer version in its
    /// Arena name goes first (`GPT-6.2 Sol` before `GPT-6.1 Terra`). They swap
    /// their places, each with its score, so the models of the other
    /// organizations stay where they are. A model never goes past one of its
    /// organization that is better beyond the margin of error. Rows without an
    /// organization, an interval, or a version keep the order of the scores.
    private static func places(of rows: [Row]) -> [Place] {
        var places = rows.enumerated()
            .sorted { $0.element.entry.score != $1.element.entry.score
                ? $0.element.entry.score > $1.element.entry.score
                : $0.offset < $1.offset }
            .map { Place(index: $0.offset, score: $0.element.entry.score) }
        let slotsByOrganization = Dictionary(grouping: places.indices) {
            normalizedKey(rows[places[$0].index].entry.organization ?? "")
        }
        for (organization, slots) in slotsByOrganization where !organization.isEmpty {
            // Every swap puts a newer version before an older one, so this ends.
            var swapped = true
            while swapped {
                swapped = false
                for (upper, lower) in zip(slots, slots.dropFirst())
                where isNewerTie(rows[places[lower].index], of: rows[places[upper].index]) {
                    let index = places[upper].index
                    places[upper].index = places[lower].index
                    places[lower].index = index
                    swapped = true
                }
            }
        }
        return places
    }

    /// Whether the score intervals of the two rows overlap and `row` is for a
    /// newer version than `other`.
    private static func isNewerTie(_ row: Row, of other: Row) -> Bool {
        func version(_ row: Row) -> [Int]? {
            splitVersion(splitDateToken(normalizedKey(row.name)).base)?.version
        }
        guard let interval = row.entry.scoreInterval, let otherInterval = other.entry.scoreInterval,
              interval.overlaps(otherInterval),
              let newer = version(row), let older = version(other) else { return false }
        return older.lexicographicallyPrecedes(newer)
    }

    // MARK: - Policies

    /// The bindings of a role, from the models in order, best first.
    ///
    /// | Role | Bindings | Default |
    /// | --- | --- | --- |
    /// | developer | all in 4–10 without the first of all | the lowest in 7–10 |
    /// | builder | the first | the first |
    /// | planner, reviewer | the first two | the first |
    /// | generic | the default of developer | that one |
    /// | reporter, tester | the cheapest two in 1–3 and in 4–6, the lowest in 7–10 | the best in 4–6 |
    ///
    /// `nil` when no model is ranked. See ``developerSelection(from:)`` and
    /// ``reporterSelection(standard:economy:)``.
    private static func selection(
        for role: AgentProfileRole,
        standard: [RankedModel],
        economy: [RankedModel]
    ) -> Selection? {
        guard let first = standard.first else { return nil }
        switch role {
        case .developer:
            return developerSelection(from: standard)
        case .builder:
            return ([first], first)
        case .planner, .reviewer:
            return (Array(standard.prefix(2)), first)
        case .generic:
            return developerSelection(from: standard).map { ([$0.defaultModel], $0.defaultModel) }
        case .reporter, .tester:
            return reporterSelection(standard: standard, economy: economy)
        }
    }

    private typealias Selection = (models: [RankedModel], defaultModel: RankedModel)

    /// The models of ``standardBand`` and ``complexBand``: the ones of
    /// ``simpleBand`` are too weak to write code, and only when there is no other
    /// the best of them is taken. The first of all is left to Planner, Reviewer,
    /// and Builder when another model is in ``complexBand``. The default is the
    /// lowest one selected there, otherwise the best selected.
    private static func developerSelection(from standard: [RankedModel]) -> Selection? {
        let complex = models(of: standard, in: complexBand)
        let strong = complex.count > 1 ? Array(complex.dropFirst()) : complex
        let capable = strong + models(of: standard, in: standardBand)
        let selected = capable.isEmpty ? Array(standard.prefix(1)) : capable
        return (strong.last ?? selected.first).map { (selected, $0) }
    }

    /// Light and frequent work: the two models of ``simpleBand`` and the two of
    /// ``standardBand`` that cost the least per task, by their `economy` row,
    /// and for the rare complex task the lowest model of ``complexBand`` not
    /// taken yet, by its `economy` row when that is in the band too. The default
    /// is the best one taken in ``standardBand``, otherwise in ``simpleBand``.
    private static func reporterSelection(standard: [RankedModel], economy: [RankedModel]) -> Selection? {
        var selected = cheapest(2, of: models(of: economy, in: standardBand))
            + cheapest(2, of: models(of: economy, in: simpleBand))
        if let lowest = models(of: standard, in: complexBand).last(where: { candidate in
            !selected.contains { $0.model.id == candidate.model.id }
        }) {
            selected.append(
                models(of: economy, in: complexBand).first { $0.model.id == lowest.model.id } ?? lowest
            )
        }
        return selected.first.map { (selected, $0) }
    }

    private static func models(of ranked: [RankedModel], in band: ClosedRange<Int>) -> [RankedModel] {
        ranked.filter { band.contains($0.capability) }
    }

    /// The `count` models that cost the least per task, in the order of
    /// `models` (by score, best first). A model without a cost comes after the
    /// ones with a cost, and the better score settles a tie.
    private static func cheapest(_ count: Int, of models: [RankedModel]) -> [RankedModel] {
        models.enumerated()
            .sorted {
                let cost = $0.element.costPerTask ?? .infinity
                let otherCost = $1.element.costPerTask ?? .infinity
                return cost != otherCost ? cost < otherCost : $0.offset < $1.offset
            }
            .prefix(count)
            .sorted { $0.offset < $1.offset }
            .map(\.element)
    }

    /// Whether `model` is served by the local DS4 runtime.
    private static func runsLocally(_ model: AgentSettingsModelManifest) -> Bool {
        model.ds4Runtime != nil || model.provider?.ds4Runtime != nil
    }

    private static func binding(for ranked: RankedModel) -> AgentModelBinding {
        AgentModelBinding(
            id: ranked.model.id,
            modelID: ranked.model.id,
            modelProvider: ZenCODEAgentProfileSetupRunner.modelProviderTitle(for: ranked.model),
            thinkingSelection: ranked.thinkingSelection,
            capability: ranked.capability
        )
    }

    // MARK: - Rows and capability

    /// The capability of a score.
    ///
    /// Delegation gives a task to the binding with the lowest capability that
    /// meets its complexity, so what matters is how the configured models
    /// compare with each other, and that simple, standard, and complex work each
    /// have a model. On the scale of the whole leaderboard the configured models
    /// can all fall in one band.
    ///
    /// - The scale runs over the rows the matched models can use. The best model
    ///   is therefore 10.
    /// - The lowest model is at most 3. When no model is in 4–6, the one nearest
    ///   to the middle of that band, the best and the lowest excluded, is moved
    ///   to its nearest end. The order of the models never changes.
    /// - Fewer than three different scores cannot cover three bands: the scale is
    ///   then the one of the whole leaderboard.
    private struct CapabilityScale {
        private let range: ScoreScale
        /// The capabilities of the standard rows, by score; empty on the scale
        /// of the whole leaderboard.
        private var standard: [Double: Int] = [:]

        init(leaderboard: [Double], models: [Variants]) {
            let scores = Set(models.map(\.standard.entry.score).filter(\.isFinite)).sorted(by: >)
            guard scores.count >= 3 else {
                range = ScoreScale(scores: leaderboard)
                return
            }
            let range = ScoreScale(scores: models.flatMap(\.scores))
            self.range = range

            let last = scores.count - 1
            var capabilities = scores.map(range.capability)
            capabilities[last] = min(capabilities[last], simpleBand.upperBound)
            func distanceFromTheMiddle(_ index: Int) -> Double {
                abs((range.position(of: scores[index]) ?? 0) - 4)
            }
            if !capabilities.contains(where: standardBand.contains),
               let nearest = (1..<last).min(by: { distanceFromTheMiddle($0) < distanceFromTheMiddle($1) }) {
                capabilities[nearest] = min(
                    max(capabilities[nearest], standardBand.lowerBound),
                    standardBand.upperBound
                )
            }
            standard = Dictionary(uniqueKeysWithValues: zip(scores, capabilities))
        }

        /// The capability of a standard row whose place has `score`.
        func capability(ofStandard score: Double) -> Int {
            standard[score] ?? range.capability(of: score)
        }

        /// The capability of another row whose place has `score`: never above
        /// `highest`, the one of the standard row of its model.
        func capability(of score: Double, atMost highest: Int) -> Int {
            min(range.capability(of: score), highest)
        }
    }

    /// The range of the finite scores of a set of rows.
    private struct ScoreScale {
        let lowest: Double
        let highest: Double

        init(scores: [Double]) {
            let finite = scores.filter(\.isFinite)
            lowest = finite.min() ?? 0
            highest = finite.max() ?? 0
        }

        /// `1 + round(9 × (score − min) / (max − min))` limited to 1…10; 5
        /// when the scores have no spread or `score` is not a finite number.
        func capability(of score: Double) -> Int {
            guard let position = position(of: score) else { return 5 }
            return 1 + Int(min(max(position.rounded(), 0), 9))
        }

        /// `9 × (score − min) / (max − min)`; `nil` when the scores have no
        /// spread or `score` is not a finite number.
        ///
        /// When the spread or the numerator overflows (scores near
        /// ±`greatestFiniteMagnitude`), the same ratio is taken on the scores
        /// scaled by 2⁻⁵, which neither overflows nor changes it.
        func position(of score: Double) -> Double? {
            guard score.isFinite, highest > lowest else { return nil }
            var position = 9 * (score - lowest) / (highest - lowest)
            if !(highest - lowest).isFinite || !(9 * (score - lowest)).isFinite {
                let factor = 0x1p-5
                position = 9 * (score * factor - lowest * factor) / (highest * factor - lowest * factor)
            }
            return position.isFinite ? position : nil
        }
    }

    /// A matched model with the rows that can stand for it.
    private struct Variants {
        let model: AgentSettingsModelManifest
        let version: MatchedVersion
        let standard: Row
        /// The row Reporter and Tester use.
        let economy: Row
        /// The scores of the compatible rows, or the one of `standard` when no
        /// row is compatible.
        let scores: [Double]
    }

    /// `model` with its standard row in `group` and the row Reporter and
    /// Tester use, both taken from the same compatible rows.
    private static func variants(
        of model: AgentSettingsModelManifest,
        in group: Group,
        version: MatchedVersion
    ) -> Variants {
        let offered = model.availableThinkingSelections
        let compatible = group.rows.filter { $0.level.map(offered.contains) ?? true }
        guard !compatible.isEmpty else {
            let row = best(of: group.rows)
            return Variants(
                model: model,
                version: version,
                standard: row,
                economy: row,
                scores: [row.entry.score]
            )
        }
        return Variants(
            model: model,
            version: version,
            standard: best(of: compatible),
            economy: cheapest(of: compatible),
            scores: compatible.map(\.entry.score)
        )
    }

    private static func ranked(_ variants: Variants, by row: Row, capability: Int) -> RankedModel {
        let model = variants.model
        return RankedModel(
            model: model,
            arenaName: row.name,
            version: variants.version,
            score: row.entry.score,
            capability: capability,
            costPerTask: row.entry.costPerTask,
            thinkingSelection: model.supportsThinking ? model.thinkingSelection(for: row.level) : nil
        )
    }

    /// The highest score; the first row wins a tie. `rows` is not empty.
    private static func best(of rows: [Row]) -> Row {
        rows.dropFirst().reduce(rows[0]) { $1.entry.score > $0.entry.score ? $1 : $0 }
    }

    /// The lowest `costPerTask` among the rows that have one, and the better
    /// score for the same cost; the lowest score when no row has a cost. The
    /// first row wins a tie. `rows` is not empty.
    private static func cheapest(of rows: [Row]) -> Row {
        let priced = rows.filter { $0.entry.costPerTask != nil }
        guard !priced.isEmpty else {
            return rows.dropFirst().reduce(rows[0]) { $1.entry.score < $0.entry.score ? $1 : $0 }
        }
        return priced.dropFirst().reduce(priced[0]) { cheapest, row in
            let cost = row.entry.costPerTask ?? .infinity
            let cheapestCost = cheapest.entry.costPerTask ?? .infinity
            return cost < cheapestCost || (cost == cheapestCost && row.entry.score > cheapest.entry.score)
                ? row
                : cheapest
        }
    }

    // MARK: - Names

    /// One leaderboard row with its name taken apart.
    private struct Row {
        let entry: ArenaLeaderboardEntry
        /// The Arena name without the final parenthesis.
        let name: String
        let level: AgentThinkingSelection?
    }

    /// The rows of one Arena name, whatever their thinking level.
    private struct Group {
        let key: String
        /// `key` without its date token.
        let baseKey: String
        let dateToken: String?
        let rows: [Row]
    }

    /// The Arena name of a row, and its thinking level when the name ends with
    /// a parenthesis that holds one of `max`, `xhigh`, `high`, `medium`, `low`,
    /// or `minimal`, in any case. Another label gives no level; the final
    /// parenthesis is removed all the same.
    static func parse(
        arenaModelName rawName: String
    ) -> (name: String, level: AgentThinkingSelection?) {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix(")"), let open = trimmed.lastIndex(of: "(") else {
            return (trimmed, nil)
        }
        let label = trimmed[trimmed.index(after: open)..<trimmed.index(before: trimmed.endIndex)]
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let name = trimmed[..<open].trimmingCharacters(in: .whitespacesAndNewlines)
        let level: AgentThinkingSelection?
        switch label {
        case "max": level = .max
        case "xhigh": level = .xhigh
        case "high": level = .high
        case "medium": level = .medium
        case "low": level = .low
        case "minimal": level = .minimal
        default: level = nil
        }
        return (name, level)
    }

    /// Lowercase, without diacritics, with every run of letters and digits
    /// separated from the next by one space: `Claude-Opus 4.5` becomes
    /// `claude opus 4 5`.
    static func normalizedKey(_ value: String) -> String {
        let folded = value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .lowercased()
        var tokens: [String] = []
        var current = ""
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                tokens.append(current)
                current = ""
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens.joined(separator: " ")
    }

    /// `key` without its final token when that is a date of 4 or 8 digits
    /// (`0805`, `20250805`), and the token. A key that is only that token keeps it.
    static func splitDateToken(_ key: String) -> (base: String, dateToken: String?) {
        let tokens = key.split(separator: " ", omittingEmptySubsequences: true)
        guard tokens.count > 1, let last = tokens.last,
              last.count == 4 || last.count == 8,
              last.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }) else {
            return (key, nil)
        }
        return (tokens.dropLast().joined(separator: " "), String(last))
    }

    /// `key` with its version taken out, and the version: the first run of
    /// numbers of one or two digits, with or without a `v` (`claude opus 5 6` is
    /// `claude opus #` and 5, 6; `deepseek v4 1 flash` is `deepseek # flash` and
    /// 4, 1). `nil` for a key without such a number, or with nothing else.
    static func splitVersion(_ key: String) -> (family: String, version: [Int])? {
        func number(_ token: Substring) -> Int? {
            let digits = token.hasPrefix("v") ? token.dropFirst() : token
            guard (1...2).contains(digits.count),
                  digits.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }) else { return nil }
            return Int(digits)
        }
        let tokens = key.split(separator: " ")
        guard let start = tokens.firstIndex(where: { number($0) != nil }) else { return nil }
        let version = tokens[start...].prefix { number($0) != nil }
        guard version.count < tokens.count else { return nil }
        return (
            (tokens[..<start] + [versionMark] + tokens[version.endIndex...]).joined(separator: " "),
            version.compactMap(number)
        )
    }

    /// What stands for the version in the family of ``splitVersion(_:)``.
    private static let versionMark: Substring = "#"

    /// The keys a catalog model is looked up by, most specific first: the name
    /// in its `modelID` (see ``modelName(inModelID:)``), and its title when it
    /// has one.
    static func catalogKeys(for model: AgentSettingsModelManifest) -> [String] {
        let name = modelName(inModelID: model.modelID)
        var keys: [String] = []
        for key in [name, model.title ?? ""].map(normalizedKey) where !key.isEmpty && !keys.contains(key) {
            keys.append(key)
        }
        return keys
    }

    /// The model name in `modelID`, without the provider and the tag.
    ///
    /// The provider is what comes before the last `/`, or before the `:` of an
    /// ID with no `/` (`claude:claude-opus-4-5`). Any other `:` starts a tag,
    /// which is not part of the name (`deepseek/deepseek-r1:free`), unless it is
    /// a size: `qwen3:32b` is `qwen3 32b`, because another size is another model.
    private static func modelName(inModelID modelID: String) -> String {
        let slash = modelID.lastIndex(of: "/")
        let segment = slash.map { modelID[modelID.index(after: $0)...] } ?? modelID[...]
        let parts = segment.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count > 1, let last = parts.last else { return String(segment) }
        let name = parts[parts.count - 2]
        if last.range(
            of: #"^[0-9]+(\.[0-9]+)?[bm]\b"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil {
            return "\(name) \(last)"
        }
        return String(slash != nil || parts.count > 2 ? name : last)
    }

    /// The rows grouped by normalized name, in the order the names appear.
    private static func groups(of leaderboard: [ArenaLeaderboardEntry]) -> [Group] {
        var order: [String] = []
        var rowsByKey: [String: [Row]] = [:]
        for entry in leaderboard {
            let parsed = parse(arenaModelName: entry.modelName)
            let key = normalizedKey(parsed.name)
            guard !key.isEmpty else { continue }
            if rowsByKey[key] == nil {
                order.append(key)
            }
            rowsByKey[key, default: []].append(
                Row(entry: entry, name: parsed.name, level: parsed.level)
            )
        }
        return order.map { key in
            let split = splitDateToken(key)
            return Group(
                key: key,
                baseKey: split.base,
                dateToken: split.dateToken,
                rows: rowsByKey[key] ?? []
            )
        }
    }

    /// The Arena name of `model`: the first of its keys that a name equals; or,
    /// with the date token (4 or 8 digits at the end) taken off both sides, the
    /// first key that some name equals. Of several such names the one whose
    /// date token ends with the catalog's wins, then the greater date token.
    ///
    /// Without such a name, another version can stand for the model:
    ///
    /// - a model newer than the leaderboard uses the latest earlier version with
    ///   the same major number (`claude-opus-5-6` uses `claude-opus-5-5`), never
    ///   a later one;
    /// - a model that names no version uses the latest one (`deepseek-flash`
    ///   uses `deepseek-v4.1-flash`).
    private static func match(
        for model: AgentSettingsModelManifest,
        in groups: [Group]
    ) -> (group: Group, version: MatchedVersion)? {
        let keys = catalogKeys(for: model)
        for key in keys {
            if let group = groups.first(where: { $0.key == key }) {
                return (group, .same)
            }
        }
        for key in keys {
            let split = splitDateToken(key)
            let candidates = groups.filter { $0.baseKey == split.base }
            if let group = preferred(among: candidates, catalogDateToken: split.dateToken) {
                return (group, .same)
            }
        }
        let versioned = groups.compactMap { group in
            splitVersion(group.baseKey).map { (group: group, family: $0.family, version: $0.version) }
        }
        for key in keys {
            let split = splitDateToken(key)
            let own = splitVersion(split.base)
            let candidates = versioned.filter { other in
                guard let own else {
                    return other.family.split(separator: " ").filter { $0 != versionMark }
                        .joined(separator: " ") == split.base
                }
                return other.family == own.family
                    && other.version.first == own.version.first
                    && other.version.lexicographicallyPrecedes(own.version)
            }
            guard let latest = candidates.map(\.version).max(by: { $0.lexicographicallyPrecedes($1) }),
                  let group = preferred(
                      among: candidates.filter { $0.version == latest }.map(\.group),
                      catalogDateToken: own == nil ? split.dateToken : nil
                  ) else { continue }
            return (group, own == nil ? .latest : .earlier)
        }
        return nil
    }

    private static func preferred(among groups: [Group], catalogDateToken: String?) -> Group? {
        guard var preferred = groups.first else { return nil }
        for group in groups.dropFirst()
        where isPreferred(group, over: preferred, catalogDateToken: catalogDateToken) {
            preferred = group
        }
        return preferred
    }

    private static func isPreferred(
        _ group: Group,
        over other: Group,
        catalogDateToken: String?
    ) -> Bool {
        func endsWithCatalogDate(_ group: Group) -> Bool {
            guard let catalogDateToken, let token = group.dateToken else { return false }
            return token.hasSuffix(catalogDateToken)
        }
        let groupMatches = endsWithCatalogDate(group)
        let otherMatches = endsWithCatalogDate(other)
        if groupMatches != otherMatches {
            return groupMatches
        }
        return (group.dateToken.flatMap { Int($0) } ?? -1) > (other.dateToken.flatMap { Int($0) } ?? -1)
    }
}
