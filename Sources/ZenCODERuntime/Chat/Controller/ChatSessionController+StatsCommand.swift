//
//  ChatSessionController+StatsCommand.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation

extension ChatSessionController {
    /// `/stats [today|week|month|all]`: the requests, tokens, and times of the period (the last 7
    /// days without one), by date, provider, and model; any other argument names no command.
    /// What the process still holds in memory is flushed first, and what a failed write put back is
    /// added from the recorder. A report is built whether the collection is on or off.
    ///
    /// - Parameters:
    ///   - now: the instant the periods are counted from.
    ///   - calendar: gives the local days of the periods; a recorder made with another calendar
    ///     must be read with it.
    package func runStatsCommand(
        line: String,
        now: Date = Date(),
        calendar: Calendar = UsageStatisticsRecorder.dayCalendar
    ) async -> ChatCommandOutcome {
        let argument = ChatCommandRegistry.arguments(from: line, commandPrefix: "/stats").lowercased()
        guard let period = argument.isEmpty ? .week : UsageStatisticsPeriod(rawValue: argument) else {
            return ChatCommandOutcome(notices: [.unknownCommand(line: line)])
        }

        let recorder = UsageStatisticsRecorder.current
        // Resolved here: the detached task does not inherit the task-local support directory.
        let store = recorder.store()
        await recorder.flush()

        let days = period.dayRange(now: now, calendar: calendar)
        do {
            let stored = try await Task.detached(priority: .utility) {
                try store.loadEntries(days: days)
            }.value
            // Pending is read after the files: a delta handed to a write in between is missed by
            // one report, never counted twice.
            let report = UsageStatisticsReport.make(
                period: period,
                now: now,
                calendar: calendar,
                stored: stored,
                pending: recorder.pendingSnapshot(),
                isRecordingEnabled: recorder.isEnabled
            )
            return ChatCommandOutcome(notices: [.usageStatistics(report)])
        } catch {
            return ChatCommandOutcome(notices: [.operationFailed(description: error.localizedDescription)])
        }
    }
}
