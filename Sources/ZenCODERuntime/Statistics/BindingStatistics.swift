//
//  BindingStatistics.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 01/01/27.
//

import Foundation

/// The coordinator's judgment, given as it closes it, of one sub-agent that ran on a model
/// binding. It carries no task text.
struct BindingVerdict: Codable, Equatable, Sendable {
    let accepted: Bool
    /// The complexity the binding was chosen by.
    let complexity: Int
    /// Local day, `yyyy-MM-dd`.
    let day: String
    let model: String
    let profile: String
    /// The line version, as in the usage deltas.
    var v = UsageStatisticsStore.lineVersion
}

/// `/stats bindings`: whether the capability of each model binding is too high or too low.
enum BindingStatistics {
    /// The latest judgments of one profile and model that count.
    static let window = 20
    /// Judgments a group needs before it says anything.
    static let minimumVerdicts = 5
    /// A capability is too high once one judgment in this many, within it, is a rejection.
    static let rejectionDivisor = 4

    /// The advice for a binding of `capability`, from its latest judgments, at most ``window``.
    ///
    /// Judgments are grouped by the complexity of the work, not by the capability the binding had
    /// then: when a raise to K+1 fails and goes back to K, those rejections at K+1 still count at
    /// the limit and keep the raise from being advised again.
    static func advice(capability: Int, verdicts: [BindingVerdict]) -> String {
        let within = verdicts.filter { $0.complexity <= capability }
        let atLimit = verdicts.filter { $0.complexity >= capability }
        if capability > TaskRecord.complexityRange.lowerBound, within.count >= minimumVerdicts,
           within.count(where: { !$0.accepted }) * rejectionDivisor >= within.count {
            return "lower to \(capability - 1)"
        }
        if capability < TaskRecord.complexityRange.upperBound, atLimit.count >= minimumVerdicts,
           atLimit.allSatisfy(\.accepted) {
            return "raise to \(capability + 1)"
        }
        let judged = max(within.count, atLimit.count)
        return judged >= minimumVerdicts ? "keep" : "not enough data (\(judged)/\(minimumVerdicts))"
    }

    /// The report as Markdown: one row per binding with a capability, in the order of `profiles`
    /// and then by capability. A binding takes the verdicts of the model of `models` it refers to
    /// now. `verdicts` are oldest first.
    static func markdown(
        profiles: [AgentProfile],
        models: [AgentSettingsModelManifest],
        verdicts: [BindingVerdict],
        isRecordingEnabled: Bool
    ) -> String {
        let rows = profiles.flatMap { profile in
            profile.modelBindings
                .compactMap { binding in binding.capability.map { (binding: binding, capability: $0) } }
                .sorted { $0.capability < $1.capability }
                .map { binding, capability in
                    // A verdict stores the canonical model ID, which the binding may name by an
                    // alias; the binding `id` may still name a model it referred to before.
                    let modelID = (try? AgentDelegationCatalog.catalogModel(for: binding, in: models).get().id)
                        ?? binding.modelID
                    let modelKey = AgentDelegationCatalog.lookupKey(modelID)
                    let judged = verdicts.filter {
                        $0.profile == profile.name && AgentDelegationCatalog.lookupKey($0.model) == modelKey
                    }
                    let latest = Array(judged.suffix(window))
                    let accepted = latest.count(where: \.accepted)
                    return [
                        profile.name, binding.modelID, String(capability),
                        String(accepted), String(latest.count - accepted),
                        advice(capability: capability, verdicts: latest)
                    ]
                }
        }
        var sections = ["## Binding capability"]
        if rows.isEmpty {
            sections.append("No model binding has a capability to evaluate.")
        } else {
            let header = ["Profile", "Model", "Capability", "Accepted", "Rejected", "Advice"]
            let alignment = ["---", "---", "---:", "---:", "---:", "---"]
            sections.append(([header, alignment] + rows).map(UsageStatisticsReport.tableRow).joined(separator: "\n"))
        }
        sections.append(
            "Every sub-agent the coordinator judged when closing it counts. Change a capability with zen --setup."
        )
        if !isRecordingEnabled {
            sections.append(UsageStatisticsReport.recordingOffLine)
        }
        return sections.joined(separator: "\n\n")
    }
}
