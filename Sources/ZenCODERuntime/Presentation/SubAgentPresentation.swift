//
//  SubAgentPresentation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/12/26.
//
//  What the terminal's sub-agent overview and the macOS app's sub-agent card
//  decide the same way: the status an agent shows and its color role, the
//  summary of the statuses, the texts of the activity rows, and the metadata
//  labels and counters. Text layout and styling stay with each front end.
//

import ToolCore

/// The channel-neutral presentation of a sub-agent in an overview or in its
/// detail.
public enum SubAgentPresentation {
    /// One token counter of an agent's metrics, such as `c:` `48k`.
    public struct TokenCounter: Sendable, Equatable {
        /// The label, `c:`, `p:`, or `g:`.
        public let label: String
        /// The count as ``StatusMetricsFormatting/tokenCountText(_:)`` writes it.
        public let value: String

        init(label: String, value: String) {
            self.label = label
            self.value = value
        }
    }

    // MARK: - Status

    /// Whether the agent is idle and produced output.
    static func isCompleted(_ snapshot: DirectSubAgentRuntime.AgentSnapshot) -> Bool {
        snapshot.status == .idle && snapshot.latestOutput?.nilIfBlank != nil
    }

    /// The status an agent shows: `completed` for an idle agent that produced
    /// output, otherwise the runtime status.
    public static func displayStatus(for snapshot: DirectSubAgentRuntime.AgentSnapshot) -> String {
        isCompleted(snapshot) ? "completed" : snapshot.status.rawValue
    }

    /// The color role of an agent.
    public static func role(for snapshot: DirectSubAgentRuntime.AgentSnapshot) -> StatusRole {
        switch snapshot.status {
        case .queued: .queued
        case .running: .active
        case .idle: isCompleted(snapshot) ? .success : .inactive
        case .standby, .closed: .inactive
        case .failed: .failure
        }
    }

    /// The summary line of an overview: the total, then the non-zero counts of
    /// active (pending), completed, standby, failed, and closed agents.
    static func summarySegments(
        _ snapshots: [DirectSubAgentRuntime.AgentSnapshot]
    ) -> [StatusSummarySegment] {
        func count(_ status: DirectSubAgentRuntime.Status) -> Int {
            snapshots.filter { $0.status == status }.count
        }
        let counted: [(count: Int, glyph: String, label: String, role: StatusRole)] = [
            (snapshots.filter(\.pending).count, "▸", "active", .active),
            (snapshots.filter(isCompleted).count, "✓", "completed", .success),
            (count(.standby), "◇", "standby", .inactive),
            (count(.failed), "✗", "failed", .failure),
            (count(.closed), "·", "closed", .inactive)
        ]
        return [StatusSummarySegment(text: "\(snapshots.count) total", role: nil)]
            + counted.filter { $0.count > 0 }.map {
                StatusSummarySegment(text: "\($0.glyph) \($0.count) \($0.label)", role: $0.role)
            }
    }

    // MARK: - Texts

    /// The row shown while an agent reasons or has nothing else to show. The
    /// runtime reports the thinking phase through `currentActivityKind`;
    /// presentation owns this string.
    public static let thinkingPlaceholder = "🤔 thinking…"
    /// The prefix of an assistant message in an activity row.
    public static let messagePrefix = "💬 "
    /// The prefix of an agent's latest error.
    public static let errorPrefix = "❌ "
    /// What an agent's detail shows while no read returned its transcript.
    public static let transcriptUnavailableText = "The transcript of this sub-agent is not available."

    // MARK: - Metadata

    /// The label of the agent's profile.
    public static let agentLabel = "agent:"
    /// The label of the task the agent works on.
    public static let taskLabel = "task:"
    /// The label of the task attempt the agent runs.
    public static let attemptLabel = "attempt:"
    /// The label of the agent's model.
    public static let modelLabel = "model:"

    /// The model of an agent: the configured one, else the one the backend
    /// reported; `nil` without a model.
    public static func modelID(of snapshot: DirectSubAgentRuntime.AgentSnapshot) -> String? {
        snapshot.configuredModelID?.nilIfBlank ?? snapshot.modelID?.nilIfBlank
    }

    /// The cached prompt, prompt, and generated token counters the metrics
    /// have, in that order, abbreviated as the status bar does.
    public static func tokenCounters(_ metrics: DirectAgentGenerationMetrics?) -> [TokenCounter] {
        guard let metrics else { return [] }
        return StatusLine.tokenCounters(metrics).map { TokenCounter(label: $0.label, value: $0.value) }
    }
}
