//
//  ZenSubAgentsCard.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The sub-agents in progress, like the terminal's `👥 Sub-Agents:` section.
//

import Foundation
import SwiftUI
import ZenAppTheme
import ZenCODECore

/// The session's sub-agents in progress (queued or running) on a content card:
/// the header with their count, then one row per agent with its status color,
/// name and badge, live elapsed time, profile, task and attempt, model,
/// thinking level and token counters, current activity (reasoning, message,
/// or tool), and latest error. The card draws nothing while no sub-agent is in
/// progress, and never shows the final response of an agent: a finished agent
/// leaves it.
///
/// With an `onSelect` callback every row is a button that reports the agent's
/// id, so the host can open the agent's transcript; without it the rows are
/// static, with selectable text.
public struct ZenSubAgentsCard: View {
    private let overview: ChatSubAgentOverview
    private let onSelect: ((String) -> Void)?

    @Environment(\.zenPalette) private var palette

    /// - Parameters:
    ///   - overview: The sub-agent snapshots, as the session publishes them.
    ///     Only the ones in progress are shown, in the given order.
    ///   - onSelect: Called with the id of the agent whose row was clicked.
    ///     `nil` leaves the rows static.
    public init(overview: ChatSubAgentOverview, onSelect: ((String) -> Void)? = nil) {
        self.overview = overview
        self.onSelect = onSelect
    }

    public var body: some View {
        let snapshots = Self.visibleSnapshots(overview.snapshots)
        if !snapshots.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("👥 Sub-Agents")
                        .font(ZenFonts.transcript.bold())
                        .foregroundStyle(palette.accent)
                    Text(AttributedString.zen(zenSummaryRuns(
                        Self.summarySegments(snapshots),
                        palette: palette
                    )))
                    .font(ZenFonts.transcript)
                }
                .textSelection(.enabled)
                ZenSeparator()
                // The rows carry their own padding, which the highlight of a
                // clickable row fills; the negative padding keeps their text
                // aligned with the header.
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(snapshots, id: \.id) { snapshot in
                        ZenSubAgentRow(snapshot: snapshot, onSelect: onSelect)
                    }
                }
                .padding(.horizontal, -ZenSubAgentRow.horizontalInset)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .zenContentCard(cornerRadius: 14)
        }
    }

    /// The snapshots the card shows: the ones in progress (queued or running),
    /// in the given order.
    nonisolated static func visibleSnapshots(
        _ snapshots: [DirectSubAgentRuntime.AgentSnapshot]
    ) -> [DirectSubAgentRuntime.AgentSnapshot] {
        snapshots.filter(\.pending)
    }

    /// The summary line under the title: the number of agents in progress.
    nonisolated static func summarySegments(
        _ visible: [DirectSubAgentRuntime.AgentSnapshot]
    ) -> [ZenStatusSegment] {
        [ZenStatusSegment(text: "\(visible.count) in progress", role: nil)]
    }
}

/// What a sub-agent is doing right now: the shared presentation's activity
/// (``SubAgentActivity``) with its texts bounded for a row.
struct ZenSubAgentActivity: Equatable {
    typealias Phase = SubAgentActivity.Phase

    let phase: Phase
    /// The latest tool call of the turn, `nil` when there is none or it is
    /// hidden. It is the call that runs now (``toolIsRunning``) or the last one
    /// completed: the overview row shows both.
    let toolName: String?
    /// Whether the call ``toolName`` names is still running. A hidden call
    /// never counts, and a completed one does not: the agent writes its next
    /// message while the last call's name and target stay in the snapshot.
    let toolIsRunning: Bool
    /// Whether the agent is pending with nothing else to show (no activity
    /// text and no tool running), so the row holds the thinking placeholder.
    /// Unlike the terminal's overview, which keeps the placeholder away while
    /// any tool is on the row, a completed call does not hold it back here: the
    /// agent is already writing its next message.
    let showsThinkingPlaceholder: Bool

    init(_ snapshot: DirectSubAgentRuntime.AgentSnapshot) {
        let activity = SubAgentActivity(snapshot)
        switch activity.phase {
        case let .thinking(paragraph):
            phase = .thinking(paragraph: paragraph.flatMap { ZenTranscriptText.inline($0, limit: 400) })
        case let .message(text):
            phase = ZenTranscriptText.inline(text, limit: 400).map { .message($0) } ?? .none
        case .none:
            phase = .none
        }
        toolName = activity.toolName.flatMap { ZenTranscriptText.inline($0, limit: 120) }
        toolIsRunning = toolName != nil && activity.toolIsRunning
        showsThinkingPlaceholder = activity.isPending && phase == .none && !toolIsRunning
    }
}

/// One sub-agent of the overview: a button when `onSelect` is set, else static.
/// ``ZenSubAgentDetailCard`` shows the same row without the activity.
struct ZenSubAgentRow: View {
    /// The horizontal padding of a row, between its text and the edge of its
    /// highlight.
    static let horizontalInset: CGFloat = 8

    let snapshot: DirectSubAgentRuntime.AgentSnapshot
    var onSelect: ((String) -> Void)?
    /// Shows the current activity (reasoning, message, tool, placeholder)
    /// under the metadata.
    var showsActivity = true

    @State private var isHovered = false
    @Environment(\.zenPalette) private var palette

    var body: some View {
        if let onSelect {
            Button {
                onSelect(snapshot.id)
            } label: {
                padded
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(palette.accent.opacity(isHovered ? 0.10 : 0))
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .pointerStyle(.link)
            .help("Show the sub-agent transcript")
            .accessibilityLabel(Text("Sub-agent \(name)"))
            // The label replaces the row's texts.
            .accessibilityValue(Text(accessibilityValue))
            .accessibilityHint(Text("Shows the sub-agent transcript"))
        } else {
            padded
                .textSelection(.enabled)
        }
    }

    private var padded: some View {
        content
            .padding(.horizontal, Self.horizontalInset)
            .padding(.vertical, 6)
    }

    private var name: String {
        ZenTranscriptText.inline(snapshot.name, limit: 120) ?? snapshot.id
    }

    private var latestError: String? {
        ZenTranscriptText.inline(snapshot.latestError ?? "", limit: 400)
    }

    /// What VoiceOver reads of a clickable row besides its name.
    private var accessibilityValue: String {
        let status = ZenTranscriptStatus.displayStatus(for: snapshot)
        return latestError.map { "\(status), error: \($0)" } ?? status
    }

    private var content: some View {
        let color = ZenTranscriptStatus.role(for: snapshot).color(in: palette)
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("●")
                .font(ZenFonts.transcript)
                .foregroundStyle(color)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(name)
                        .font(ZenFonts.transcript.weight(.semibold))
                        .foregroundStyle(palette.textPrimary)
                    ZenStateBadge(text: ZenTranscriptStatus.displayStatus(for: snapshot), color: color)
                    Spacer(minLength: 8)
                    elapsed
                }
                ForEach(Array(Self.metadataLines(for: snapshot, palette: palette).enumerated()), id: \.offset) { _, line in
                    Text(AttributedString.zen(line))
                        .font(ZenFonts.transcript)
                        .lineLimit(2)
                }
                if showsActivity {
                    activity
                }
                if let latestError {
                    Text(SubAgentPresentation.errorPrefix + latestError)
                        .font(ZenFonts.transcript)
                        .foregroundStyle(palette.failureMessage)
                        .lineLimit(3)
                }
            }
        }
    }

    /// The elapsed time: live while the agent works, else from its creation
    /// to its latest update.
    @ViewBuilder
    private var elapsed: some View {
        Group {
            if snapshot.pending {
                Text(snapshot.createdAt, style: .timer)
            } else {
                Text(ZenTranscriptStatus.elapsedText(snapshot.updatedAt.timeIntervalSince(snapshot.createdAt)))
            }
        }
        .font(ZenFonts.transcript)
        .foregroundStyle(palette.toolDuration)
    }

    // MARK: - Metadata

    /// The metadata lines under the title, each only when it has something to
    /// say, with muted labels and values in the inline-code color:
    ///
    /// - `agent: <profile>`
    /// - `task: <id> · attempt: <n>` (the attempt only with a task)
    /// - `model: <model> · <thinking> · c:… p:… g:…` (cache, prefill, and
    ///   generated tokens; the counters alone when the model is unknown)
    nonisolated static func metadataLines(
        for snapshot: DirectSubAgentRuntime.AgentSnapshot,
        palette: ZenPalette
    ) -> [[ZenTextRun]] {
        func labeled(_ label: String, _ value: String) -> [ZenTextRun] {
            [
                ZenTextRun(text: label + " ", color: palette.textMuted),
                ZenTextRun(text: value, color: palette.inlineCodeForeground)
            ]
        }
        func inline(_ value: String?) -> String? {
            value.flatMap { ZenTranscriptText.inline($0, limit: 120) }
        }

        var identity: [[ZenTextRun]] = []
        if let profile = inline(snapshot.profileName) {
            identity.append(labeled(SubAgentPresentation.agentLabel, profile))
        }

        var task: [[ZenTextRun]] = []
        if let taskID = inline(snapshot.taskID) {
            task.append(labeled(SubAgentPresentation.taskLabel, taskID))
            if let attempt = snapshot.taskAttemptOrdinal {
                task.append(labeled(SubAgentPresentation.attemptLabel, String(attempt)))
            }
        }

        var model: [[ZenTextRun]] = []
        if let modelID = inline(SubAgentPresentation.modelID(of: snapshot)) {
            model.append(labeled(SubAgentPresentation.modelLabel, modelID))
        }
        if let thinking = snapshot.thinkingSelection {
            model.append([ZenTextRun(text: thinking.displayTitle, color: palette.inlineCodeForeground)])
        }
        if let counters = tokenRuns(snapshot.latestMetrics, palette: palette) {
            model.append(counters)
        }

        return [identity, task, model]
            .filter { !$0.isEmpty }
            .map { parts in
                var runs: [ZenTextRun] = []
                for (index, part) in parts.enumerated() {
                    if index > 0 { runs.append(ZenTextRun(text: ZenDotSeparator.text, color: palette.textMuted)) }
                    runs.append(contentsOf: part)
                }
                return runs
            }
    }

    /// `c:48k p:1.2k g:312`, the counters the metrics have, or `nil` when
    /// none: cached prompt, prompt, and generated tokens.
    private nonisolated static func tokenRuns(
        _ metrics: DirectAgentGenerationMetrics?,
        palette: ZenPalette
    ) -> [ZenTextRun]? {
        let counters = SubAgentPresentation.tokenCounters(metrics)
        guard !counters.isEmpty else { return nil }
        var runs: [ZenTextRun] = []
        for (index, counter) in counters.enumerated() {
            if index > 0 { runs.append(ZenTextRun(text: " ", color: palette.textMuted)) }
            runs.append(ZenTextRun(text: counter.label, color: palette.textMuted))
            runs.append(ZenTextRun(text: counter.value, color: palette.inlineCodeForeground))
        }
        return runs
    }

    // MARK: - Activity

    /// The reasoning, the message, or the tool the agent is on, like the
    /// terminal's activity rows.
    @ViewBuilder
    private var activity: some View {
        let current = ZenSubAgentActivity(snapshot)
        VStack(alignment: .leading, spacing: 2) {
            switch current.phase {
            case .thinking(let paragraph):
                thinkingRow(paragraph)
            case .message(let text):
                Text(SubAgentPresentation.messagePrefix + text)
                    .font(ZenFonts.transcript)
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(3)
            case .none:
                EmptyView()
            }
            if let toolName = current.toolName {
                Text(AttributedString.zen(toolRuns(toolName)))
                    .font(ZenFonts.transcript)
                    .lineLimit(2)
                    .truncationMode(.tail)
            }
            if current.showsThinkingPlaceholder {
                thinkingRow(nil)
            }
        }
    }

    /// `🛠️ <tool>  <target>` in the tool colors, sized as the line of a tool
    /// call (``ZenToolCallView``).
    private func toolRuns(_ toolName: String) -> [ZenTextRun] {
        var runs = [
            ZenTextRun(text: ToolCallPresentation.toolIcon(for: toolName) + " ", color: palette.toolTitle),
            ZenTextRun(text: toolName, color: palette.toolTitle, isBold: true)
        ]
        if let target = snapshot.currentToolTarget.flatMap({ ZenTranscriptText.inline($0, limit: 300) }) {
            runs.append(ZenTextRun(text: "  " + target, color: palette.toolValue, font: ZenFonts.detail))
        }
        return runs
    }

    private func thinkingRow(_ paragraph: String?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(SubAgentPresentation.thinkingPlaceholder)
                .bold()
            if let paragraph {
                Text(paragraph)
                    .font(ZenFonts.detail)
                    .lineLimit(3)
            }
        }
        .font(ZenFonts.transcript)
        .foregroundStyle(palette.thinking)
    }
}

#Preview("Sub-agents") {
    ZenSubAgentsCard(overview: ChatSubAgentOverview(snapshots: ZenSubAgentPreviewData.snapshots))
        .padding()
        .frame(width: 560)
}

#Preview("Sub-agents (selectable)") {
    ZenSubAgentsCard(
        overview: ChatSubAgentOverview(snapshots: ZenSubAgentPreviewData.snapshots),
        onSelect: { _ in }
    )
    .padding()
    .frame(width: 560)
}

/// The preview fixtures: a running agent with a tool and tokens, a queued one,
/// a thinking one, and an idle one the card must leave out.
private enum ZenSubAgentPreviewData {
    static var snapshots: [DirectSubAgentRuntime.AgentSnapshot] {
        let now = Date.now
        return [
            DirectSubAgentRuntime.AgentSnapshot(
                id: "agent_1",
                taskID: "transcript-views",
                taskAttemptOrdinal: 2,
                name: "transcript-dev",
                profileName: "Developer",
                status: .running,
                pending: true,
                configuredModelID: "claude-opus",
                currentToolName: "local.exec",
                currentToolTarget: "swift build --target ZenAppTranscript",
                currentToolIsRunning: true,
                latestMetrics: DirectAgentGenerationMetrics(
                    promptTokenCount: 1_250,
                    cachedPromptTokenCount: 48_000,
                    completionTokenCount: 312
                ),
                latestOutput: nil,
                latestError: nil,
                createdAt: now.addingTimeInterval(-95),
                updatedAt: now
            ),
            DirectSubAgentRuntime.AgentSnapshot(
                id: "agent_2",
                name: "reviewer",
                profileName: "Reviewer",
                status: .queued,
                pending: true,
                latestOutput: nil,
                latestError: nil,
                createdAt: now.addingTimeInterval(-8),
                updatedAt: now
            ),
            DirectSubAgentRuntime.AgentSnapshot(
                id: "agent_3",
                name: "planner",
                status: .running,
                pending: true,
                currentActivity: "Checking the palette usage in every view.",
                currentActivityKind: .thinking,
                latestOutput: nil,
                latestError: nil,
                createdAt: now.addingTimeInterval(-20),
                updatedAt: now
            ),
            DirectSubAgentRuntime.AgentSnapshot(
                id: "agent_4",
                name: "builder",
                status: .idle,
                pending: false,
                latestOutput: "Done.",
                latestError: nil,
                createdAt: now.addingTimeInterval(-400),
                updatedAt: now.addingTimeInterval(-30)
            )
        ]
    }
}
