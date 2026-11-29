import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

extension DirectSubAgentRuntimeTests {

    @Test
    func delegatedToolLifecycleForwardsLosslessEventsOnly() async throws {
        let backend = CapturingSubAgentRuntimeBackend(blocksPrompts: true)
        let runtime = makeDirectSubAgentRuntime(backend: backend)
        let recorder = DirectSubAgentToolEventRecorder()
        await runtime.updateSubAgentToolEventHandler { event in
            await recorder.record(event)
        }

        _ = try await runtime.createAgents(
            arguments: [
                "name": .string("tool-worker"),
                "profile": .string("Developer"),
                "prompt": .string("Inspect the implementation")
            ],
            workingDirectory: URL(fileURLWithPath: "/tmp/ZenCODE-sub-agent-tool-events"),
            parentAllowedToolNames: nil
        )
        let agentID = try #require(await runtime.snapshots().first?.id)
        await backend.waitUntilSentPromptCount(1)
        #expect(await backend.hasSubAgentToolEventHandler())

        await runtime.recordEvent(.thought("private reasoning"), agentID: agentID)
        let toolCall = presentedToolCall(
            id: "edit-call",
            name: "local.edit",
            argumentsObject: [
                "path": "/tmp/Example.swift",
                "old": "old",
                "new": "new"
            ],
            argumentsJSON: "{}"
        )
        let result = DirectAgentToolResult(output: "Updated", summary: "Updated")
        await runtime.recordEvent(.content("  Inspecting "), agentID: agentID)
        await runtime.recordEvent(.content("the file.  "), agentID: agentID)
        await runtime.recordEvent(.toolCallStarted(toolCall), agentID: agentID)
        await runtime.recordEvent(
            .toolCallCompleted(toolCall, result),
            agentID: agentID
        )

        let events = await recorder.snapshot()
        #expect(events.count == 2)
        #expect(events.allSatisfy { $0.agentID == agentID })
        #expect(events.allSatisfy { $0.agentName == "tool-worker" })
        #expect(events.allSatisfy { $0.toolCall.id == toolCall.id })
        if events.count == 2 {
            #expect(events[0].commentary == "Inspecting the file.")
            #expect(events[1].commentary == nil)
            if case .started = events[0].lifecycle {
                // Expected lifecycle.
            } else {
                Issue.record("First delegated tool event was not started")
            }
            if case let .completed(completedResult) = events[1].lifecycle {
                #expect(completedResult.summary == result.summary)
                #expect(completedResult.output == result.output)
            } else {
                Issue.record("Second delegated tool event was not completed")
            }
        }

        await runtime.shutdown()
    }

    /// A fragment of a call the model is still writing is live presentation
    /// only: the agent keeps its activity and its timestamps, and no tool
    /// event is forwarded for it.
    @Test
    func aToolCallPreviewLeavesTheAgentAndTheDelegatedToolEventsUntouched() async throws {
        let backend = CapturingSubAgentRuntimeBackend(blocksPrompts: true)
        let runtime = makeDirectSubAgentRuntime(backend: backend)
        let recorder = DirectSubAgentToolEventRecorder()
        await runtime.updateSubAgentToolEventHandler { event in
            await recorder.record(event)
        }
        _ = try await runtime.createAgents(
            arguments: [
                "name": .string("writer"),
                "profile": .string("Developer"),
                "prompt": .string("Write the notes")
            ],
            workingDirectory: URL(fileURLWithPath: "/tmp/ZenCODE-sub-agent-tool-preview"),
            parentAllowedToolNames: nil
        )
        let agentID = try #require(await runtime.snapshots().first?.id)
        await backend.waitUntilSentPromptCount(1)
        await runtime.recordEvent(.thought("Planning the notes"), agentID: agentID)
        let before = try #require(await runtime.snapshots().first)

        let fragments: [DirectAgentToolCallPreview] = [
            .toolStarted(name: "local.write"),
            .parameterStarted(name: "path"),
            .parameterText("Notes.md"),
            .parameterEnded,
            .parameterStarted(name: "content"),
            .parameterText("# Title\n"),
            .parameterEnded,
            .ended,
        ]
        for fragment in fragments {
            await runtime.recordEvent(.toolCallPreview(fragment), agentID: agentID)
        }

        let after = try #require(await runtime.snapshots().first)
        #expect(after.currentActivity == before.currentActivity)
        #expect(after.currentActivityKind == before.currentActivityKind)
        #expect(after.currentThought == before.currentThought)
        #expect(after.currentToolName == nil)
        #expect(after.latestEventAt == before.latestEventAt)
        #expect(after.updatedAt == before.updatedAt)
        #expect(
            ChatSubAgentOverview.signature(for: [after])
                == ChatSubAgentOverview.signature(for: [before])
        )
        #expect(await recorder.snapshot().isEmpty)

        await runtime.shutdown()
    }
}

private actor DirectSubAgentToolEventRecorder {
    private var events: [DirectSubAgentToolEvent] = []

    func record(_ event: DirectSubAgentToolEvent) {
        events.append(event)
    }

    func snapshot() -> [DirectSubAgentToolEvent] {
        events
    }
}

private extension DirectSubAgentRuntime {
    /// Starts the next queued turn on the actor itself, so the non-Sendable
    /// `AgentWork` never crosses an isolation boundary.
    func startNextTurnForTesting(agentID: String) {
        _ = nextWork(for: agentID)
    }
}
