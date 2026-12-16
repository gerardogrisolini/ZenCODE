//
//  StatusLine.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/12/26.
//
//  The composition of the status line the terminal UI and the macOS app show
//  under the composer: which fragments appear, in which order and under which
//  conditions, and the text of each one. The text of each metric is
//  `StatusMetricsFormatting`; the styling stays with each front-end.
//

import Foundation

/// The git working-tree summary of the status line: the changed files and
/// their added and deleted lines. The terminal's `TerminalGitStatusSummary`
/// is this type, which also reads it from a working tree.
public struct StatusLineGitSummary: Equatable, Sendable {
    package let changedFileCount: Int
    package let additions: Int
    package let deletions: Int

    public init(changedFileCount: Int, additions: Int, deletions: Int) {
        self.changedFileCount = changedFileCount
        self.additions = additions
        self.deletions = deletions
    }
}

/// Everything the status line shows.
public struct StatusLineState: Equatable, Sendable {
    /// Full access shows a dot first.
    var localExecAccessMode: AgentLocalExecAccessMode
    /// While voice mode is on, its indicator follows the full-access dot.
    var voice: VoiceModeSessionState
    /// A prompt is generating: the spinner and the live elapsed time show.
    var isProcessing: Bool
    /// The whole seconds the running request has taken so far; `nil` while
    /// its start is unknown, which shows the last response duration instead.
    var elapsedSeconds: Double?
    /// The model in use; the model fragment (and the spinner) need it.
    var modelID: String?
    /// The thinking selection shown after the model name.
    var thinking: AgentThinkingSelection?
    /// The name of the selected agent, shown right before the model.
    var agentName: String?
    /// The latest generation metrics of the session.
    var metrics: DirectAgentGenerationMetrics?
    /// The latest context-window status.
    var contextWindow: DirectAgentContextWindowStatus?
    /// The latest subscription usage.
    var subscriptionUsage: DirectAgentSubscriptionUsageStatus?
    /// The git working-tree summary of the workspace.
    var gitStatus: StatusLineGitSummary?

    public init(
        localExecAccessMode: AgentLocalExecAccessMode = .standard,
        voice: VoiceModeSessionState = .off,
        isProcessing: Bool = false,
        elapsedSeconds: Double? = nil,
        modelID: String? = nil,
        thinking: AgentThinkingSelection? = nil,
        agentName: String? = nil,
        metrics: DirectAgentGenerationMetrics? = nil,
        contextWindow: DirectAgentContextWindowStatus? = nil,
        subscriptionUsage: DirectAgentSubscriptionUsageStatus? = nil,
        gitStatus: StatusLineGitSummary? = nil
    ) {
        self.localExecAccessMode = localExecAccessMode
        self.voice = voice
        self.isProcessing = isProcessing
        self.elapsedSeconds = elapsedSeconds
        self.modelID = modelID
        self.thinking = thinking
        self.agentName = agentName
        self.metrics = metrics
        self.contextWindow = contextWindow
        self.subscriptionUsage = subscriptionUsage
        self.gitStatus = gitStatus
    }
}

/// The fragments of the status line and the text of each one.
public enum StatusLine {
    /// The separator between fragments.
    public static let separator = " · "

    /// The dot of the full-access fragment.
    static let fullAccessDot = "●"

    private static let cachedLabel = "c:"
    private static let promptLabel = "p:"
    private static let generatedLabel = "g:"

    /// The fragments of `state`, in order: the full-access dot, the voice
    /// indicator, the spinner, the agent name and the model, the context
    /// window, the live elapsed time or the last response duration, the token
    /// counts, the throughput, the subscription usage, the git summary.
    public static func fragments(for state: StatusLineState) -> [StatusLineFragment] {
        let tokensUsed = state.contextWindow?.usedTokens
            ?? state.metrics?.totalTokenCount
        var fragments: [StatusLineFragment] = []

        if state.localExecAccessMode == .fullAccess {
            fragments.append(StatusLineFragment(
                kind: .accessMode,
                runs: [StatusLineRun(fullAccessDot, style: .fullAccess)]
            ))
        }
        if let indicator = StatusLineVoiceIndicator(state.voice) {
            fragments.append(StatusLineFragment(kind: .voice, runs: [], voiceIndicator: indicator))
        }
        if state.modelID != nil, state.isProcessing {
            fragments.append(StatusLineFragment(kind: .activity, runs: []))
        }
        if let agentName = normalizedAgentName(state.agentName) {
            fragments.append(StatusLineFragment(kind: .agent, runs: [StatusLineRun(agentName)]))
        }
        if let modelID = state.modelID {
            fragments.append(StatusLineFragment(
                kind: .model,
                runs: [StatusLineRun(modelText(modelID: modelID, thinking: state.thinking))]
            ))
        }
        if tokensUsed != nil || state.contextWindow?.maxTokens != nil {
            let contextText = StatusMetricsFormatting.tokenWindowText(
                usedTokens: state.contextWindow?.usedTokens,
                metricUsedTokens: tokensUsed,
                maxTokens: state.contextWindow?.maxTokens
            )
            fragments.append(StatusLineFragment(
                kind: .contextWindow,
                runs: [StatusLineRun(contextText)],
                gaugeFraction: contextFraction(
                    usedTokens: tokensUsed,
                    maxTokens: state.contextWindow?.maxTokens
                )
            ))
        }
        if state.isProcessing, let elapsedSeconds = state.elapsedSeconds {
            fragments.append(durationFragment(elapsedSeconds))
        } else if let duration = state.metrics?.responseDurationSeconds {
            fragments.append(durationFragment(duration))
        }
        if let metrics = state.metrics,
           let runs = generationTokenCountsRuns(metrics) {
            fragments.append(StatusLineFragment(kind: .tokenCounts, runs: runs))
        }
        if let metrics = state.metrics,
           let runs = throughputRuns(metrics) {
            fragments.append(StatusLineFragment(kind: .throughput, runs: runs))
        }
        if let usage = state.subscriptionUsage,
           let runs = subscriptionUsageRuns(usage) {
            fragments.append(StatusLineFragment(kind: .subscriptionUsage, runs: runs))
        }
        if let gitStatus = state.gitStatus {
            fragments.append(StatusLineFragment(kind: .gitStatus, runs: gitStatusRuns(gitStatus)))
        }
        return fragments
    }

    /// The selected agent's name without surrounding whitespace and newlines;
    /// `nil` for no agent or a blank name.
    static func normalizedAgentName(_ agentName: String?) -> String? {
        guard let name = agentName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else {
            return nil
        }
        return name
    }

    /// The last path component of a model ID.
    public static func modelDisplayName(_ modelID: String) -> String {
        modelID
            .split(separator: "/")
            .last
            .map(String.init) ?? modelID
    }

    /// `"<model> · <thinking>"`, or the model alone without a thinking
    /// selection.
    static func modelText(
        modelID: String,
        thinking: AgentThinkingSelection?
    ) -> String {
        let modelName = modelDisplayName(modelID)
        guard let thinking else {
            return modelName
        }
        return "\(modelName) · \(thinking.displayTitle)"
    }

    private static func durationFragment(_ seconds: Double) -> StatusLineFragment {
        StatusLineFragment(
            kind: .duration,
            runs: [StatusLineRun(StatusMetricsFormatting.durationText(seconds))]
        )
    }

    /// The context-window fill fraction, clamped to 0...1.
    private static func contextFraction(usedTokens: Int?, maxTokens: Int?) -> Double? {
        guard let maxTokens, maxTokens > 0 else {
            return nil
        }
        let used = Double(usedTokens ?? 0)
        return min(max(used / Double(maxTokens), 0), 1)
    }

    /// `"N files +A -D"`.
    private static func gitStatusRuns(_ summary: StatusLineGitSummary) -> [StatusLineRun] {
        [
            StatusLineRun("\(summary.changedFileCount)", style: .fileCount),
            StatusLineRun(" files "),
            StatusLineRun("+\(summary.additions)", style: .fileAddition),
            StatusLineRun(" "),
            StatusLineRun("-\(summary.deletions)", style: .fileDeletion)
        ]
    }

    /// The cached prompt, prompt, and generated token counters the metrics
    /// have, in that order, as the status line writes them: the label (`c:`,
    /// `p:`, `g:`) and the abbreviated count. The label of the prompt and of the
    /// generated tokens is also the one of their speeds.
    package static func tokenCounters(
        _ metrics: DirectAgentGenerationMetrics
    ) -> [(label: String, value: String)] {
        let counters: [(label: String, count: Int?)] = [
            (cachedLabel, metrics.cachedPromptTokenCount),
            (promptLabel, metrics.promptTokenCount),
            (generatedLabel, metrics.completionTokenCount)
        ]
        return counters.compactMap { counter in
            counter.count.map { (counter.label, StatusMetricsFormatting.tokenCountText($0)) }
        }
    }

    /// `"c:<cached> p:<prompt> g:<generated>"` with only the known counters;
    /// `nil` when none is known.
    private static func generationTokenCountsRuns(
        _ metrics: DirectAgentGenerationMetrics
    ) -> [StatusLineRun]? {
        let fragments = tokenCounters(metrics).map { labeled($0.label, $0.value) }
        guard !fragments.isEmpty else {
            return nil
        }
        return joined(fragments, separator: " ")
    }

    /// The throughput label, a single one with the `tok/s` unit at the end.
    /// While the prompt is evaluated it shows the progress and the prefill
    /// rate once measurable (`p:1.2k/8.0k 512.0 tok/s`, `p:0/8.0k`);
    /// otherwise the known speeds (`p:512.0 g:42.1 tok/s`). `nil` without
    /// anything usable.
    private static func throughputRuns(_ metrics: DirectAgentGenerationMetrics) -> [StatusLineRun]? {
        guard let throughput = metrics.throughput else {
            return nil
        }
        let prefillRate = throughput.prefillTokensPerSecond.flatMap(StatusMetricsFormatting.throughputRateText)
        let unit = "tok/s"

        if let processed = throughput.processedTokens,
           let target = throughput.targetTokens {
            let progress = labeled(promptLabel, "\(StatusMetricsFormatting.tokenCountText(processed))/\(StatusMetricsFormatting.tokenCountText(target))")
            guard let prefillRate else {
                return progress
            }
            return progress + [StatusLineRun(" \(prefillRate) \(unit)")]
        }

        let segments: [[StatusLineRun]] = [
            prefillRate.map { labeled(promptLabel, $0) },
            throughput.generationTokensPerSecond
                .flatMap(StatusMetricsFormatting.throughputRateText)
                .map { labeled(generatedLabel, $0) }
        ].compactMap(\.self)
        guard !segments.isEmpty else {
            return nil
        }
        return joined(segments, separator: " ") + [StatusLineRun(" \(unit)")]
    }

    /// `"d:<daily> w:<weekly>"` with only the known windows; `nil` without
    /// values.
    private static func subscriptionUsageRuns(
        _ status: DirectAgentSubscriptionUsageStatus
    ) -> [StatusLineRun]? {
        guard status.hasValues else {
            return nil
        }
        let fragments: [[StatusLineRun]] = [
            status.dailyUsedPercent.map { labeled("d:", StatusMetricsFormatting.usagePercentText($0)) },
            status.weeklyUsedPercent.map { labeled("w:", StatusMetricsFormatting.usagePercentText($0)) }
        ].compactMap(\.self)
        return joined(fragments, separator: " ")
    }

    private static func labeled(_ label: String, _ value: String) -> [StatusLineRun] {
        [StatusLineRun(label, style: .label), StatusLineRun(value)]
    }

    private static func joined(_ fragments: [[StatusLineRun]], separator: String) -> [StatusLineRun] {
        var runs: [StatusLineRun] = []
        for (index, fragment) in fragments.enumerated() {
            if index > 0 {
                runs.append(StatusLineRun(separator))
            }
            runs.append(contentsOf: fragment)
        }
        return runs
    }
}
