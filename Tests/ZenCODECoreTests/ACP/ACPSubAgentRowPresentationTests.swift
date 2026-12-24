//
//  ACPSubAgentRowPresentationTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 13/12/26.
//
//  The sub-agent rows as a projection: the limits of the activity, and what
//  snapshots that were merged, are old, or come from another backend do to a
//  row.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

struct ACPSubAgentRowPresentationTests {
    private static func snapshot(
        _ status: DirectSubAgentRuntime.Status,
        execution: UInt64,
        completed: UInt64 = 0,
        output: String? = nil,
        error: String? = nil,
        updatedAt: Date = Date()
    ) -> DirectSubAgentRuntime.AgentSnapshot {
        DirectSubAgentRuntime.AgentSnapshot(
            id: "w", name: "Worker", status: status, pending: status.isPending, latestOutput: output,
            executionRevision: execution, completedExecutionRevision: completed, latestError: error,
            createdAt: updatedAt, updatedAt: updatedAt
        )
    }

    /// Takes every update owed, as `<sessionUpdate> <row> <status> <text>…`.
    private static func drain(_ rows: inout ACPSubAgentRowPresentation) -> [String] {
        var updates: [String] = []
        while let pending = rows.takeUpdate() {
            rows.didWrite(pending, delivered: true)
            updates.append(describe(pending.update))
        }
        return updates
    }

    private static func describe(_ update: JSONValue) -> String {
        let fields = update.objectValue ?? [:]
        let texts = (fields["content"]?.arrayValue ?? []).compactMap {
            $0.objectValue?["content"]?.objectValue?["text"]?.stringValue
        }
        return (["sessionUpdate", "toolCallId", "status"].compactMap { fields[$0]?.stringValue } + texts)
            .joined(separator: " ")
    }

    // MARK: - Activity

    @Test
    func theActivityKeepsTheNewestEntriesAndSaysHowManyItDropped() throws {
        var activity = ACPSubAgentActivity()
        #expect(activity.text == nil)
        _ = activity.startTool(callID: "0", title: "local.exec sleep", commentary: nil)
        for index in 1...ACPSubAgentActivity.maximumEntries {
            _ = activity.completeTool(callID: "\(index)", title: "local.read \(index)", failure: nil)
        }
        var lines = try #require(activity.text).split(separator: "\n")
        #expect(lines.count == ACPSubAgentActivity.maximumEntries + 1)
        #expect(lines.prefix(2) == ["… 1 earlier entry", "- ✓ local.read 1"])
        // The completion of an entry that is gone adds nothing.
        let text = activity.text
        let isChanged = activity.completeTool(callID: "0", title: "local.exec sleep", failure: nil)
        #expect(!isChanged)
        #expect(activity.text == text)

        for _ in 0..<20 {
            activity.addText(String(repeating: "x", count: ACPSubAgentActivity.maximumTextLength * 2))
        }
        lines = try #require(activity.text).split(separator: "\n")
        #expect(lines.first == "… 113 earlier entries")
        #expect(lines.dropFirst().allSatisfy { $0.count <= ACPSubAgentActivity.maximumTextLength && $0.hasSuffix("x…") })
        #expect(try #require(activity.text).count <= ACPSubAgentActivity.maximumLength + 30)

        // A cut inside a code block closes it.
        activity.addText("```\n" + String(repeating: "y", count: ACPSubAgentActivity.maximumTextLength))
        #expect(activity.text?.hasSuffix("y…\n```") == true)
    }

    // MARK: - Snapshots

    @Test
    func anExecutionIsQueuedThenRunsThenEndsAndNothingFollows() {
        var rows = ACPSubAgentRowPresentation()
        _ = rows.apply([Self.snapshot(.queued, execution: 0)], isComplete: true)
        #expect(Self.drain(&rows) == ["tool_call acp:work:w:1 pending"])
        let running = Self.snapshot(.running, execution: 1)
        _ = rows.apply([running], isComplete: true)
        #expect(Self.drain(&rows) == ["tool_call_update acp:work:w:1 in_progress"])
        _ = rows.apply([running], isComplete: true)
        #expect(!rows.hasPendingUpdates)

        // The end of an execution and the next one, merged into one snapshot.
        _ = rows.apply([Self.snapshot(.running, execution: 2, completed: 1, output: "One")], isComplete: true)
        #expect(Self.drain(&rows) == [
            "tool_call_update acp:work:w:1 completed One",
            "tool_call acp:work:w:2 in_progress",
        ])

        // An old snapshot takes nothing back, and a final row stays as it is.
        _ = rows.apply([running], isComplete: true)
        #expect(Self.drain(&rows) == [])
        let interrupted = rows.apply(
            [Self.snapshot(.closed, execution: 2, completed: 1, error: "Cancelled.")],
            isComplete: true
        )
        #expect(interrupted == ["w"])
        #expect(Self.drain(&rows) == ["tool_call_update acp:work:w:2 failed Cancelled."])
        rows.startTool(callID: "late", title: "local.read a", commentary: "Late.", agentID: "w")
        _ = rows.apply([Self.snapshot(.closed, execution: 2, completed: 1, error: "Other")], isComplete: true)
        #expect(!rows.hasPendingUpdates)
    }

    @Test
    func anUpdateThatWasNotWrittenIsBuiltAgainFromTheLatestState() throws {
        var rows = ACPSubAgentRowPresentation()
        _ = rows.apply([Self.snapshot(.running, execution: 1)], isComplete: true)
        let taken = rows.takeUpdate()
        let refused = try #require(taken)
        rows.startTool(callID: "1", title: "local.read a", commentary: nil, agentID: "w")
        rows.didWrite(refused, delivered: false)
        #expect(Self.drain(&rows) == ["tool_call acp:work:w:1 in_progress - … local.read a"])
    }

    @Test
    func anAgentOfABackendThatIsGoneIsInterrupted() {
        var rows = ACPSubAgentRowPresentation()
        // Read at a tool event, before the stream told of the agent: a stream
        // element from before its creation does not end it.
        _ = rows.apply([Self.snapshot(.running, execution: 1)], isComplete: false)
        var interrupted = rows.apply([], isComplete: true)
        #expect(interrupted == [])
        #expect(Self.drain(&rows) == ["tool_call acp:work:w:1 in_progress"])

        rows.sourceDidChange()
        interrupted = rows.apply([], isComplete: true)
        #expect(interrupted == ["w"])
        #expect(Self.drain(&rows) == ["tool_call_update acp:work:w:1 failed Interrupted."])
    }

    /// A message for an agent that does not run waits for its next row, and is
    /// written on its own when none opens.
    @Test
    func aMessageThatFindsNoRowIsNotLost() {
        let message = AgentSharedChat.Message(
            roomID: "s", sender: .init(id: AgentSharedChat.coordinatorID(for: "s"), name: "coordinator", kind: .coordinator),
            recipientIDs: ["w"], text: "Hi"
        )
        let own = JSONValue.object(["sessionUpdate": .string("agent_message_chunk")])
        let idle = Self.snapshot(.idle, execution: 1, completed: 1, output: "Done")
        for end in [Self.snapshot(.closed, execution: 1, completed: 1), Self.snapshot(.queued, execution: 1, completed: 1)] {
            var rows = ACPSubAgentRowPresentation()
            _ = rows.apply([idle], isComplete: true)
            _ = Self.drain(&rows)
            rows.place(message, text: "Hi", update: own, agentIDs: ["w"])
            rows.releaseWaitingMessages(except: ["w"])
            #expect(!rows.hasPendingUpdates)
            _ = rows.apply([end], isComplete: true)
            #expect(Self.drain(&rows) == (end.status == .closed
                ? ["agent_message_chunk"]
                : ["tool_call acp:work:w:2 pending Hi"]))
        }

        var rows = ACPSubAgentRowPresentation()
        rows.place(message, text: "Hi", update: own, agentIDs: ["w"])
        rows.releaseWaitingMessages(except: [])
        #expect(Self.drain(&rows) == ["agent_message_chunk"])
        rows.place(message, text: "Hi", update: own, agentIDs: [])
        #expect(Self.drain(&rows) == ["agent_message_chunk"])
    }

    @Test
    func anExecutionThatEndedBeforeTheIncarnationHasNoRow() {
        var rows = ACPSubAgentRowPresentation(startedAt: Date())
        let old = Date(timeIntervalSinceNow: -60)
        _ = rows.apply([Self.snapshot(.closed, execution: 3, completed: 3, output: "Old", updatedAt: old)], isComplete: true)
        #expect(!rows.hasPendingUpdates)
    }
}
