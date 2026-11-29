//
//  ZenWindowSessionTests+Part2.swift
//  ZenAppSessionTests
//
//  Part 2 of the window session tests over a scripted backend: closing during
//  a turn, the bounded queue, the status facts, the task-graph cards, the
//  sub-agent overview, and the artifacts sidebar.
//  Tests of this serialized suite run in file-name order: keep the name.
//

import Foundation
import Testing
import ToolCore
import ZenCODECore
@testable import ZenAppSession

extension ZenWindowSessionTests {
    @Test("Closing during a turn fences it: the slot ends, and the window writes nothing after")
    func closeDuringATurn() async throws {
        try await withRuntime { runtime, backend, workspace in
            let window = try await runtime.openWindow(workspace: workspace)
            await backend.hold()
            window.draft = "Long"
            window.submitDraft()
            await backend.waitUntilHeld()
            window.draft = "Queued"
            window.submitDraft()
            #expect(await eventually {
                window.transcript.contains { $0.content == .userPrompt(text: "Long", attachments: [], origin: .app) }
            })
            let transcript = window.transcript
            let status = window.status

            await window.close()
            #expect(window.isClosed)
            #expect(!window.isBusy)
            #expect(window.queuedLines.isEmpty)
            #expect(runtime.windows.isEmpty)
            // The slot is gone with its reservation.
            #expect(await runtime.sessionHost.incarnation(in: window.slotID) == nil)
            await backend.release()
            await waitUntil("the held turn ended") { await !backend.isHolding }
            try await Task.sleep(for: .milliseconds(200))
            #expect(window.transcript == transcript)
            #expect(window.status.modelID == status.modelID)
            #expect(window.liveAssistantText.isEmpty)
            #expect(await backend.prompts == ["Long"])
            // A second close does nothing.
            await window.close()
            await runtime.shutdown()
        }
    }

    @Test("The queue holds 32 prompts; one more is refused with the terminal's message and keeps the draft")
    func queueIsBounded() async throws {
        try await withRuntime { runtime, backend, workspace in
            let window = try await runtime.openWindow(workspace: workspace)
            #expect(ZenWindowSession.queueCapacity == 32)
            await backend.hold()
            window.draft = "Busy"
            window.submitDraft()
            await backend.waitUntilHeld()
            for index in 1...ZenWindowSession.queueCapacity {
                window.draft = "Queued \(index)"
                window.submitDraft()
            }
            #expect(window.queuedLines.count == 32)
            window.draft = "One too many"
            window.submitDraft()
            #expect(window.draft == "One too many")
            #expect(window.queuedLines.count == 32)
            #expect(window.transcript.last?.content == .local(
                text: "ZenCODE: prompt queue is full; wait for the current prompt to finish.",
                isFailure: true
            ))
            for line in window.queuedLines {
                window.removeQueuedLine(line.id)
            }
            await backend.release()
            #expect(await window.waitUntilIdle())
            #expect(await backend.prompts == ["Busy"])
            await runtime.shutdown()
        }
    }









    /// The sub-agent `agent-1` of the root session `root`.
    private static func overviewSubAgent(
        root: String,
        status: DirectSubAgentRuntime.Status,
        pending: Bool
    ) -> DirectSubAgentRuntime.AgentSnapshot {
        DirectSubAgentRuntime.AgentSnapshot(
            id: "agent-1",
            rootSessionID: root,
            name: "Worker",
            status: status,
            pending: pending,
            latestOutput: nil,
            latestError: nil,
            createdAt: Date(timeIntervalSince1970: 0),
            updatedAt: Date(timeIntervalSince1970: 0)
        )
    }


    /// The task-graph cards of `transcript`, in order.
    private static func taskCards(in transcript: [ZenTranscriptItem]) -> [ZenTranscriptItem] {
        transcript.filter {
            if case .taskGraph = $0.content { return true }
            return false
        }
    }

    /// The number of tasks of the card `item`; `nil` for another row.
    private static func taskCount(_ item: ZenTranscriptItem) -> Int? {
        guard case let .taskGraph(overview) = item.content else { return nil }
        return overview.graph.tasks.count
    }

    /// The index of the row with `item`'s id in `transcript`.
    private static func index(of item: ZenTranscriptItem, in transcript: [ZenTranscriptItem]) -> Int? {
        transcript.firstIndex { $0.id == item.id }
    }

    /// Presents `notice` on the reducer of `slotID`: a log row that arrives
    /// while a turn runs.
    @ChatSessionActor
    private static func present(_ notice: ChatSessionNotice, in sessionHost: ChatSessionHost, slotID: ChatSlotID) async {
        await sessionHost.reducer(in: slotID)?.presentSessionNotice(notice)
    }

    /// `true` for the notices of the shared `/artifacts`, which writes the
    /// artifact history in the transcript.
    private static func isArtifactHistoryNotice(_ content: ZenTranscriptItem.Content) -> Bool {
        guard case let .notice(notice) = content else { return false }
        switch notice {
        case .fileArtifacts, .noFileArtifacts:
            return true
        default:
            return false
        }
    }
}
