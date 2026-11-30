//
//  ZenSubAgentsCardTests.swift
//  ZenAppTranscriptTests
//
//  Tests of the sub-agents card of the transcript: the visible snapshots, the
//  summary, the metadata, the activity phases and the live activity.
//

import Foundation
import SwiftUI
import Testing
import ToolCore
import ZenAppTheme
import ZenCODECore

@testable import ZenAppTranscript

@Suite("Sub-agents card")
struct ZenSubAgentsCardTests {
    private let palette = ZenPalette.dark

    private func snapshot(
        id: String = "agent",
        name: String = "agent",
        profileName: String? = nil,
        taskID: String? = nil,
        taskAttemptOrdinal: Int? = nil,
        status: DirectSubAgentRuntime.Status = .running,
        configuredModelID: String? = nil,
        modelID: String? = nil,
        activity: String? = nil,
        activityKind: DirectSubAgentRuntime.ActivityKind? = nil,
        thought: String? = nil,
        toolName: String? = nil,
        toolIsRunning: Bool = false,
        metrics: DirectAgentGenerationMetrics? = nil,
        output: String? = nil
    ) -> DirectSubAgentRuntime.AgentSnapshot {
        DirectSubAgentRuntime.AgentSnapshot(
            id: id,
            taskID: taskID,
            taskAttemptOrdinal: taskAttemptOrdinal,
            name: name,
            profileName: profileName,
            status: status,
            pending: status.isPending,
            configuredModelID: configuredModelID,
            modelID: modelID,
            currentActivity: activity,
            currentActivityKind: activityKind,
            currentThought: thought,
            currentToolName: toolName,
            currentToolIsRunning: toolIsRunning,
            latestMetrics: metrics,
            latestOutput: output,
            latestError: nil,
            createdAt: .now,
            updatedAt: .now
        )
    }

    /// The metadata lines as plain text.
    private func metadata(_ snapshot: DirectSubAgentRuntime.AgentSnapshot) -> [String] {
        ZenSubAgentRow.metadataLines(for: snapshot, palette: palette).map { $0.map(\.text).joined() }
    }



    @Test("metadata shows agent, task, attempt, model, and tokens when present")
    func metadataWithEverything() {
        let lines = metadata(snapshot(
            profileName: "Builder",
            taskID: "transcript-views",
            taskAttemptOrdinal: 2,
            configuredModelID: "claude-opus",
            modelID: "claude-opus-4",
            metrics: DirectAgentGenerationMetrics(
                promptTokenCount: 1_250,
                cachedPromptTokenCount: 48_000,
                completionTokenCount: 312
            )
        ))
        #expect(lines == [
            "agent: Builder",
            "task: transcript-views  ·  attempt: 2",
            "model: claude-opus  ·  c:48.0k p:1.2k g:312"
        ])
        #expect(!lines.joined().contains("id:"))
    }





    @Test("a hidden tool is left out and does not stop the placeholder, running or not")
    func hiddenToolIsExcluded() {
        for isRunning in [true, false] {
            let hidden = ZenSubAgentActivity(snapshot(toolName: "agent.message", toolIsRunning: isRunning))
            #expect(hidden.toolName == nil)
            #expect(!hidden.toolIsRunning)
            #expect(hidden.showsThinkingPlaceholder)
        }

        let blank = ZenSubAgentActivity(snapshot(activity: "  \n ", toolName: "  ", toolIsRunning: true))
        #expect(blank.phase == .none)
        #expect(blank.toolName == nil)
        #expect(!blank.toolIsRunning)
        #expect(blank.showsThinkingPlaceholder)

        // A finished agent has no placeholder.
        #expect(!ZenSubAgentActivity(snapshot(status: .idle)).showsThinkingPlaceholder)
    }

    @Test("the live activity is the thinking block from the start of a phase")
    func liveActivityIsTheBlockFromTheStart() {
        // The phase has not streamed its reasoning yet: the same block, with no
        // text, so the tab never starts with the emoji placeholder and then
        // turns into the block.
        let starting = ZenSubAgentLiveActivity(snapshot(activityKind: .thinking))
        #expect(starting == .thinkingPlaceholder)
        #expect(starting.thoughtText == "")
        // The reasoning grows inside the block.
        let reasoning = ZenSubAgentLiveActivity(snapshot(activityKind: .thinking, thought: "Reading"))
        #expect(reasoning == .thought("Reading"))
        #expect(reasoning.thoughtText == "Reading")
        // A running tool has its row in the transcript already; a finished
        // agent has no live activity.
        #expect(ZenSubAgentLiveActivity(snapshot(
            activityKind: .thinking,
            toolName: "local.exec",
            toolIsRunning: true
        )) == .none)
        #expect(ZenSubAgentLiveActivity(snapshot(status: .idle)) == .none)
        #expect(ZenSubAgentLiveActivity(nil) == .none)
        #expect(ZenSubAgentLiveActivity(nil).thoughtText == nil)
    }

}
