//
//  UsageStatisticsStoreTests.swift
//  ZenCODE
//

import Foundation
import Testing
import ZenCODERuntime

@Suite
struct UsageStatisticsStoreTests {
    /// A store directory named by a UUID; each test removes it with `defer`.
    private struct Dir {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-usage-store-\(UUID().uuidString)", isDirectory: true)
        var store: UsageStatisticsStore { UsageStatisticsStore(directory: url) }

        func file(_ month: String = "2026-03") -> URL {
            url.appendingPathComponent(UsageStatisticsStore.fileName(month: month))
        }

        func lines(_ month: String = "2026-03") throws -> [String] {
            try String(contentsOf: file(month), encoding: .utf8).split(separator: "\n").map(String.init)
        }

        /// Appends hand-written text to a month file, creating the directory.
        func write(_ text: String, month: String = "2026-03") throws {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let existing = (try? Data(contentsOf: file(month))) ?? Data()
            try (existing + Data(text.utf8)).write(to: file(month))
        }

        func remove() {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private static func key(_ day: String, provider: String = "openai", model: String = "gpt-test") -> UsageStatisticsKey {
        UsageStatisticsKey(day: day, providerID: provider, modelID: model)
    }

    /// Every field scaled by `n`, so `totals(1) + totals(2) == totals(3)`; `raw()` is `totals(1)`.
    private static func totals(_ n: Int = 1) -> UsageStatisticsTotals {
        let d = Double(n)
        return UsageStatisticsTotals(
            requests: n, inputTokens: 100 * n, cachedInputTokens: 40 * n, outputTokens: 25 * n,
            requestSeconds: 2.5 * d, firstTokenSeconds: 0.25 * d, generationSeconds: 2.25 * d
        )
    }

    private static func entry(_ n: Int = 1, name: String = "Provider openai") -> UsageStatisticsEntry {
        UsageStatisticsEntry(providerName: name, totals: totals(n))
    }

    /// One persisted line written by hand; `overrides` replace the raw JSON text of a field.
    private static func raw(
        day: String = "2026-03-09", provider: String = "Provider openai", model: String = "gpt-test", _ overrides: [String: String] = [:]
    ) -> String {
        let fields = [
            "v": "1", "day": "\"\(day)\"", "providerID": "\"openai\"", "provider": "\"\(provider)\"", "model": "\"\(model)\"",
            "requests": "1", "inputTokens": "100", "cachedInputTokens": "40", "outputTokens": "25",
            "requestSeconds": "2.5", "firstTokenSeconds": "0.25", "generationSeconds": "2.25",
        ].merging(overrides) { $1 }
        return "{" + fields.map { "\"\($0)\":\($1)" }.joined(separator: ",") + "}"
    }

    /// Lines the reader must skip: corrupted, another version, invalid day, negative or non-finite value.
    private static let rejectedLines: [String] = {
        var lines = ["not json at all", "[1,2,3]", String(raw().dropLast(40)), raw(["v": "2"])]
        lines += ["2026-13-01", "2026-03-32", "2026-03-00", "2026-3-09", "2026/03/09", "../../escape", "", "2026-03-09 ", "٢٠٢٦-٠٣-٠٩"].map { raw(day: $0) }
        lines += ["requests", "inputTokens", "cachedInputTokens", "outputTokens", "requestSeconds", "firstTokenSeconds", "generationSeconds"]
            .map { raw([$0: "-1"]) }
        return lines + ["1e999", "-1e999", "NaN", "Infinity"].map { raw(["requestSeconds": $0]) }
    }()

    @Test
    func appendedDeltasLoadBackFromOneFilePerMonthAndNeverWriteWhatTheReaderWouldDrop() throws {
        let dir = Dir(); defer { dir.remove() }
        let deltas: [UsageStatisticsKey: UsageStatisticsEntry] = [
            Self.key("2026-03-09"): Self.entry(),
            Self.key("2026-03-09", provider: "anthropic", model: "claude/test"): Self.entry(3, name: "Anthropic"),
            Self.key("2026-02-28"): Self.entry(2),
            Self.key("2025-12-31"): Self.entry(),
        ]
        let invalid = UsageStatisticsTotals(requests: 1, inputTokens: -5, requestSeconds: -1, firstTokenSeconds: .nan, generationSeconds: .infinity)

        try dir.store.append([:])
        #expect(!FileManager.default.fileExists(atPath: dir.url.path))
        try dir.store.append(deltas)
        try dir.store.append([Self.key("../../escape"): Self.entry(), Self.key("2026-13-01"): Self.entry()])
        try dir.store.append([Self.key("2026-01-01"): UsageStatisticsEntry(providerName: "P", totals: invalid)])

        var expected = deltas
        expected[Self.key("2026-01-01")] = UsageStatisticsEntry(providerName: "P", totals: UsageStatisticsTotals(requests: 1))
        #expect(try dir.store.loadEntries() == expected)
        #expect(try dir.store.load() == expected.mapValues(\.totals))
        #expect(try dir.store.monthFiles().map(\.month) == ["2026-03", "2026-02", "2026-01", "2025-12"])
        #expect(try dir.lines("2026-03").count == 2)
        #expect(try dir.lines("2026-02").count == 1)
        #expect(try FileManager.default.attributesOfItem(atPath: dir.file().path)[.posixPermissions] as? Int == 0o600)
    }

    @Test
    func appendWritesTheDocumentedLine() throws {
        let dir = Dir(); defer { dir.remove() }
        func canonical(_ json: String) throws -> String {
            let object = try JSONSerialization.jsonObject(with: Data(json.utf8))
            return String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
        }
        try dir.store.append([Self.key("2026-03-09", model: "vendor/model"): Self.entry()])
        let line = try #require(dir.lines().first)
        #expect(try canonical(line) == canonical(Self.raw(model: "vendor/model")))
        #expect(!line.contains("\\/"))
    }

    @Test
    func everyWriteStartsWithANewlineSoSameKeyAppendsSumAndATornLineIsNotFused() throws {
        let dir = Dir(); defer { dir.remove() }
        let (key, other) = (Self.key("2026-03-09"), Self.key("2026-03-10"))
        try dir.store.append([key: Self.entry(1)])
        try dir.store.append([key: Self.entry(2)])
        let lines = try dir.lines()
        #expect(try String(contentsOf: dir.file(), encoding: .utf8) == "\n\(lines[0])\n\n\(lines[1])\n")
        #expect(try dir.store.load() == [key: Self.totals(3)])
        try dir.write(String(Self.raw(day: "2026-03-10").dropLast(40)))
        try dir.store.append([other: Self.entry()])
        #expect(try dir.store.load() == [key: Self.totals(3), other: Self.totals()])
    }

    @Test
    func concurrentWritersOnTheSameDirectoryKeepEveryAppend() async throws {
        let dir = Dir(); defer { dir.remove() }
        let (key, directory) = (Self.key("2026-03-09"), dir.url)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<4 {
                group.addTask { for _ in 0..<25 { try UsageStatisticsStore(directory: directory).append([key: Self.entry()]) } }
            }
            try await group.waitForAll()
        }
        #expect(try dir.store.load() == [key: Self.totals(100)])
    }

    @Test
    func aMonthThatCannotBeWrittenIsTheOnlyOneReportedAndRetryingNeverCountsTwice() throws {
        let dir = Dir(); defer { dir.remove() }
        // A directory where the April file should be: opening it for writing fails.
        try FileManager.default.createDirectory(at: dir.file("2026-04"), withIntermediateDirectories: true)
        let (march, april, may) = (Self.key("2026-03-09"), Self.key("2026-04-09"), Self.key("2026-05-09"))

        let error = try #require(throws: UsageStatisticsStore.AppendError.self) {
            try dir.store.append([march: Self.entry(), april: Self.entry(), may: Self.entry()])
        }

        #expect(error.unwritten == [april: Self.entry()])
        #expect(error.partiallyWrittenMonths.isEmpty)
        #expect(!(error.errorDescription ?? "").isEmpty)
        #expect(try dir.store.load() == [march: Self.totals(), may: Self.totals()])
        try FileManager.default.removeItem(at: dir.file("2026-04"))
        try dir.store.append(error.unwritten)
        #expect(try dir.store.load() == [march: Self.totals(), april: Self.totals(), may: Self.totals()])
        #expect(try dir.lines().count == 1)
    }

    @Test(arguments: UsageStatisticsStoreTests.rejectedLines)
    func unreadableOrInvalidLinesAreIgnored(rejected: String) throws {
        let dir = Dir(); defer { dir.remove() }
        try dir.write("\n" + rejected + "\n" + Self.raw() + "\n")
        #expect(try dir.store.load() == [Self.key("2026-03-09"): Self.totals()])
    }

    @Test
    func theNewestProviderNameWinsInLineOrderThenInMonthOrder() throws {
        let dir = Dir(); defer { dir.remove() }
        try dir.write("\n" + Self.raw(provider: "Open AI") + "\n" + Self.raw(provider: "OpenAI", model: " gpt-test ") + "\n")
        for (month, name) in [("2026-03", "From March"), ("2026-04", "From April"), ("2026-02", "From February")] {
            try dir.write("\n" + Self.raw(day: "2026-03-31", provider: name) + "\n", month: month)
        }
        let loaded = try dir.store.loadEntries()
        #expect(loaded.count == 2)
        #expect(loaded[Self.key("2026-03-09")] == UsageStatisticsEntry(providerName: "OpenAI", totals: Self.totals(2)))
        #expect(loaded[Self.key("2026-03-31")] == UsageStatisticsEntry(providerName: "From April", totals: Self.totals(3)))
    }

    @Test
    func loadFiltersByDayRange() throws {
        let dir = Dir(); defer { dir.remove() }
        let days = ["2026-01-31", "2026-02-01", "2026-02-15", "2026-02-28", "2026-03-01", "2026-04-10"]
        try dir.store.append(Dictionary(uniqueKeysWithValues: days.map { (Self.key($0), Self.entry()) }))
        func loaded(_ range: ClosedRange<String>) throws -> [String] {
            try dir.store.load(days: range).keys.map(\.day).sorted()
        }
        #expect(try loaded("2026-02-01"..."2026-02-28") == ["2026-02-01", "2026-02-15", "2026-02-28"])
        #expect(try loaded("2026-01-31"..."2026-03-01") == Array(days[0..<5]))
        #expect(try loaded("2026-02-15"..."2026-02-15") == ["2026-02-15"])
        #expect(try loaded("2027-01-01"..."2027-12-31").isEmpty)
        #expect(try dir.store.loadEntries(days: "2026-02-01"..."2026-02-28").count == 3)
    }

    @Test
    func aRegularFileInPlaceOfTheDirectoryIsAnError() throws {
        let dir = Dir(); defer { dir.remove() }
        try FileManager.default.createDirectory(at: dir.url, withIntermediateDirectories: true)
        let file = dir.url.appendingPathComponent("usage")
        try Data("not a directory".utf8).write(to: file)
        let store = UsageStatisticsStore(directory: file)
        let (march, april) = (Self.key("2026-03-09"), Self.key("2026-04-09"))

        #expect(throws: (any Error).self) { try store.monthFiles() }
        #expect(throws: (any Error).self) { try store.load() }
        let error = try #require(throws: UsageStatisticsStore.AppendError.self) {
            try store.append([march: Self.entry(), april: Self.entry(), Self.key("nope"): Self.entry()])
        }
        #expect(Set(error.unwritten.keys) == [march, april])
    }

    @Test
    func aMissingDirectoryIsEmptyAndNothingIsCreated() throws {
        let dir = Dir(); defer { dir.remove() }
        #expect(try dir.store.load().isEmpty && dir.store.loadEntries(days: "2026-01-01"..."2026-12-31").isEmpty && dir.store.monthFiles().isEmpty)
        try dir.store.removeMonths(["2026-03"])
        #expect(!FileManager.default.fileExists(atPath: dir.url.path))
    }

    @Test
    func monthFilesAreNewestFirstAndIgnoreForeignFiles() throws {
        let dir = Dir(); defer { dir.remove() }
        try dir.store.append([Self.key("2025-11-05"): Self.entry(), Self.key("2026-03-09"): Self.entry(), Self.key("2026-01-02"): Self.entry()])
        for name in ["notes.txt", "usage-2026-13.jsonl", "usage-2026-00.jsonl", "usage-abc.jsonl", "usage-2026-03.jsonl.bak", "usage-2026-3.jsonl", "usage-.jsonl", "2026-02.jsonl"] {
            try Data("x".utf8).write(to: dir.url.appendingPathComponent(name))
        }
        try FileManager.default.createDirectory(at: dir.file("2024-01"), withIntermediateDirectories: false)

        let files = try dir.store.monthFiles()

        #expect(files.map(\.month) == ["2026-03", "2026-01", "2025-11"])
        #expect(files.map { $0.url.lastPathComponent } == ["usage-2026-03.jsonl", "usage-2026-01.jsonl", "usage-2025-11.jsonl"])
        #expect(try files.allSatisfy { try $0.size == Int64(Data(contentsOf: $0.url).count) })
    }

    @Test
    func removeMonthsDeletesOnlyTheRequestedFilesAndReportsRealFailures() throws {
        let dir = Dir(); defer { dir.remove() }
        try dir.store.append([Self.key("2025-11-05"): Self.entry(), Self.key("2026-01-02"): Self.entry(), Self.key("2026-03-09"): Self.entry()])
        // 2024-07 is missing and a path-like value is not a month: neither is an error.
        try dir.store.removeMonths(["2025-11", "2026-01", "2024-07", "../x"])
        try dir.store.removeMonths([])
        #expect(try dir.store.monthFiles().map(\.month) == ["2026-03"])
        try FileManager.default.createDirectory(at: dir.file("2026-04"), withIntermediateDirectories: true)
        #expect(throws: POSIXError.self) { try dir.store.removeMonths(["2026-04"]) }
    }
}
