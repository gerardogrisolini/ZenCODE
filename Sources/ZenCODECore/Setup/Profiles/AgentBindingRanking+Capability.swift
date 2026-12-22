//
//  AgentBindingRanking+Capability.swift
//  ZenCODE
//

import Foundation
import ToolCore
import ZenCODERuntime

extension AgentBindingRanking {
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
    struct CapabilityScale {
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
    struct Variants {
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
    static func variants(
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

    static func ranked(_ variants: Variants, by row: Row, capability: Int) -> RankedModel {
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
}
