//
//  UsageStatisticsCleanupTests.swift
//  ZenCODE
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

/// Setup › Data management › Clean usage statistics. Every test that reaches
/// the filesystem works in its own UUID-named temporary directory.
@Suite("Usage statistics cleanup")
struct UsageStatisticsCleanupTests {
    private typealias Runner = ZenCODESetupRunner

    private static let allMonths = ["2026-03", "2026-02", "2026-01", "2025-12", "2025-11", "2025-03", "2025-02"]

    private static func date(_ iso: String) throws -> Date { try Date(iso, strategy: .iso8601) }

    private static func calendar(offsetHours: Int = 0) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: offsetHours * 3_600) ?? .gmt
        return calendar
    }

    private static func file(_ month: String, size: Int64? = 1_024) -> UsageStatisticsMonthFile {
        UsageStatisticsMonthFile(
            month: month, url: URL(fileURLWithPath: "/tmp/zencode-test/usage-\(month).jsonl"), size: size
        )
    }

    private final class Output {
        private(set) var text = ""

        func write(_ chunk: String) { text += chunk }
    }

    private static func cancel<Value>() throws -> Value {
        throw ZenCODESetupError.cancelled
    }

    /// A fresh directory with `usage-<month>.jsonl` files of 2 KB each and
    /// a stray `notes.txt` the store must ignore; with `nil` months it is not created.
    private static func makeDirectory(months: [String]?) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-usage-cleanup-\(UUID().uuidString)", isDirectory: true)
        if let months {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for name in months.map({ UsageStatisticsStore.fileName(month: $0) }) + ["notes.txt"] {
                try Data(repeating: 0x41, count: 2_048).write(to: directory.appendingPathComponent(name))
            }
        }
        return directory
    }

    private static func remainingMonths(in directory: URL) throws -> [String] {
        try UsageStatisticsStore(directory: directory).monthFiles().map(\.month)
    }

    private static func run(
        _ directory: URL,
        output: Output,
        keep: () throws -> Int = { Issue.record("Months to keep must not be asked"); return 1 },
        confirm: () throws -> Bool = { Issue.record("The confirmation must not be asked"); return false }
    ) throws {
        try Runner.runUsageStatisticsCleanup(
            directory: directory,
            now: date("2026-03-15T12:00:00Z"),
            calendar: calendar(),
            write: output.write,
            monthsToKeep: keep,
            confirmDeletion: confirm
        )
    }

    @Test(arguments: [
        (0, "2026-01-31T12:00:00Z", 0, allMonths),
        (1, "2026-03-15T12:00:00Z", 0, ["2026-02", "2026-01", "2025-12", "2025-11", "2025-03", "2025-02"]),
        (12, "2026-03-15T12:00:00Z", 0, ["2025-03", "2025-02"]),
        (2, "2026-01-31T12:00:00Z", 0, ["2025-11", "2025-03", "2025-02"]),
        (12, "2026-02-01T12:00:00Z", 0, ["2025-02"]),
        (14, "2026-02-01T12:00:00Z", 0, []),
        (-1, "2026-03-15T12:00:00Z", 0, []),
        (Int.max, "2026-03-15T12:00:00Z", 0, []),
        (1, "2026-01-31T23:30:00Z", 0, ["2025-12", "2025-11", "2025-03", "2025-02"]),
        (1, "2026-01-31T23:30:00Z", 2, ["2026-01", "2025-12", "2025-11", "2025-03", "2025-02"])
    ] as [(Int, String, Int, [String])])
    func theMonthsBeforeTheWindowAreSelectedAndTheFutureOnesNever(
        keep: Int,
        now: String,
        offsetHours: Int,
        expected: [String]
    ) throws {
        let selected = try Runner.usageStatisticsMonthsToDelete(
            files: Self.allMonths.map { Self.file($0) },
            keepingMonths: keep,
            now: Self.date(now),
            calendar: Self.calendar(offsetHours: offsetHours)
        )

        #expect(selected.map(\.month) == expected)
    }

    @Test
    func theReportListsMonthsSizesAndTheRoundedUpTotal() {
        func render(_ files: [UsageStatisticsMonthFile]) -> String {
            Runner.renderUsageStatisticsFiles(files, title: "T")
        }

        #expect(
            render([Self.file("a", size: 2_048), Self.file("b", size: 1_025), Self.file("c", size: 0)])
                == "T\n- a: 2 KB\n- b: 2 KB\n- c: 0 KB\nTotal: 3 files, 4 KB"
        )
        #expect(render([Self.file("a", size: 100), Self.file("b", size: 100)]).hasSuffix("Total: 2 files, 1 KB"))
        #expect(render([Self.file("a")]).hasSuffix("Total: 1 file, 1 KB"))
        #expect(
            render([Self.file("a", size: nil), Self.file("b", size: 3_000)])
                == "T\n- a: size unknown\n- b: 3 KB\nTotal: 2 files, at least 3 KB"
        )
    }

    @Test
    func theMonthsPromptAsksAgainUntilTheAnswerIsAWholeNumberZeroOrMoreAndEscCancels() throws {
        var answers = ["", "-3", "1.5", "abc", " 0 \n"]
        var asked: [[String]] = []
        let output = Output()

        let months = try Runner.promptUsageStatisticsMonthsToKeep(write: output.write) { label, defaultValue, help in
            asked.append([label, defaultValue, help])
            return answers.removeFirst()
        }

        let question = ["Months to keep", "12", "0 deletes every file; the current month counts as one"]
        #expect(months == 0)
        #expect(asked == Array(repeating: question, count: 5))
        #expect(output.text == String(repeating: "Enter a whole number of months, 0 or more.\n", count: 4))
        #expect(throws: ZenCODESetupError.self) {
            try Runner.promptUsageStatisticsMonthsToKeep(write: { _ in }) { _, _, _ in try Self.cancel() }
        }
    }

    @Test
    func theMenuEntryComesRightAfterCleanMemory() throws {
        let items = Runner.dataManagementMenuItems()
        let values = items.map(\.value)
        let entry = try #require(values.firstIndex(of: .cleanUsageStatistics))

        #expect(values.firstIndex(of: .cleanMemory) == entry - 1)
        #expect(items[entry].title == "Clean usage statistics")
        #expect(items[entry].detail == "delete monthly usage statistics files you no longer need")
    }

    @Test
    func theMenuEntryRunsTheCleanupOnTheUsageDirectoryAndReportsAFailure() async throws {
        let support = try Self.makeDirectory(months: [])
        defer { try? FileManager.default.removeItem(at: support) }
        try Data("not a directory".utf8).write(to: support.appendingPathComponent(UsageStatisticsStore.directoryName))
        let output = Output()
        var actions: [Runner.DataManagementAction] = [.cleanUsageStatistics, .back]

        let outcome = try await AppStorageDirectory.withSupportDirectoryURL(support) {
            try await Runner.runDataManagementMenu(write: output.write, promptAction: { actions.removeFirst() })
        }

        #expect(outcome == .back)
        #expect(actions.isEmpty)
        #expect(output.text.hasPrefix("Clean usage statistics failed: "))
    }

    @Test
    func theDataManagementWrapperReportsEscAsCancelled() async throws {
        let output = Output()

        let result: Void? = try await Runner.runningDataManagementAction(
            "Clean usage statistics", write: output.write
        ) {
            try Self.cancel()
        }

        #expect(result == nil && output.text == "Clean usage statistics cancelled.\n\n")
    }

    @Test(arguments: [false, true])
    func anAbsentOrEmptyDirectoryHasNothingToClean(exists: Bool) throws {
        let directory = try Self.makeDirectory(months: exists ? [] : nil)
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = Output()

        try Self.run(directory, output: output)

        #expect(output.text == "No usage statistics recorded.\n\n")
        #expect(FileManager.default.fileExists(atPath: directory.path) == exists)
    }

    @Test
    func whenEveryMonthIsKeptNothingIsCleanedAndNoConfirmationIsAsked() throws {
        let directory = try Self.makeDirectory(months: ["2026-03", "2026-02"])
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = Output()

        try Self.run(directory, output: output, keep: { 12 })

        #expect(output.text.contains("Total: 2 files, 4 KB"))
        #expect(output.text.hasSuffix("Nothing to clean.\n\n"))
        #expect(try Self.remainingMonths(in: directory) == ["2026-03", "2026-02"])
    }

    @Test
    func theConfirmationDefaultsToNoSoDecliningDeletesNothing() throws {
        let directory = try Self.makeDirectory(months: ["2026-03", "2026-02", "2025-01"])
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = Output()
        var prompt: (label: String, defaultValue: Bool, help: String?)?

        try Self.run(directory, output: output, keep: { 1 }) {
            try Runner.confirmUsageStatisticsDeletion { label, defaultValue, help in
                prompt = (label, defaultValue, help)
                return try Runner.promptYesNo(
                    label, defaultValue: defaultValue, help: help, writeHelp: { _ in }, selectOne: { $2 }
                )
            }
        }

        #expect(prompt?.label == "Delete these files?")
        #expect(prompt?.defaultValue == false)
        #expect(prompt?.help?.hasPrefix("No copy is kept;") == true)
        #expect(output.text.contains("Files to delete (keeping only the current month):"))
        #expect(output.text.contains("Total: 2 files, 4 KB"))
        #expect(output.text.hasSuffix("Cleanup cancelled.\n\n"))
        #expect(try Self.remainingMonths(in: directory) == ["2026-03", "2026-02", "2025-01"])
    }

    @Test(arguments: [false, true])
    func escOnThePromptOrOnTheConfirmationCancelsAndDeletesNothing(onConfirmation: Bool) throws {
        let directory = try Self.makeDirectory(months: ["2026-03", "2025-01"])
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = Output()

        #expect(throws: ZenCODESetupError.self) {
            if onConfirmation {
                try Self.run(directory, output: output, keep: { 1 }, confirm: Self.cancel)
            } else {
                try Self.run(directory, output: output, keep: Self.cancel)
            }
        }

        #expect(output.text.contains("Files to delete") == onConfirmation)
        #expect(!output.text.contains("Deleted"))
        #expect(try Self.remainingMonths(in: directory) == ["2026-03", "2025-01"])
    }

    @Test(arguments: [
        (12, ["2026-03", "2026-02", "2025-04"], "keeping the current month and the 11 before it", "2 files (4 KB)"),
        (0, [], "every month", "5 files (10 KB)")
    ] as [(Int, [String], String, String)])
    func confirmingDeletesOnlyTheMonthsOutsideTheWindow(
        keep: Int,
        remaining: [String],
        scope: String,
        deleted: String
    ) throws {
        let directory = try Self.makeDirectory(months: ["2026-03", "2026-02", "2025-04", "2025-03", "2024-12"])
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = Output()

        try Self.run(directory, output: output, keep: { keep }, confirm: { true })

        #expect(output.text.contains("Files to delete (\(scope)):"))
        #expect(output.text.hasSuffix("Deleted \(deleted).\n\n"))
        #expect(try Self.remainingMonths(in: directory) == remaining)
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("notes.txt").path))
    }

    @Test(arguments: [
        (["2026-03", "2026-02", "2025-12", "2025-03"], ["2026-03", "2025-03"],
         "Already deleted: usage-2026-02.jsonl\nNot deleted: usage-2025-12.jsonl\nNot attempted: 1 more file\n"),
        (["2026-03", "2025-12", "2025-11", "2025-10"], ["2026-03", "2025-11", "2025-10"],
         "Already deleted: none\nNot deleted: usage-2025-12.jsonl\nNot attempted: 2 more files\n"),
        (["2026-03", "2026-02", "2026-01", "2025-12"], ["2026-03"],
         "Already deleted: usage-2026-02.jsonl, usage-2026-01.jsonl\nNot deleted: usage-2025-12.jsonl\n")
    ] as [([String], [String], String)])
    func aFailureHalfWayReportsWhatIsGoneAndWhatIsNotAndRethrows(
        months: [String],
        remaining: [String],
        report: String
    ) throws {
        let directory = try Self.makeDirectory(months: months)
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = Output()
        let blocked = directory.appendingPathComponent(UsageStatisticsStore.fileName(month: "2025-12"))

        #expect(throws: POSIXError.self) {
            try Self.run(directory, output: output, keep: { 1 }) {
                // `unlink` refuses a non-empty directory: 2025-12 cannot be deleted, the others can.
                try FileManager.default.removeItem(at: blocked)
                try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
                try Data("child".utf8).write(to: blocked.appendingPathComponent("child.txt"))
                return true
            }
        }

        #expect(output.text.hasSuffix("Deletion interrupted.\n" + report))
        #expect(!output.text.contains("Deleted "))
        #expect(try Self.remainingMonths(in: directory) == remaining)
        #expect(FileManager.default.fileExists(atPath: blocked.path))
    }
}
