//
//  TaskPresentation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/12/26.
//
//  What the terminal's task overview and the macOS app's task card decide the
//  same way: the glyph and color role of a task status, the order of the
//  tasks, the completion percentages, the summary of the statuses, and what
//  holds a task back. Text layout and styling stay with each front end.
//

import ToolCore

/// The channel-neutral presentation of a task graph's overview.
public enum TaskPresentation {
    /// What holds a task back, as the overview shows it next to the task.
    public enum Blockage: Sendable, Equatable {
        /// The ids of the tasks it waits for.
        case waitsFor([String])
        /// The reason the runtime reports for a task that is not runnable.
        case reason(String)
    }

    /// The glyph that opens a task row.
    public static func glyph(for status: TaskStatus) -> String {
        switch status {
        case .completed: "✓"
        case .inProgress: "▸"
        case .awaitingValidation: "◇"
        case .blocked: "⊘"
        case .failed: "✗"
        case .cancelled: "—"
        case .pending: "○"
        }
    }

    /// The color role of a task status: running is active, completed is
    /// success, failed is failure, blocked is queued, and the tasks that
    /// are waiting (pending, awaiting validation) or cancelled are inactive.
    public static func role(for status: TaskStatus) -> StatusRole {
        switch status {
        case .inProgress: .active
        case .completed: .success
        case .failed: .failure
        case .blocked: .queued
        case .pending, .awaitingValidation, .cancelled: .inactive
        }
    }

    /// The tasks in the order the overview lists them: by `order`, then by id.
    public static func sorted(_ tasks: [TaskRecordView]) -> [TaskRecordView] {
        tasks.sorted { lhs, rhs in
            if lhs.task.order != rhs.task.order { return lhs.task.order < rhs.task.order }
            return lhs.task.id < rhs.task.id
        }
    }

    /// How far along a task is, from 0 to 100, whatever the front end. Only a
    /// completed task reaches 100: a pending one counts 0, one awaiting
    /// validation 99 (the work is delivered, only its validation is missing),
    /// and a running, blocked, failed, or cancelled one what its agent
    /// reported (``TaskRecord/percentComplete``, else 0), at most 99.
    public static func completionPercent(of task: TaskRecord) -> Int {
        switch task.status {
        case .completed: 100
        case .pending: 0
        case .awaitingValidation: 99
        case .inProgress, .blocked, .failed, .cancelled: min(task.percentComplete ?? 0, 99)
        }
    }

    /// The completion of the whole overview: the unweighted mean of the
    /// ``completionPercent(of:)`` of the tasks that are not cancelled, rounded
    /// down; `nil` when none is left.
    public static func overallPercent(of tasks: [TaskRecordView]) -> Int? {
        let counted = tasks.filter { $0.task.status != .cancelled }
        guard !counted.isEmpty else { return nil }
        return counted.reduce(0) { $0 + completionPercent(of: $1.task) } / counted.count
    }

    /// The summary line of an overview: the total, the overall completion
    /// (``overallPercent(of:)``, when there is one), then the non-zero counts
    /// of running, completed, awaiting validation, waiting (pending), blocked,
    /// and failed tasks. A front end that shows the overall completion elsewhere
    /// leaves it out with `includesOverallPercent: false`.
    public static func summarySegments(
        _ tasks: [TaskRecordView],
        includesOverallPercent: Bool = true
    ) -> [StatusSummarySegment] {
        let counted: [(status: TaskStatus, glyph: String, label: String)] = [
            (.inProgress, "▸", "running"),
            (.completed, "✓", "completed"),
            (.awaitingValidation, "◇", "awaiting validation"),
            (.pending, "◇", "waiting"),
            (.blocked, "⊘", "blocked"),
            (.failed, "✗", "failed")
        ]
        let segments = counted.compactMap { entry -> StatusSummarySegment? in
            let count = tasks.filter { $0.task.status == entry.status }.count
            guard count > 0 else { return nil }
            return StatusSummarySegment(
                text: "\(entry.glyph) \(count) \(entry.label)",
                role: role(for: entry.status)
            )
        }
        var totals = [StatusSummarySegment(text: "\(tasks.count) total", role: nil)]
        if includesOverallPercent, let percent = overallPercent(of: tasks) {
            totals.append(StatusSummarySegment(text: "\(percent)% complete", role: nil))
        }
        return totals + segments
    }

    /// What holds `view` back: the dependencies it waits for, else the
    /// non-blank reason of a task that is not runnable and not completed;
    /// `nil` when nothing does.
    public static func blockage(of view: TaskRecordView) -> Blockage? {
        if !view.blockedBy.isEmpty {
            return .waitsFor(view.blockedBy)
        }
        guard !view.isRunnable,
              view.task.status != .completed,
              let reason = view.blockedReason?.nilIfBlank else {
            return nil
        }
        return .reason(reason)
    }
}
