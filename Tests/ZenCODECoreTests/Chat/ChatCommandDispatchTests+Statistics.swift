//
//  ChatCommandDispatchTests+Statistics.swift
//  ZenCODE
//
//  `/stats` on the shared dispatcher: each test scopes its own recorder and runs in the harness's throwaway support
//  directory; the ones that depend on the day use a fixed `now` and calendar.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

extension ChatCommandDispatchTests {
    private static let statsCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Rome") ?? .gmt
        return calendar
    }()

    /// `[month, day, hour, minute, second]` of 2026 in the fixed calendar; missing trailing parts are 0.
    private static func statsDate(_ parts: [Int]) -> Date {
        let p = parts + [0, 0, 0, 0, 0]
        let components = DateComponents(year: 2026, month: p[0], day: p[1], hour: p[2], minute: p[3], second: p[4])
        return statsCalendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    private static func statsRecorder(_ directory: URL) -> UsageStatisticsRecorder {
        UsageStatisticsRecorder(directory: { directory }, calendar: statsCalendar, isEnabled: true)
    }

    /// One OpenAI `gpt-test` request that finished at `finishedAt`.
    private static func statsRecord(_ recorder: UsageStatisticsRecorder, at finishedAt: Date) {
        let usage = RemoteGenerationUsage(promptTokens: 1_200, completionTokens: 300, totalTokens: 1_500, cachedPromptTokens: 200)
        let stats = RemoteGenerationStats(
            usage: usage, requestStartedAt: finishedAt.addingTimeInterval(-2), firstDeltaAt: finishedAt.addingTimeInterval(-1.5),
            finishedAt: finishedAt, generatedCharacterCount: 40
        )
        recorder.record(providerID: "openai", providerName: "OpenAI", modelID: "gpt-test", stats: stats)
    }

    /// A delta of Anthropic's `claude-test` on a day long before any period but `all`.
    private static func statsStored(model: String = "claude-test") -> [UsageStatisticsKey: UsageStatisticsEntry] {
        [UsageStatisticsKey(day: "2020-01-02", providerID: "anthropic", modelID: model):
            UsageStatisticsEntry(providerName: "Anthropic", totals: UsageStatisticsTotals(requests: 2, inputTokens: 10, outputTokens: 20))]
    }

    /// Runs `line` with `recorder` as the process recorder: through the dispatcher on the clock, or, with `now`,
    /// as `/stats` at that instant in the fixed calendar.
    @ChatSessionActor
    private static func statsRun(
        _ line: String, at now: [Int]? = nil, on harness: ChatManagementHarness, recorder: UsageStatisticsRecorder
    ) async -> UsageStatisticsReport? {
        let outcome = await UsageStatisticsRecorder.$current.withValue(recorder) { () async -> ChatCommandOutcome in
            guard let now else {
                return await harness.controller.handleCommandLine(line, context: [])
            }
            return await harness.controller.runStatsCommand(line: line, now: statsDate(now), calendar: statsCalendar)
        }
        guard outcome.notices.count == 1, case let .usageStatistics(report) = outcome.notices[0] else {
            return nil
        }
        return report
    }

    @Test
    func statsWithoutArgumentsReportsTheLastSevenDaysFromTheFlushedRecorder() async throws {
        try await withChatHarness { harness in
            let directory = UsageStatisticsStore.defaultDirectoryURL()
            #expect(directory.standardizedFileURL.path.hasPrefix(harness.support.standardizedFileURL.path))
            // The default calendar, as in production, and a request that finished a moment ago.
            let recorder = UsageStatisticsRecorder(directory: { directory }, isEnabled: true)
            Self.statsRecord(recorder, at: Date())

            let report = try #require(await Self.statsRun("/stats", on: harness, recorder: recorder))

            #expect(report.period == .week)
            #expect(report.isRecordingEnabled)
            #expect(report.rows.map(\.key.modelID) == ["gpt-test"])
            #expect(recorder.pendingSnapshot().isEmpty)
            #expect(try UsageStatisticsStore(directory: directory).monthFiles().count == 1)
        }
    }

    @Test(arguments: [
        ("/stats today", UsageStatisticsPeriod.today), ("/stats WEEK", .week), ("/stats Month", .month), ("  /stats   all  ", .all),
    ])
    func statsReadsThePeriodWithoutRegardToCase(line: String, period: UsageStatisticsPeriod) async throws {
        try await withChatHarness { harness in
            let recorder = Self.statsRecorder(UsageStatisticsStore.defaultDirectoryURL())
            #expect(await Self.statsRun(line, on: harness, recorder: recorder)?.period == period)
        }
    }

    @Test(arguments: ["/stats foo", "/stats week extra", "/stats -1", "/stats todays"])
    func statsRefusesAnArgumentThatIsNotAPeriod(line: String) async throws {
        try await withChatHarness { harness in
            let recorder = Self.statsRecorder(UsageStatisticsStore.defaultDirectoryURL())
            let outcome = await UsageStatisticsRecorder.$current.withValue(recorder) {
                await harness.controller.handleCommandLine(line, context: [])
            }
            #expect(outcome == ChatCommandOutcome(notices: [.unknownCommand(line: line)]))
            #expect(!FileManager.default.fileExists(atPath: UsageStatisticsStore.defaultDirectoryURL().path))
        }
    }

    @Test
    func statsIsASharedCommandAvailableWhileAPromptIsGenerating() async throws {
        let descriptor = try #require(ChatCommandRegistry.sharedDescriptors.first { $0.command == "/stats" })
        #expect(descriptor.scope == .shared)
        #expect(descriptor.availableDuringGeneration)
        for line in ["/stats", "/stats week", "  /stats all", "/stats foo"] {
            #expect(Self.registry.isAvailableDuringGeneration(line), "\(line)")
            #expect(TerminalChat.isAvailableDuringGeneration(for: line), "\(line)")
        }
        try await withChatHarness { harness in
            #expect(harness.controller.commandRegistry.isAvailableDuringGeneration("/stats today"))
        }
    }

    @Test
    func statsIsInTheHelpTheTerminalCompletesItsPeriodsAndItsNoticeIsMarkdown() async throws {
        try await withChatHarness { harness in
            let outcome = await harness.controller.handleCommandLine("/help", context: [])
            guard case let .help(commandHelp)? = outcome.notices.first else {
                Issue.record("expected the help notice, got \(outcome.notices)")
                return
            }
            #expect(commandHelp.contains { $0.hasPrefix("/stats [today|week|month|all] shows requests, tokens, and response times") })
        }
        #expect(TerminalPromptCompletionCatalog.argumentSuggestions(for: "/stats").map(\.command) == ["today", "week", "month", "all"])
        let report = UsageStatisticsReport(period: .month, rows: [], isRecordingEnabled: true)
        #expect(ChatSessionNotice.usageStatistics(report).channel == .markdown)
        #expect(ChatSessionNoticeText.text(for: .usageStatistics(report)) == report.markdown)
    }

    @Test
    func statsReportsAStoreThatCannotBeRead() async throws {
        try await withChatHarness { harness in
            // The directory of the recorder is a file: listing it fails.
            let unreadable = harness.support.appendingPathComponent("not-a-directory")
            try Data("x".utf8).write(to: unreadable)

            let outcome = await UsageStatisticsRecorder.$current.withValue(Self.statsRecorder(unreadable)) {
                await harness.controller.handleCommandLine("/stats", context: [])
            }

            guard outcome.notices.count == 1, case let .operationFailed(description) = outcome.notices[0] else {
                Issue.record("expected operationFailed, got \(outcome.notices)")
                return
            }
            #expect(!description.isEmpty)
            #expect(outcome.notices[0].channel == .failure)
        }
    }

    @Test
    func statsReadsTheDirectoryOfTheRecorderAtTheFixedNow() async throws {
        try await withChatHarness { harness in
            let recorderDirectory = harness.support.appendingPathComponent("elsewhere", isDirectory: true)
            let defaultDirectory = UsageStatisticsStore.defaultDirectoryURL()
            try UsageStatisticsStore(directory: recorderDirectory).append(Self.statsStored(model: "in-the-recorder-directory"))
            try UsageStatisticsStore(directory: defaultDirectory).append(Self.statsStored(model: "in-the-default-directory"))
            let recorder = Self.statsRecorder(recorderDirectory)
            Self.statsRecord(recorder, at: Self.statsDate([3, 31, 23, 59, 59]))

            let report = try #require(await Self.statsRun("/stats all", at: [3, 31, 23, 59, 59], on: harness, recorder: recorder))

            #expect(report.rows.map(\.key.modelID) == ["gpt-test", "in-the-recorder-directory"])
            #expect(recorder.pendingSnapshot().isEmpty)
            #expect(try UsageStatisticsStore(directory: defaultDirectory).load().keys.map(\.modelID) == ["in-the-default-directory"])
        }
    }

    @Test
    func statsAddsWhatCouldNotBeWrittenAndShowsTheReportWhileTheCollectionIsOff() async throws {
        try await withChatHarness { harness in
            // The parent of the directory is a file: the write fails and the request stays pending.
            let blocker = harness.support.appendingPathComponent("blocker")
            try Data("x".utf8).write(to: blocker)
            let recorder = Self.statsRecorder(blocker.appendingPathComponent("usage", isDirectory: true))
            Self.statsRecord(recorder, at: Self.statsDate([3, 31, 23, 59, 59]))
            recorder.setEnabled(false)

            let report = try #require(await Self.statsRun("/stats today", at: [3, 31, 23, 59, 59], on: harness, recorder: recorder))

            #expect(!report.isRecordingEnabled)
            #expect(report.rows.map(\.key.modelID) == ["gpt-test"])
            #expect(!recorder.pendingSnapshot().isEmpty)
        }
    }

    @Test(arguments: [
        ([3, 31, 23, 59, 30], ["2026-03-31"], ["2026-03-31", "2026-03-25"], ["2026-03-31", "2026-03-25", "2026-03-24"]),
        ([4, 1, 0, 0, 10], ["2026-04-01"], ["2026-04-01", "2026-03-31"], ["2026-04-01"]),
    ])
    func statsIsStableAcrossMidnightAndTheEndOfAMonth(now: [Int], today: [String], week: [String], month: [String]) async throws {
        try await withChatHarness { harness in
            let directory = UsageStatisticsStore.defaultDirectoryURL()
            try UsageStatisticsStore(directory: directory).append(Self.statsStored())
            let recorder = Self.statsRecorder(directory)
            for finished in [[2, 28, 12], [3, 24, 12], [3, 25, 12], [3, 31, 23, 59, 59], [4, 1, 0, 0, 5]] {
                Self.statsRecord(recorder, at: Self.statsDate(finished))
            }
            let all = ["2026-04-01", "2026-03-31", "2026-03-25", "2026-03-24", "2026-02-28", "2020-01-02"]

            for (line, days) in [("/stats today", today), ("/stats week", week), ("/stats month", month), ("/stats all", all)] {
                let report = await Self.statsRun(line, at: now, on: harness, recorder: recorder)

                #expect(report?.rows.map(\.key.day) == days, "\(line)")
            }
        }
    }
}
