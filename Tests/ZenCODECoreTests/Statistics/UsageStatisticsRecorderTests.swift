//
//  UsageStatisticsRecorderTests.swift
//  ZenCODE
//

import Foundation
import Testing
@testable import ZenCODERuntime

/// Every test builds its own recorder on a UUID-named directory: never `.shared`, never the real support directory.
@Suite
struct UsageStatisticsRecorderTests {
    /// 2026-03-09 12:00:00 UTC.
    private static let noon = Date(timeIntervalSince1970: 1_773_057_600)
    private static let key = UsageStatisticsKey(day: "2026-03-09", providerID: "openai", modelID: "gpt-test")
    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    private struct Fixture {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-usage-recorder-\(UUID().uuidString)", isDirectory: true)
        let recorder: UsageStatisticsRecorder
        var store: UsageStatisticsStore { UsageStatisticsStore(directory: directory) }

        init(calendar: Calendar = UsageStatisticsRecorderTests.utc, isEnabled: Bool = true) {
            let directory = self.directory
            recorder = UsageStatisticsRecorder(directory: { directory }, calendar: calendar, isEnabled: isEnabled)
        }

        func remove() {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// The request of `stats()`, `n` times: what `n` calls of `record()` add up to.
    private static func totals(_ n: Int = 1) -> UsageStatisticsTotals {
        let d = Double(n)
        return UsageStatisticsTotals(
            requests: n, inputTokens: 100 * n, cachedInputTokens: 40 * n, outputTokens: 25 * n,
            requestSeconds: 0.5 * d, firstTokenSeconds: 0.25 * d, generationSeconds: 0.25 * d
        )
    }

    private static func entry(_ n: Int, name: String = "OpenAI") -> UsageStatisticsEntry {
        UsageStatisticsEntry(providerName: name, totals: totals(n))
    }

    private static let defaultUsage = RemoteGenerationUsage(promptTokens: 100, completionTokens: 25, totalTokens: 125, cachedPromptTokens: 40)

    fileprivate static func stats(
        usage: RemoteGenerationUsage? = defaultUsage, startedAt: Date = noon, firstDeltaAfter: TimeInterval? = 0.25, duration: TimeInterval = 0.5
    ) -> RemoteGenerationStats {
        RemoteGenerationStats(
            usage: usage, requestStartedAt: startedAt, firstDeltaAt: firstDeltaAfter.map { startedAt.addingTimeInterval($0) },
            finishedAt: startedAt.addingTimeInterval(duration), generatedCharacterCount: 10
        )
    }

    private static let totalsCases: [(RemoteGenerationUsage?, TimeInterval?, TimeInterval, UsageStatisticsTotals)] = [
        // No usage: the request and its times count, with no tokens.
        (nil, 0.5, 2, UsageStatisticsTotals(requests: 1, requestSeconds: 2, firstTokenSeconds: 0.5, generationSeconds: 1.5)),
        // Input is processed plus cached prompt tokens, with no first delta the whole request is generation.
        (RemoteGenerationUsage(promptTokens: nil, completionTokens: nil, totalTokens: nil, processedPromptTokens: 30, cachedPromptTokens: 70),
         nil, 1, UsageStatisticsTotals(requests: 1, inputTokens: 100, cachedInputTokens: 70, requestSeconds: 1, generationSeconds: 1)),
        // A negative cached count is clamped before it joins the input.
        (RemoteGenerationUsage(promptTokens: nil, completionTokens: nil, totalTokens: nil, processedPromptTokens: 30, cachedPromptTokens: -50),
         nil, 1, UsageStatisticsTotals(requests: 1, inputTokens: 30, requestSeconds: 1, generationSeconds: 1)),
        // A finish before the start counts no negative time.
        (defaultUsage, nil, -5, UsageStatisticsTotals(requests: 1, inputTokens: 100, cachedInputTokens: 40, outputTokens: 25)),
    ]

    @Test
    func aDisabledRecorderAccumulatesNothingUntilEnabledAndKeepsWhatItHasWhenDisabled() async throws {
        let fx = Fixture(isEnabled: false); defer { fx.remove() }
        #expect(!UsageStatisticsRecorder(directory: { fx.directory }).isEnabled)

        fx.recorder.record()
        await fx.recorder.flush()
        #expect(fx.recorder.pendingSnapshot().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fx.directory.path))

        fx.recorder.setEnabled(true)
        fx.recorder.record()
        fx.recorder.setEnabled(false)
        fx.recorder.record()
        #expect(fx.recorder.pendingSnapshot() == [Self.key: Self.entry(1)])
        await fx.recorder.flush()
        #expect(try fx.store.load() == [Self.key: Self.totals(1)])
    }

    @Test
    func recordOnlyUpdatesMemoryAndFlushWritesOneSummedLineAndClearsThePending() async throws {
        let fx = Fixture(); defer { fx.remove() }

        UsageStatisticsRecorder.$current.withValue(fx.recorder) { UsageStatisticsRecorder.current.record() }
        fx.recorder.record()
        #expect(!FileManager.default.fileExists(atPath: fx.directory.path))
        #expect(fx.recorder.pendingSnapshot() == [Self.key: Self.entry(2)])

        await fx.recorder.flush()
        #expect(fx.recorder.pendingSnapshot().isEmpty)
        #expect(try fx.store.load() == [Self.key: Self.totals(2)])
        let files = try fx.store.monthFiles()
        #expect(files.map(\.month) == ["2026-03"])
        #expect(try String(contentsOf: files[0].url, encoding: .utf8).split(separator: "\n").count == 1)
        #expect(fx.recorder.store().directory == fx.directory)
    }

    @Test(arguments: UsageStatisticsRecorderTests.totalsCases)
    func theTotalsOfARequest(usage: RemoteGenerationUsage?, firstDelta: TimeInterval?, duration: TimeInterval, expected: UsageStatisticsTotals) {
        let fx = Fixture()
        fx.recorder.record(stats: Self.stats(usage: usage, firstDeltaAfter: firstDelta, duration: duration))
        #expect(fx.recorder.pendingSnapshot()[Self.key]?.totals == expected)
    }

    @Test(arguments: [("Pacific/Auckland", "2026-03-10"), ("Pacific/Honolulu", "2026-03-09"), ("UTC", "2026-03-09")])
    func theDayFollowsTheCalendarTimeZone(identifier: String, day: String) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: identifier) ?? .gmt
        let fx = Fixture(calendar: calendar)
        // The request finishes at 23:30 UTC.
        fx.recorder.record(stats: Self.stats(startedAt: Self.noon.addingTimeInterval(11.5 * 3_600 - 1), duration: 1))
        #expect(fx.recorder.pendingSnapshot().keys.map(\.day) == [day])
    }

    @Test
    func theNewestProviderNameWinsAndTheModelIDIsTrimmed() async throws {
        let fx = Fixture(); defer { fx.remove() }
        for (name, model) in [("Open AI", "gpt-test"), ("OpenAI", "  gpt-test\n"), ("OpenAI (renamed)", "\tgpt-test ")] {
            fx.recorder.record(name, model: model)
        }
        await fx.recorder.flush()
        #expect(try fx.store.loadEntries() == [Self.key: Self.entry(3, name: "OpenAI (renamed)")])
    }

    @Test
    func concurrentRecordsAndFlushesGiveExactTotals() async throws {
        let fx = Fixture(); defer { fx.remove() }
        let count = 200

        await withTaskGroup(of: Void.self) { group in
            for index in 0..<count {
                group.addTask {
                    fx.recorder.record()
                    if index.isMultiple(of: 10) {
                        fx.recorder.scheduleFlush()
                    }
                }
            }
            await group.waitForAll()
        }
        await fx.recorder.flush()

        #expect(fx.recorder.pendingSnapshot().isEmpty)
        #expect(try fx.store.load() == [Self.key: Self.totals(count)])
    }

    @Test
    func aFailedAppendPutsBackOnlyTheUnwrittenGroupsWithoutCountingTwice() async throws {
        let fx = Fixture(); defer { fx.remove() }
        // A directory where the April file should be: March is written first, April cannot be.
        let blocked = fx.directory.appendingPathComponent(UsageStatisticsStore.fileName(month: "2026-04"), isDirectory: true)
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        let april = Self.noon.addingTimeInterval(31 * 86_400)
        let aprilKey = UsageStatisticsKey(day: "2026-04-09", providerID: "openai", modelID: "gpt-test")
        fx.recorder.record()
        fx.recorder.record("Old name", stats: Self.stats(startedAt: april))

        await fx.recorder.flush()

        #expect(fx.recorder.pendingSnapshot() == [aprilKey: Self.entry(1, name: "Old name")])
        #expect(try fx.store.load() == [Self.key: Self.totals(1)])

        fx.recorder.record("New name", stats: Self.stats(startedAt: april))
        try FileManager.default.removeItem(at: blocked)
        await fx.recorder.flush()

        #expect(fx.recorder.pendingSnapshot().isEmpty)
        #expect(try fx.store.loadEntries() == [Self.key: Self.entry(1), aprilKey: Self.entry(2, name: "New name")])
    }

    @Test
    func theDirectoryIsResolvedInTheCallersTaskLocalContext() async throws {
        let support = Fixture(); defer { support.remove() }
        let recorder = UsageStatisticsRecorder(directory: { UsageStatisticsStore.defaultDirectoryURL() }, calendar: Self.utc, isEnabled: true)
        let expected = support.directory.standardizedFileURL.appendingPathComponent("usage", isDirectory: true)
        recorder.record()

        // The write runs in a detached task, which does not inherit the scoped directory: it is resolved before.
        AppStorageDirectory.withSupportDirectoryURL(support.directory) {
            #expect(recorder.store().directory == expected)
            recorder.scheduleFlush()
        }
        await recorder.flush()

        #expect(recorder.pendingSnapshot().isEmpty)
        #expect(try UsageStatisticsStore(directory: expected).load() == [Self.key: Self.totals(1)])
    }

    @Test
    func theWriteFailureMessageHasTheDirectoryAndTheErrorAndNothingElse() {
        let error = UsageStatisticsStore.AppendError(unwritten: [Self.key: Self.entry(7)], partiallyWrittenMonths: ["2026-04"], underlying: POSIXError(.EACCES))
        let message = UsageStatisticsRecorder.writeFailureMessage(directory: URL(fileURLWithPath: "/tmp/zencode-usage-test"), error: error)
        #expect(["/tmp/zencode-usage-test", POSIXError(.EACCES).localizedDescription, "1 group(s) kept", "1 month(s) dropped"].allSatisfy(message.contains))
        #expect(["openai", "OpenAI", "gpt-test", "2026-03-09", "700"].allSatisfy { !message.contains($0) })
    }
}

private extension UsageStatisticsRecorder {
    /// One request of `UsageStatisticsRecorderTests.stats()` on OpenAI's `gpt-test`.
    func record(_ providerName: String = "OpenAI", model: String = "gpt-test", stats: RemoteGenerationStats = UsageStatisticsRecorderTests.stats()) {
        record(providerID: "openai", providerName: providerName, modelID: model, stats: stats)
    }
}
