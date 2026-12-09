//
//  UsageStatisticsReportTests.swift
//  ZenCODE
//

import Foundation
import Testing
import ZenCODERuntime

/// Every test fixes the calendar (an explicit time zone) and `now`: none reads the clock or the real time zone.
@Suite
struct UsageStatisticsReportTests {
    typealias Rows = [UsageStatisticsKey: UsageStatisticsEntry]

    private static func calendar(_ identifier: String = "Europe/Rome") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: identifier) ?? .gmt
        return calendar
    }

    /// The instant `[year, month, day, hour, minute]` in `calendar`.
    private static func date(_ p: [Int], in calendar: Calendar = calendar()) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: p[3], minute: p[4])))
    }

    private static func totals(
        requests: Int = 1, input: Int = 100, cached: Int = 0, output: Int = 50, seconds: Double = 2, generation: Double = 1
    ) -> UsageStatisticsTotals {
        UsageStatisticsTotals(
            requests: requests, inputTokens: input, cachedInputTokens: cached, outputTokens: output,
            requestSeconds: seconds, firstTokenSeconds: 0.5, generationSeconds: generation
        )
    }

    /// One stored or pending row; the provider id is the lowercased name unless given.
    private static func row(
        _ day: String, _ name: String = "OpenAI", _ model: String = "gpt-5", _ totals: UsageStatisticsTotals = totals(), id: String? = nil
    ) -> Rows {
        [UsageStatisticsKey(day: day, providerID: id ?? name.lowercased(), modelID: model): UsageStatisticsEntry(providerName: name, totals: totals)]
    }

    private static func rows(_ parts: [Rows]) -> Rows {
        parts.reduce(into: [:]) { $0.merge($1) { $1 } }
    }

    private static func report(
        _ period: UsageStatisticsPeriod = .all, now: Date = Date(timeIntervalSince1970: 1_773_576_000),
        stored: Rows = [:], pending: Rows = [:], isRecordingEnabled: Bool = true
    ) -> UsageStatisticsReport {
        .make(period: period, now: now, calendar: calendar(), stored: stored, pending: pending, isRecordingEnabled: isRecordingEnabled)
    }

    @Test(arguments: [
        (UsageStatisticsPeriod.today, [2026, 3, 15, 23, 59], "2026-03-15", "2026-03-15"),
        (.week, [2026, 3, 15, 0, 30], "2026-03-09", "2026-03-15"),
        (.week, [2026, 3, 3, 12, 0], "2026-02-25", "2026-03-03"),
        (.week, [2026, 1, 2, 12, 0], "2025-12-27", "2026-01-02"),
        (.week, [2026, 3, 30, 0, 30], "2026-03-24", "2026-03-30"),
        (.month, [2026, 3, 1, 0, 30], "2026-03-01", "2026-03-31"),
        (.month, [2026, 2, 28, 23, 59], "2026-02-01", "2026-02-28"),
        (.month, [2028, 2, 10, 12, 0], "2028-02-01", "2028-02-29"),
        (.month, [2026, 12, 31, 23, 59], "2026-12-01", "2026-12-31"),
    ])
    func periodsCoverTheirDays(period: UsageStatisticsPeriod, now: [Int], first: String, last: String) throws {
        #expect(period.dayRange(now: try Self.date(now), calendar: Self.calendar()) == first...last)
    }

    @Test
    func theDayFollowsTheCalendarTimeZone() throws {
        let instant = try Self.date([2026, 3, 31, 23, 30], in: Self.calendar("UTC"))
        for (zone, day) in [("UTC", "2026-03-31"), ("Pacific/Auckland", "2026-04-01"), ("Pacific/Honolulu", "2026-03-31")] {
            #expect(UsageStatisticsDay.string(of: instant, calendar: Self.calendar(zone)) == day)
            #expect(UsageStatisticsPeriod.today.dayRange(now: instant, calendar: Self.calendar(zone)) == day...day)
        }
        #expect(UsageStatisticsDay.month(of: instant, calendar: Self.calendar("Pacific/Auckland")) == "2026-04")
        #expect(UsageStatisticsDay.string(year: 5, month: 1, day: 2) == "0005-01-02")
    }

    @Test
    func eachPeriodKeepsOnlyItsDaysOfTheStoredAndThePendingRows() throws {
        let now = try Self.date([2026, 3, 15, 12, 0])
        let stored = Self.rows(["2019-01-01", "2026-02-28", "2026-03-01", "2026-03-08", "2026-03-09", "2026-03-15", "2026-03-16"].map { Self.row($0) })
        func days(_ period: UsageStatisticsPeriod) -> [String] {
            Self.report(period, now: now, stored: stored).rows.map(\.key.day)
        }
        #expect(days(.today) == ["2026-03-15"])
        #expect(days(.week) == ["2026-03-15", "2026-03-09"])
        #expect(days(.month) == ["2026-03-16", "2026-03-15", "2026-03-09", "2026-03-08", "2026-03-01"])
        #expect(days(.all).count == 7)
        #expect(UsageStatisticsPeriod.all.dayRange(now: now, calendar: Self.calendar()) == nil)
        #expect(Self.report(.today, now: now, pending: Self.row("2026-03-14")).rows.isEmpty)
    }

    @Test
    func storedAndPendingAreSummedPerKeyAndThePendingNameWins() {
        let stored = Self.rows([
            Self.row("2026-03-15", "Old name", "gpt-5", Self.totals(requests: 2, input: 100, cached: 10, output: 40, seconds: 3, generation: 2), id: "openai"),
            Self.row("2026-03-14", "Stored only", "gpt-5", id: "openai"),
        ])
        let pending = Self.rows([
            Self.row("2026-03-15", "New name", " gpt-5\n", Self.totals(requests: 1, input: 50, cached: 5, output: 10, seconds: 1.5, generation: 1), id: "openai"),
            Self.row("2026-03-15", "Anthropic", "claude"),
        ])

        let report = Self.report(stored: stored, pending: pending)

        #expect(report.rows.map { [$0.key.day, $0.providerName, $0.key.modelID] } == [
            ["2026-03-15", "Anthropic", "claude"], ["2026-03-15", "New name", "gpt-5"], ["2026-03-14", "Stored only", "gpt-5"],
        ])
        #expect(report.rows[1].totals == UsageStatisticsTotals(
            requests: 3, inputTokens: 150, cachedInputTokens: 15, outputTokens: 50, requestSeconds: 4.5, firstTokenSeconds: 1, generationSeconds: 3
        ))
    }

    @Test
    func rowsAreSortedByDayDescendingThenProviderThenModel() {
        let stored = Self.rows([
            Self.row("2026-03-14", "OpenAI", "gpt-5"), Self.row("2026-03-15", "openai", "gpt-5"), Self.row("2026-03-15", "Anthropic", "sonnet"),
            Self.row("2026-03-15", "Anthropic", "haiku"), Self.row("2026-03-15", "Zed", "alpha"), Self.row("2026-03-13", "Anthropic", "haiku"),
        ])
        #expect(Self.report(stored: stored).rows.map { [$0.key.day, $0.providerName, $0.key.modelID] } == [
            ["2026-03-15", "Anthropic", "haiku"], ["2026-03-15", "Anthropic", "sonnet"], ["2026-03-15", "openai", "gpt-5"],
            ["2026-03-15", "Zed", "alpha"], ["2026-03-14", "OpenAI", "gpt-5"], ["2026-03-13", "Anthropic", "haiku"],
        ])
    }

    @Test
    func theDetailTableFormatsCountsTimesAndMissingValuesAndHasNoTotalsForOneDay() {
        let day = "2026-03-15"
        let stored = Self.rows([
            Self.row(day, " ", "", id: "custom"),
            Self.row(day, "A|x", "a|b", Self.totals(requests: 4, input: 1_234_567, cached: 1_000, output: 12, seconds: 0.42, generation: 0.3)),
            Self.row(day, "B", "no-generation", Self.totals(output: 80, generation: 0)),
            Self.row(day, "C", "no-requests", Self.totals(requests: 0, seconds: 3)),
            Self.row(day, "D", "slow", Self.totals(requests: 2, input: 999, output: 3_000, seconds: 125.4, generation: 30)),
        ])

        #expect(Self.report(stored: stored).markdown == """
        ## Usage statistics (all time)

        | Date | Provider | Model | Requests | Input | Cached | Output | Time | Avg/request | Output tok/s |
        | --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
        | 2026-03-15 | custom | - | 1 | 100 | 0 | 50 | 2.00s | 2.00s | 50.0 |
        | 2026-03-15 | A\\|x | a\\|b | 4 | 1,234,567 | 1,000 | 12 | 420ms | 105ms | 40.0 |
        | 2026-03-15 | B | no-generation | 1 | 100 | 0 | 80 | 2.00s | 2.00s | n/a |
        | 2026-03-15 | C | no-requests | 0 | 100 | 0 | 50 | 3.00s | n/a | 50.0 |
        | 2026-03-15 | D | slow | 2 | 999 | 0 | 3,000 | \(StatusMetricsFormatting.durationText(125)) | \(StatusMetricsFormatting.durationText(63)) | 100.0 |
        """)
    }

    @Test
    func theTotalsSumTheDaysPerProviderAndModelWithSpeedOnlyFromRowsThatHaveGenerationTime() {
        let stored = Self.rows([
            Self.row("2026-03-15", "Open AI", "gpt-5", Self.totals(requests: 2, input: 1_000, cached: 100, output: 200, seconds: 4, generation: 2), id: "openai"),
            Self.row("2026-03-14", "OpenAI", "gpt-5", Self.totals(requests: 3, input: 2_000, cached: 300, output: 400, seconds: 6, generation: 4), id: "openai"),
            Self.row("2026-03-13", "OpenAI", "gpt-5", Self.totals(output: 999, generation: 0), id: "openai"),
            Self.row("2026-03-14", "OpenAI", "gpt-5-mini", Self.totals(input: 10, output: 5, seconds: 1, generation: 0), id: "openai"),
            Self.row("2026-03-14", "Anthropic", "claude", Self.totals(input: 7, output: 9, generation: 3)),
        ])

        let tail = Self.report(stored: stored).markdown.components(separatedBy: "\n\n### Totals\n\n").last

        // The renamed provider is one line named after its newest row; the 999 tokens without generation time stay out of the speed.
        #expect(tail == """
        | Provider | Model | Requests | Input | Cached | Output | Time | Avg/request | Output tok/s |
        | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
        | Anthropic | claude | 1 | 7 | 0 | 9 | 2.00s | 2.00s | 3.0 |
        | Open AI | gpt-5 | 6 | 3,100 | 400 | 1,599 | 12.00s | 2.00s | 100.0 |
        | OpenAI | gpt-5-mini | 1 | 10 | 0 | 5 | 1.00s | 1.00s | n/a |
        """)
    }

    @Test(arguments: [(UsageStatisticsPeriod.today, "today"), (.week, "the last 7 days"), (.month, "this month"), (.all, "all time")])
    func withoutRowsTheReportSaysSoForThePeriod(period: UsageStatisticsPeriod, label: String) {
        #expect(Self.report(period).markdown == "No usage statistics recorded for \(label).")
    }

    @Test
    func theCollectionOffHintEndsTheReportWhetherItHasRowsOrNot() {
        let hint = "Usage statistics recording is off. Enable it with zen --setup › Usage statistics."
        let stored = Self.row("2026-03-15")
        #expect(Self.report(stored: stored, isRecordingEnabled: false).markdown.hasSuffix("\n\n" + hint))
        #expect(Self.report(stored: stored, isRecordingEnabled: false).markdown.contains("| 2026-03-15 | OpenAI | gpt-5 |"))
        #expect(!Self.report(stored: stored).markdown.contains("recording is off"))
        #expect(Self.report(.month, isRecordingEnabled: false).markdown == "No usage statistics recorded for this month.\n\n" + hint)
    }
}
