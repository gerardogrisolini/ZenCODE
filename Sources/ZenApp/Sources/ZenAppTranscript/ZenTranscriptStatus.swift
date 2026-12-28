//
//  ZenTranscriptStatus.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Status glyphs and color roles of tasks, task graphs, and sub-agents,
//  mirroring the terminal UI's task and sub-agent overviews. The decisions are
//  the shared presentation's (`TaskPresentation`, `SubAgentPresentation`); this
//  file maps its neutral roles onto the palette.
//

import Foundation
import SwiftUI
import ZenAppTheme
import ZenCODECore

/// The status color roles of `ZenPalette` (`TerminalStyle.Status`): the shared
/// presentation's neutral ``StatusRole``, which ``StatusRole/color(in:)`` maps
/// onto the palette.
public typealias ZenStatusRole = StatusRole

extension StatusRole {
    /// The palette color of the role.
    public func color(in palette: ZenPalette) -> Color {
        switch self {
        case .queued: palette.statusQueued
        case .active: palette.statusActive
        case .success: palette.statusSuccess
        case .failure: palette.statusFailure
        case .inactive: palette.statusInactive
        }
    }
}

/// One colored fragment of an overview's summary line, such as `✓ 3 completed`;
/// the role of a segment without one draws in the muted text color.
public typealias ZenStatusSegment = StatusSummarySegment

/// Status presentation of tasks, task graphs, and sub-agents.
public enum ZenTranscriptStatus {
    // MARK: - Tasks

    /// The color role of a task status, as the terminal's task overview
    /// colors it (``TaskPresentation/role(for:)``): running active, completed
    /// success, failed failure, blocked queued, and pending, awaiting
    /// validation, and cancelled inactive.
    public static func role(for status: TaskStatus) -> ZenStatusRole {
        TaskPresentation.role(for: status)
    }

    /// The glyph the terminal's task overview gives a task status.
    public static func glyph(for status: TaskStatus) -> String {
        TaskPresentation.glyph(for: status)
    }

    /// The color role of a task graph's state.
    public static func role(for state: TaskGraphState) -> ZenStatusRole {
        switch state {
        case .draft: .queued
        case .active: .active
        case .completed: .success
        case .cancelled, .archived: .inactive
        @unknown default: .inactive
        }
    }

    /// The summary line of a task overview: the total, then the non-zero counts
    /// of running, completed, awaiting validation, waiting, blocked, and failed
    /// tasks, in the terminal's order. Unlike the terminal's, it leaves out the
    /// overall completion, which the card shows as a badge in its header.
    public static func taskSummarySegments(_ tasks: [TaskRecordView]) -> [ZenStatusSegment] {
        TaskPresentation.summarySegments(tasks, includesOverallPercent: false)
    }

    // MARK: - Sub-agents

    /// The status a sub-agent row shows: `completed` for an idle agent that
    /// produced output, otherwise the runtime status.
    public static func displayStatus(for snapshot: DirectSubAgentRuntime.AgentSnapshot) -> String {
        SubAgentPresentation.displayStatus(for: snapshot)
    }

    /// The color role of a sub-agent, as the terminal's overview colors it.
    public static func role(for snapshot: DirectSubAgentRuntime.AgentSnapshot) -> ZenStatusRole {
        SubAgentPresentation.role(for: snapshot)
    }

    /// An elapsed wall-clock interval: `12s`, `3m 05s`, `1h 02m`.
    public static func elapsedText(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval.rounded(.down)))
        if seconds < 60 {
            return "\(seconds)s"
        }
        if seconds < 3_600 {
            return String(format: "%dm %02ds", seconds / 60, seconds % 60)
        }
        return String(format: "%dh %02dm", seconds / 3_600, (seconds % 3_600) / 60)
    }
}
