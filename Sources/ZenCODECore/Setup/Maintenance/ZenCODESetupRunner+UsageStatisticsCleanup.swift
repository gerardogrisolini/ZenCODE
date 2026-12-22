//
//  ZenCODESetupRunner+UsageStatisticsCleanup.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Setup › Data management › Clean usage statistics.
//

import Foundation
import ZenCODERuntime

/// Cleanup of the monthly files `<support>/usage/usage-YYYY-MM.jsonl`. Selection
/// and rendering are pure, so tests need no terminal; nothing is persisted.
extension ZenCODESetupRunner {
    /// Months kept when the operator accepts the prompt as it is.
    static let defaultUsageStatisticsMonthsToKeep = 12

    /// The files older than the current month and the `keepingMonths - 1` before
    /// it, in `calendar`. 0 selects every file, a negative value none.
    static func usageStatisticsMonthsToDelete(
        files: [UsageStatisticsMonthFile],
        keepingMonths: Int,
        now: Date,
        calendar: Calendar
    ) -> [UsageStatisticsMonthFile] {
        guard keepingMonths > 0 else {
            return keepingMonths == 0 ? files : []
        }
        let components = calendar.dateComponents([.year, .month], from: now)
        guard let year = components.year, let month = components.month else {
            return []
        }
        // Months since year 0, so that the window can cross a year boundary.
        let oldestKept = year * 12 + (month - 1) - (keepingMonths - 1)
        guard oldestKept >= 0 else {
            return []
        }
        let cutoff = UsageStatisticsDay.month(year: oldestKept / 12, month: oldestKept % 12 + 1)
        return files.filter { $0.month < cutoff }
    }

    /// `title`, one line per file and a total, without a trailing newline.
    /// Sizes round up to whole KB, the total rounds up the sum of the bytes; an
    /// unknown size makes the total "at least".
    static func renderUsageStatisticsFiles(
        _ files: [UsageStatisticsMonthFile],
        title: String
    ) -> String {
        let rows = files.map { file in
            "- \(file.month): " + (file.size.map { "\(usageStatisticsKilobytes($0)) KB" } ?? "size unknown")
        }
        let atLeast = files.contains { $0.size == nil } ? "at least " : ""
        let total = usageStatisticsKilobytes(files.reduce(Int64(0)) { $0 + ($1.size ?? 0) })
        let summary = "Total: \(files.count) \(files.count == 1 ? "file" : "files"), \(atLeast)\(total) KB"
        return ([title] + rows + [summary]).joined(separator: "\n")
    }

    private static func usageStatisticsKilobytes(_ bytes: Int64) -> Int64 {
        (max(bytes, 0) + 1_023) / 1_024
    }

    /// A whole number of months, 0 or more, or `nil`.
    static func parseUsageStatisticsMonthsToKeep(_ rawValue: String) -> Int? {
        Int(rawValue.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0 >= 0 ? $0 : nil }
    }

    /// Asks "Months to keep" until the answer parses; Esc throws
    /// `ZenCODESetupError.cancelled`.
    static func promptUsageStatisticsMonthsToKeep() throws -> Int {
        while true {
            let rawValue = try promptString(
                "Months to keep",
                defaultValue: String(defaultUsageStatisticsMonthsToKeep),
                allowEmpty: false,
                help: "0 deletes every file; the current month counts as one"
            )
            if let months = parseUsageStatisticsMonthsToKeep(rawValue) {
                return months
            }
            AgentOutput.standardError.writeString("Enter a whole number of months, 0 or more.\n")
        }
    }

    /// The "Delete these files?" confirmation (default No); Esc throws
    /// `ZenCODESetupError.cancelled`.
    static func confirmUsageStatisticsDeletion() throws -> Bool {
        try promptYesNo(
            "Delete these files?",
            defaultValue: false,
            help: "No copy is kept; the statistics of these months cannot be recovered. Export a backup from Data management first if needed."
        )
    }

    /// What the deletion preview says is kept.
    static func usageStatisticsKeepScope(keepingMonths: Int) -> String {
        switch keepingMonths {
        case 0: "every month"
        case 1: "keeping only the current month"
        default: "keeping the current month and the \(keepingMonths - 1) before it"
        }
    }

    /// The report of a deletion that stops half way, ending with a newline; the
    /// Data management wrapper adds the error itself.
    static func interruptedUsageStatisticsDeletionReport(
        deleted: [UsageStatisticsMonthFile],
        failed: UsageStatisticsMonthFile,
        notAttempted: Int
    ) -> String {
        var lines = [
            "Deletion interrupted.",
            "Already deleted: " + (deleted.isEmpty ? "none" : deleted.map { $0.url.lastPathComponent }.joined(separator: ", ")),
            "Not deleted: \(failed.url.lastPathComponent)"
        ]
        if notAttempted > 0 {
            lines.append("Not attempted: \(notAttempted) more \(notAttempted == 1 ? "file" : "files")")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Lists the month files, asks how many months to keep, previews the older
    /// ones and deletes them only after the confirmation. Esc on a prompt throws
    /// `ZenCODESetupError.cancelled`; a failed deletion writes the interruption
    /// report and rethrows. The files go, not the memory of a running `zen`:
    /// it may recreate a deleted month at its next flush, holding only what it
    /// had not flushed yet.
    static func runUsageStatisticsCleanup(
        directory: URL = UsageStatisticsStore.defaultDirectoryURL(),
        now: Date = Date(),
        calendar: Calendar = UsageStatisticsRecorder.dayCalendar
    ) throws {
        let store = UsageStatisticsStore(directory: directory)
        let files = try store.monthFiles()
        guard !files.isEmpty else {
            AgentOutput.standardError.writeString("No usage statistics recorded.\n\n")
            return
        }
        AgentOutput.standardError.writeString(
            renderUsageStatisticsFiles(files, title: "Usage statistics under \(directory.path):") + "\n\n"
        )

        let keepingMonths = try promptUsageStatisticsMonthsToKeep()
        let filesToDelete = usageStatisticsMonthsToDelete(
            files: files,
            keepingMonths: keepingMonths,
            now: now,
            calendar: calendar
        )
        guard !filesToDelete.isEmpty else {
            AgentOutput.standardError.writeString("Nothing to clean.\n\n")
            return
        }
        let scope = usageStatisticsKeepScope(keepingMonths: keepingMonths)
        AgentOutput.standardError.writeString(
            renderUsageStatisticsFiles(filesToDelete, title: "Files to delete (\(scope)):") + "\n\n"
        )
        guard try confirmUsageStatisticsDeletion() else {
            AgentOutput.standardError.writeString("Cleanup cancelled.\n\n")
            return
        }

        // One at a time, so that a failure half way can say what is already gone.
        for (index, file) in filesToDelete.enumerated() {
            do {
                try store.removeMonths([file.month])
            } catch {
                AgentOutput.standardError.writeString(
                    interruptedUsageStatisticsDeletionReport( deleted: Array(filesToDelete[..<index]), failed: file, notAttempted: filesToDelete.count - index - 1 )
                )
                throw error
            }
        }
        let freedBytes = filesToDelete.reduce(Int64(0)) { $0 + ($1.size ?? 0) }
        let count = filesToDelete.count
        AgentOutput.standardError.writeString(
            "Deleted \(count) \(count == 1 ? "file" : "files") (\(usageStatisticsKilobytes(freedBytes)) KB).\n\n"
        )
    }
}
