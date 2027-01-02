//
//  ZenStatusBar.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The one-line status bar at the bottom of the composer, under a separator,
//  as in the terminal UI's input panel: the terminal UI's status fragments,
//  in its order and colors.
//

import Foundation
import SwiftUI
import ZenAppTheme
import ZenCODECore

/// Everything the status bar shows, mirroring the state of the terminal UI's
/// `TerminalStatusBar`.
public struct ZenStatusBarState: Equatable, Sendable {
    /// A prompt is generating: the spinner and the live elapsed time show.
    public var isGenerating: Bool
    /// When the running turn started, for the live elapsed time.
    public var turnStartedAt: Date?
    /// The model in use; the model fragment (and the spinner) need it.
    public var modelID: String?
    /// The thinking selection shown after the model name.
    public var thinking: AgentThinkingSelection?
    /// The name of the selected agent, shown right before the model.
    public var agentName: String?
    /// The latest generation metrics of the session.
    public var metrics: DirectAgentGenerationMetrics?
    /// The latest context-window status.
    public var contextWindow: DirectAgentContextWindowStatus?
    /// The latest subscription usage.
    public var subscriptionUsage: DirectAgentSubscriptionUsageStatus?
    /// The git working-tree summary of the workspace.
    public var gitStatus: TerminalGitStatusSummary?
    /// The access mode of the session shown: full access shows a red dot first.
    public var localExecAccessMode: AgentLocalExecAccessMode
    /// The app's voice mode, one for every window: while it is on, its
    /// indicator follows the red dot.
    public var voice: VoiceModeSessionState
    /// Live voice follows another session than the one of the bar, which the
    /// tooltip of its indicator says.
    public var isVoiceElsewhere: Bool

    public init(
        isGenerating: Bool = false,
        turnStartedAt: Date? = nil,
        modelID: String? = nil,
        thinking: AgentThinkingSelection? = nil,
        agentName: String? = nil,
        metrics: DirectAgentGenerationMetrics? = nil,
        contextWindow: DirectAgentContextWindowStatus? = nil,
        subscriptionUsage: DirectAgentSubscriptionUsageStatus? = nil,
        gitStatus: TerminalGitStatusSummary? = nil,
        localExecAccessMode: AgentLocalExecAccessMode = .standard,
        voice: VoiceModeSessionState = .off,
        isVoiceElsewhere: Bool = false
    ) {
        self.isGenerating = isGenerating
        self.turnStartedAt = turnStartedAt
        self.modelID = modelID
        self.thinking = thinking
        self.agentName = agentName
        self.metrics = metrics
        self.contextWindow = contextWindow
        self.subscriptionUsage = subscriptionUsage
        self.gitStatus = gitStatus
        self.localExecAccessMode = localExecAccessMode
        self.voice = voice
        self.isVoiceElsewhere = isVoiceElsewhere
    }
}

/// The status line at the bottom of the composer, under a separator, as in
/// the terminal's input panel. The caller places it (the composer aligns its
/// footer with the field's text), so it has no padding of its own.
///
/// The leading side lists the terminal UI's fragments joined by
/// `ZenDotSeparator` (formatted by ``ZenStatusFormatting``): a red dot in
/// full access, the app's voice indicator while voice mode is on (`mic.fill`
/// listening, `mic.slash` paused, `waveform` reading aloud, with its tooltip,
/// which says when live voice follows another session), a
/// spinner while generating, the agent's name, model and thinking, the
/// context window with a gauge, the live elapsed time (refreshed every
/// second) or the last response duration, token counts, subscription usage,
/// and the git summary.
public struct ZenStatusBar: View {
    @Environment(\.zenPalette) private var palette
    private let state: ZenStatusBarState

    public init(state: ZenStatusBarState) {
        self.state = state
    }

    public var body: some View {
        HStack(spacing: 12) {
            if state.isGenerating, let start = state.turnStartedAt {
                TimelineView(.periodic(from: start, by: 1)) { context in
                    leading(now: context.date)
                }
            } else {
                leading(now: Date())
            }
            Spacer(minLength: 12)
        }
        .font(ZenFonts.status)
        .monospacedDigit()
        .foregroundStyle(palette.textSecondary)
        .accessibilityElement(children: .combine)
        .padding(.horizontal, 4)
    }

    private func leading(now: Date) -> some View {
        let fragments = ZenStatusFormatting.fragments(for: state, now: now)
        return HStack(spacing: 0) {
            ForEach(Array(fragments.enumerated()), id: \.element.id) { index, fragment in
                if index > 0 {
                    Text(ZenDotSeparator.text)
                }
                fragmentView(fragment)
            }
        }
        .lineLimit(1)
        .layoutPriority(1)
    }

    @ViewBuilder
    private func fragmentView(_ fragment: ZenStatusFragment) -> some View {
        switch fragment.kind {
        case .accessMode:
            styledText(fragment.runs)
                .accessibilityLabel(ZenStatusFormatting.fullAccessAccessibilityLabel)
        case .voice:
            if let indicator = fragment.voiceIndicator {
                let label = state.isVoiceElsewhere
                    ? "\(indicator.label) in another session"
                    : indicator.label
                Image(systemName: indicator.symbolName)
                    .foregroundStyle(color(for: indicator.style))
                    .help(label)
                    .accessibilityLabel(label)
            }
        case .activity:
            ProgressView()
                .progressViewStyle(.circular)
                .controlSize(.small)
                .tint(palette.accent)
                .scaleEffect(0.7)
                .frame(width: 14, height: 14)
        case .contextWindow:
            HStack(spacing: 5) {
                styledText(fragment.runs)
                if let fraction = fragment.gaugeFraction {
                    ZenContextGauge(fraction: fraction)
                }
            }
        default:
            styledText(fragment.runs)
        }
    }

    private func styledText(_ runs: [ZenStatusRun]) -> Text {
        var text = AttributedString()
        for run in runs {
            var part = AttributedString(ZenDotSeparator.widened(run.text))
            part.foregroundColor = color(for: run.style)
            text.append(part)
        }
        return Text(text)
    }

    private func color(for style: ZenStatusRun.Style) -> Color {
        switch style {
        case .plain: palette.textSecondary
        case .label: palette.textMuted
        case .fileCount: palette.fileCount
        case .fileAddition: palette.fileAddition
        case .fileDeletion: palette.fileDeletion
        case .fullAccess: palette.statusFailure
        case .voiceActive: palette.statusActive
        case .voicePaused: palette.statusInactive
        }
    }
}

/// The linear gauge next to the context-window counter.
struct ZenContextGauge: View {
    private static let size = CGSize(width: 64, height: 12)

    @Environment(\.zenPalette) private var palette
    let fraction: Double

    var body: some View {
        Capsule()
            .fill(palette.textMuted.opacity(0.35))
            .frame(width: Self.size.width, height: Self.size.height)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(palette.accentCount)
                    .frame(width: max(2, Self.size.width * fraction), height: Self.size.height)
            }
            // A fill narrower than the height would stick out of the round end.
            .clipShape(Capsule())
            .accessibilityLabel("Context window")
            .accessibilityValue("\(Int((fraction * 100).rounded())) percent")
    }
}

#Preview("Status bar – generating") {
    ZenStatusBar(state: ZenStatusBarState(
        isGenerating: true,
        turnStartedAt: Date().addingTimeInterval(-42),
        modelID: "remote-community/Qwen3-Coder-30B-A3B-Instruct-4bit",
        thinking: .high,
        agentName: "Developer",
        metrics: DirectAgentGenerationMetrics(
            promptTokenCount: 120,
            cachedPromptTokenCount: 800,
            completionTokenCount: 32
        ),
        contextWindow: DirectAgentContextWindowStatus(
            usedTokens: 35_000,
            maxTokens: 128_000,
            modelID: "Qwen3-Coder",
            isApproximate: false
        ),
        subscriptionUsage: DirectAgentSubscriptionUsageStatus(
            provider: "ChatGPT",
            dailyUsedPercent: 12,
            weeklyUsedPercent: 4.5
        ),
        gitStatus: TerminalGitStatusSummary(changedFileCount: 3, additions: 12, deletions: 4),
        voice: VoiceModeSessionState(isOn: true, isPaused: false, isSpeaking: false)
    ))
    .padding()
    .frame(width: 900)
}

#Preview("Status bar – idle") {
    ZenStatusBar(state: ZenStatusBarState(
        modelID: "openai/gpt-5",
        metrics: DirectAgentGenerationMetrics(
            promptTokenCount: 15_000,
            completionTokenCount: 20_000,
            responseDurationSeconds: 12
        )
    ))
    .padding()
    .frame(width: 700)
}
