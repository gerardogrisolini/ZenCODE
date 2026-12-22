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
}
