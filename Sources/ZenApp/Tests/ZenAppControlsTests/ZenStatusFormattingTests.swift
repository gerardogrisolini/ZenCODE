//
//  ZenStatusFormattingTests.swift
//  ZenApp
//
//  Parity of the status-bar formatting with `TerminalStatusBar` (the same
//  inputs and outputs as the terminal UI's tests).
//

import Foundation
import Testing
import ZenCODECore

@testable import ZenAppControls

@Suite("ZenStatusFormatting")
struct ZenStatusFormattingTests {
    // MARK: - Model


    // MARK: - Counters



    // MARK: - Throughput







    // MARK: - Usage, git




    // MARK: - Status line



    @Test("every fragment in the terminal order")
    func fullStatusLineOrder() {
        let start = Date(timeIntervalSinceReferenceDate: 10_000)
        let state = ZenStatusBarState(
            isGenerating: true,
            turnStartedAt: start,
            modelID: "mlx/Qwen3-Coder",
            thinking: .medium,
            metrics: DirectAgentGenerationMetrics(
                promptTokenCount: 120,
                completionTokenCount: 32,
                responseDurationSeconds: 99,
                throughput: DirectAgentGenerationThroughput(phase: .generation, generationTokensPerSecond: 30)
            ),
            contextWindow: DirectAgentContextWindowStatus(
                usedTokens: 32_000,
                maxTokens: 128_000,
                modelID: "Qwen3-Coder",
                isApproximate: false
            ),
            subscriptionUsage: DirectAgentSubscriptionUsageStatus(provider: "p", dailyUsedPercent: 5, weeklyUsedPercent: 50),
            gitStatus: TerminalGitStatusSummary(changedFileCount: 2, additions: 7, deletions: 1)
        )
        let now = start.addingTimeInterval(65.4)
        let fragments = ZenStatusFormatting.fragments(for: state, now: now)

        #expect(fragments.map(\.kind) == [
            .activity, .model, .contextWindow, .duration, .tokenCounts, .throughput, .subscriptionUsage, .gitStatus
        ])
        // The live elapsed time wins over the last response duration.
        #expect(
            statusLineText(for: state, now: now)
                == "Qwen3-Coder · Medium · 32.0k/128.0k · 0:01:05 · p:120 g:32 · g:30.0 tok/s · d:5.0% w:50% · 2 files +7 -1"
        )
        #expect(fragments.first { $0.kind == .contextWindow }?.gaugeFraction == 0.25)
    }








    // MARK: - Agent








}

// MARK: - Helpers

/// The text of `runs` without their styles, as the status bar draws it.
private func plainText(_ runs: [ZenStatusRun]?) -> String? {
    runs.map { $0.map(\.text).joined() }
}

/// The status line as text, like the terminal's without its escapes and
/// spinner frame: the text of every fragment that has one, joined by the
/// separator the status bar draws. The spinner and the voice indicator, which
/// the bar draws without text, are left out.
private func statusLineText(for state: ZenStatusBarState, now: Date = Date()) -> String {
    ZenStatusFormatting.fragments(for: state, now: now)
        .filter { !$0.runs.isEmpty }
        .map { $0.runs.map(\.text).joined() }
        .joined(separator: ZenStatusFormatting.separator)
}
