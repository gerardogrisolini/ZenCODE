//
//  UsageStatisticsReport.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation

/// The window of days `/stats` reports on.
public enum UsageStatisticsPeriod: String, CaseIterable, Sendable {
    case today
    /// The current day and the six before it.
    case week
    /// The current calendar month.
    case month
    case all

    /// The period as a phrase for a sentence or a title: `the last 7 days`, `all time`…
    public var label: String {
        switch self {
        case .today: "today"
        case .week: "the last 7 days"
        case .month: "this month"
        case .all: "all time"
        }
    }

    /// The `yyyy-MM-dd` days, both bounds included, to hand to ``UsageStatisticsStore/load(days:)``;
    /// `nil` for ``all``. The production calendar is ``UsageStatisticsRecorder/dayCalendar``.
    public func dayRange(now: Date, calendar: Calendar) -> ClosedRange<String>? {
        let today = UsageStatisticsDay.string(of: now, calendar: calendar)
        switch self {
        case .today:
            return today...today
        case .week:
            let first = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now))
            return (first.map { UsageStatisticsDay.string(of: $0, calendar: calendar) } ?? today)...today
        case .month:
            let month = UsageStatisticsDay.month(of: now, calendar: calendar)
            let lastDay = calendar.range(of: .day, in: .month, for: now)?.count ?? 31
            return "\(month)-01"..."\(month)-\(lastDay)"
        case .all:
            return nil
        }
    }
}

/// The usage statistics of one period: one row per day, provider id and model, newest day first,
/// and the Markdown `/stats` shows.
public struct UsageStatisticsReport: Sendable, Equatable {
    /// The totals of one ``UsageStatisticsKey`` with the display name of its provider.
    public struct Row: Sendable, Equatable {
        public let key: UsageStatisticsKey
        public let providerName: String
        public let totals: UsageStatisticsTotals

        public init(key: UsageStatisticsKey, providerName: String, totals: UsageStatisticsTotals) {
            self.key = key
            self.providerName = providerName
            self.totals = totals
        }
    }

    public let period: UsageStatisticsPeriod
    /// By day (newest first), then provider name, then model.
    public let rows: [Row]
    /// Only adds a closing hint to the Markdown: a report shows what is stored either way.
    public let isRecordingEnabled: Bool

    public init(period: UsageStatisticsPeriod, rows: [Row], isRecordingEnabled: Bool) {
        self.period = period
        self.rows = rows
        self.isRecordingEnabled = isRecordingEnabled
    }

    /// Sums `stored` and `pending` per key, keeps the keys whose day is in `period` (judged from
    /// `now` in `calendar`), and sorts them. The pending provider name wins over the stored one.
    public static func make(
        period: UsageStatisticsPeriod,
        now: Date,
        calendar: Calendar,
        stored: [UsageStatisticsKey: UsageStatisticsEntry],
        pending: [UsageStatisticsKey: UsageStatisticsEntry],
        isRecordingEnabled: Bool
    ) -> UsageStatisticsReport {
        var sums = stored
        for (key, entry) in pending {
            sums[key, default: UsageStatisticsEntry(providerName: entry.providerName)].add(entry)
        }
        let days = period.dayRange(now: now, calendar: calendar)
        let rows = sums
            .filter { key, _ in days?.contains(key.day) ?? true }
            .map { Row(key: $0.key, providerName: $0.value.providerName, totals: $0.value.totals) }
            .sorted { lhs, rhs in
                lhs.key.day != rhs.key.day
                    ? lhs.key.day > rhs.key.day
                    : Self.isOrderedBefore(
                        [lhs.providerName, lhs.key.modelID, lhs.key.providerID],
                        [rhs.providerName, rhs.key.modelID, rhs.key.providerID]
                    )
            }
        return UsageStatisticsReport(period: period, rows: rows, isRecordingEnabled: isRecordingEnabled)
    }

    /// Case-insensitive on every part, then exact, so the order does not depend on the locale and
    /// two different rows never compare equal.
    private static func isOrderedBefore(_ lhs: [String], _ rhs: [String]) -> Bool {
        let (lhsFolded, rhsFolded) = (lhs.map { $0.lowercased() }, rhs.map { $0.lowercased() })
        return lhsFolded != rhsFolded
            ? lhsFolded.lexicographicallyPrecedes(rhsFolded)
            : lhs.lexicographicallyPrecedes(rhs)
    }

    /// The line that closes a report while the collection is off.
    static let recordingOffLine =
        "Usage statistics recording is off. Enable it with zen --setup › Usage statistics."

    /// The report as Markdown, with no trailing newline: the table of the rows, a table of the
    /// totals per provider and model when the rows span more than one day, and the hint of a
    /// collection that is off.
    ///
    /// `Output tok/s` is the output tokens over the generation time, `n/a` without one. In the
    /// totals it only counts the rows that have a generation time, so the others do not inflate it.
    public var markdown: String {
        var sections: [String] = []
        if rows.isEmpty {
            sections.append("No usage statistics recorded for \(period.label).")
        } else {
            let detailRows = rows.map { row in
                let (key, totals) = (row.key, row.totals)
                return [key.day, Self.providerText(name: row.providerName, id: key.providerID), Self.modelText(key.modelID)]
                    + Self.metricCells(totals, rateTokens: totals.outputTokens, rateSeconds: totals.generationSeconds)
            }
            sections.append(
                "## Usage statistics (\(period.label))\n\n"
                    + Self.table(textColumns: ["Date", "Provider", "Model"], rows: detailRows)
            )
            if Set(rows.map(\.key.day)).count > 1 {
                let totalsRows = providerModelTotals().map { entry in
                    [entry.providerName, Self.modelText(entry.modelID)]
                        + Self.metricCells(entry.totals, rateTokens: entry.rateTokens, rateSeconds: entry.rateSeconds)
                }
                sections.append("### Totals\n\n" + Self.table(textColumns: ["Provider", "Model"], rows: totalsRows))
            }
        }
        if !isRecordingEnabled {
            sections.append(Self.recordingOffLine)
        }
        return sections.joined(separator: "\n\n")
    }

    /// The totals of the rows of one provider and model, over every day. `rateTokens` and
    /// `rateSeconds` cover only the rows that have a generation time: the basis of `Output tok/s`.
    private struct ProviderModelTotals {
        let providerID: String
        let providerName: String
        let modelID: String
        let totals: UsageStatisticsTotals
        let rateTokens: Int
        let rateSeconds: Double
    }

    /// Grouped by provider id and model, named after the newest row of the group (a renamed
    /// provider is one line), sorted by provider name, then model.
    private func providerModelTotals() -> [ProviderModelTotals] {
        Dictionary(grouping: rows) { [$0.key.providerID, $0.key.modelID] }.values.map { group in
            let newest = group[0]  // rows are newest day first
            var totals = UsageStatisticsTotals()
            group.forEach { totals.add($0.totals) }
            // A row without generation time has no speed of its own.
            let timed = group.map(\.totals).filter { $0.generationSeconds.isFinite && $0.generationSeconds > 0 }
            return ProviderModelTotals(
                providerID: newest.key.providerID,
                providerName: Self.providerText(name: newest.providerName, id: newest.key.providerID),
                modelID: newest.key.modelID,
                totals: totals,
                rateTokens: timed.reduce(0) { $0 + $1.outputTokens },
                rateSeconds: timed.reduce(0) { $0 + $1.generationSeconds }
            )
        }.sorted {
            Self.isOrderedBefore(
                [$0.providerName, $0.modelID, $0.providerID],
                [$1.providerName, $1.modelID, $1.providerID]
            )
        }
    }

    private static func providerText(name: String, id: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? id : name
    }

    private static func modelText(_ modelID: String) -> String {
        modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "-" : modelID
    }

    /// Requests, Input, Cached, Output, Time, Avg/request, Output tok/s (`rateTokens` over `rateSeconds`).
    private static func metricCells(
        _ totals: UsageStatisticsTotals,
        rateTokens: Int,
        rateSeconds: Double
    ) -> [String] {
        [
            countText(totals.requests),
            countText(totals.inputTokens),
            countText(totals.cachedInputTokens),
            countText(totals.outputTokens),
            durationText(totals.requestSeconds),
            totals.requests > 0 ? durationText(totals.requestSeconds / Double(totals.requests)) : "n/a",
            tokensPerSecondText(outputTokens: rateTokens, generationSeconds: rateSeconds),
        ]
    }

    /// `1,234,567`: groups of three digits, whatever the locale.
    static func countText(_ value: Int) -> String {
        let digits = Array(String(value.magnitude))
        let grouped = digits.enumerated().map { offset, digit in
            (offset > 0 && (digits.count - offset).isMultiple(of: 3) ? "," : "") + String(digit)
        }
        return (value < 0 ? "-" : "") + grouped.joined()
    }

    /// Below a minute the tool-call elapsed time (`1.25s`, `420ms`); from a minute on `h:mm:ss`.
    static func durationText(_ seconds: Double) -> String {
        let value = seconds.isFinite ? max(seconds, 0) : 0
        return value < 60
            ? ToolCallPresentation.elapsedTimeText(.seconds(value))
            : StatusMetricsFormatting.durationText(value.rounded())
    }

    /// One decimal, or `n/a` without a positive generation time.
    static func tokensPerSecondText(outputTokens: Int, generationSeconds: Double) -> String {
        guard generationSeconds.isFinite, generationSeconds > 0 else {
            return "n/a"
        }
        return StatusMetricsFormatting.throughputRateText(Double(outputTokens) / generationSeconds) ?? "n/a"
    }

    /// A pipe table whose first columns are the left-aligned `textColumns`; the metric columns
    /// that follow are right-aligned.
    private static func table(textColumns: [String], rows: [[String]]) -> String {
        let header = textColumns + ["Requests", "Input", "Cached", "Output", "Time", "Avg/request", "Output tok/s"]
        let alignment = header.indices.map { $0 < textColumns.count ? "---" : "---:" }
        return ([header, alignment] + rows).map(tableRow).joined(separator: "\n")
    }

    /// A row on one line, with the pipes of its cells escaped so they do not split them.
    private static func tableRow(_ cells: [String]) -> String {
        "| " + cells.map {
            $0.replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "|", with: "\\|")
        }.joined(separator: " | ") + " |"
    }
}
