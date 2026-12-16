//
//  TaskPresentation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/12/26.
//
//  What the terminal's task overview and the macOS app's task card decide the
//  same way: the glyph and color role of a task status, the order of the
//  tasks, the summary of the statuses, and what holds a task back. Text
//  layout and styling stay with each front end.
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

    /// The summary line of an overview: the total, then the non-zero counts of
    /// running, completed, awaiting validation, waiting (pending), blocked,
    /// and failed tasks.
    public static func summarySegments(_ tasks: [TaskRecordView]) -> [StatusSummarySegment] {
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
        return [StatusSummarySegment(text: "\(tasks.count) total", role: nil)] + segments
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
