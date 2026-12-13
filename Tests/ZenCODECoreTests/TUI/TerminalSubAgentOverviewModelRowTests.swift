//
//  TerminalSubAgentOverviewModelRowTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 14/12/26.
//

import Foundation
import Testing
import ZenCODERuntime
@testable import ZenCODECore

/// The model row of the terminal's sub-agent section: the agent's thinking
/// level follows the model, separated by `·`, before the token counters, and
/// is left out when the agent's binding sets none.
@Suite
struct TerminalSubAgentOverviewModelRowTests {
    private static func snapshot(
        thinkingSelection: AgentThinkingSelection?,
        metrics: DirectAgentGenerationMetrics? = nil
    ) -> DirectSubAgentRuntime.AgentSnapshot {
        DirectSubAgentRuntime.AgentSnapshot(
            id: "agent_1",
            name: "dev",
            profileName: "Developer",
            status: .running,
            pending: true,
            configuredModelID: "claude-opus",
            thinkingSelection: thinkingSelection,
            latestMetrics: metrics,
            latestOutput: nil,
            latestError: nil,
            createdAt: Date(timeIntervalSince1970: 0),
            updatedAt: Date(timeIntervalSince1970: 0)
        )
    }

    /// The entry's rows without the activity, stripped of the terminal's
    /// styling.
    private static func rows(
        _ snapshot: DirectSubAgentRuntime.AgentSnapshot,
        density: TerminalSubAgentOverviewLayout.Density
    ) -> [String] {
        TerminalSubAgentOverviewLayout.entryLines(
            snapshot,
            modelTitleResolver: { _ in "Claude Opus" },
            toolPresentation: nil,
            density: density,
            includesActivity: false
        )
        .map { TerminalANSIText.stripANSI($0.text) }
    }

    @Test
    func fullRowShowsTheThinkingLevelBetweenTheModelAndTheCounters() {
        let rows = Self.rows(
            Self.snapshot(
                thinkingSelection: .xhigh,
                metrics: DirectAgentGenerationMetrics(
                    promptTokenCount: 1_250,
                    cachedPromptTokenCount: 48_000,
                    completionTokenCount: 312
                )
            ),
            density: .full
        )

        #expect(rows.contains { $0.hasPrefix("model: Claude Opus · XHigh · c:") })
    }

    @Test
    func compactRowShowsTheThinkingLevelAfterTheModel() {
        let rows = Self.rows(Self.snapshot(thinkingSelection: .high), density: .compact)

        #expect(rows.contains("agent: Developer · model: Claude Opus · High"))
    }

    @Test
    func rowWithoutAThinkingLevelKeepsTheModelAlone() {
        let rows = Self.rows(Self.snapshot(thinkingSelection: nil), density: .full)

        #expect(rows.contains("model: Claude Opus"))
        #expect(!rows.contains { $0.hasPrefix("model: Claude Opus ·") })
    }
}
