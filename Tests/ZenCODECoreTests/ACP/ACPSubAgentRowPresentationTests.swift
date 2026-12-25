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

    /// A message the client already shows has no form of its own: it goes on
    /// waiting for the next row, and only the end of the agent drops it.
    @Test
    func aMessageTheClientShowsGoesOnlyIntoARow() {
        func message(_ text: String) -> AgentSharedChat.Message {
            AgentSharedChat.Message(
                roomID: "s", sender: .init(id: "operator", name: "operator", kind: .operator), recipientIDs: ["w"], text: text
            )
        }
        let idle = Self.snapshot(.idle, execution: 1, completed: 1, output: "Done")
        for end in [Self.snapshot(.closed, execution: 1, completed: 1), Self.snapshot(.queued, execution: 1, completed: 1)] {
            var rows = ACPSubAgentRowPresentation()
            _ = rows.apply([idle], isComplete: true)
            _ = Self.drain(&rows)
            for index in 0...AgentSharedChat.maximumMailboxMessages {
                rows.place(message("\(index)"), text: "M\(index)", update: nil, agentIDs: ["w"])
            }
            #expect(!rows.hasWaitingMessages, "none of them is to be written on its own")
            rows.releaseWaitingMessages(except: [])
            #expect(!rows.hasPendingUpdates)
            _ = rows.apply([end], isComplete: true)
            // As many as the mailbox of the agent holds: the first is gone.
            let texts = (1...AgentSharedChat.maximumMailboxMessages).map { "M\($0)" }.joined(separator: "\n\n")
            #expect(Self.drain(&rows) == (end.status == .closed ? [] : ["tool_call acp:work:w:2 pending \(texts)"]))
        }

        // An agent that cannot run any more has no next row.
        var rows = ACPSubAgentRowPresentation()
        rows.place(message("Hi"), text: "Hi", update: nil, agentIDs: [])
        #expect(!rows.hasPendingUpdates)
    }

    @Test
    func anExecutionThatEndedBeforeTheIncarnationHasNoRow() {
        var rows = ACPSubAgentRowPresentation(startedAt: Date())
        let old = Date(timeIntervalSinceNow: -60)
        _ = rows.apply([Self.snapshot(.closed, execution: 3, completed: 3, output: "Old", updatedAt: old)], isComplete: true)
        #expect(!rows.hasPendingUpdates)
    }

    // MARK: - Child sessions

    /// The row of an agent with a child session links to it in every update, and
    /// says how the execution ended; the rest is read there.
    @Test
    func aRowOfAChildSessionIsItsLinkAndItsAnswer() {
        var rows = ACPSubAgentRowPresentation()
        var contents: [JSONValue?] = []
        func drain() {
            while let pending = rows.takeUpdate() {
                rows.didWrite(pending, delivered: true)
                contents.append(pending.update.objectValue?["content"])
            }
        }
        _ = rows.apply([Self.snapshot(.running, execution: 1)], childSessionIDs: ["w": "s#w"], isComplete: true)
        drain()
        _ = rows.apply([Self.snapshot(.idle, execution: 1, completed: 1, output: "Built")], isComplete: true)
        drain()
        let link = JSONValue.object(["type": .string("session"), "sessionId": .string("s#w")])
        #expect(contents == [
            .array([link]),
            .array([link, .object([
                "type": .string("content"),
                "content": .object(["type": .string("text"), "text": .string("Built")]),
            ])]),
        ])
    }

    /// While the child session shows the execution running, no snapshot ends its
    /// row, but for its answer: the end is told by the child, with its reason.
    @Test(arguments: [
        (DirectSubAgentStreamEvent.Outcome.cancelled, "failed Turn cancelled by the operator."),
        (.failed("The model is gone."), "failed The model is gone."),
        (.failed(""), "failed Interrupted."),
        (.completed, "completed"),
    ])
    func aRowEndsWithTheChildItLinksTo(outcome: DirectSubAgentStreamEvent.Outcome, end: String) {
        var rows = ACPSubAgentRowPresentation()
        _ = rows.apply([Self.snapshot(.running, execution: 1)], isComplete: true)
        _ = Self.drain(&rows)
        // Its turn is over, and more work waits already.
        let ended = [Self.snapshot(.queued, execution: 1)]
        #expect(rows.apply(ended, runningRevisions: ["w": 1], isComplete: true).isEmpty)
        #expect(Self.drain(&rows) == ["tool_call acp:work:w:2 pending"])
        rows.endRow(ofAgent: "w", revision: 1, outcome: outcome)
        rows.endRow(ofAgent: "w", revision: 1, outcome: .completed)
        rows.endRow(ofAgent: "other", revision: 1, outcome: .completed)
        #expect(Self.drain(&rows) == ["tool_call_update acp:work:w:1 \(end)"])

        // The answer is only in the snapshot, which ends both.
        let answered = Self.snapshot(.idle, execution: 2, completed: 2, output: "Built")
        _ = rows.apply([answered], runningRevisions: ["w": 1], isComplete: true)
        #expect(Self.drain(&rows) == ["tool_call_update acp:work:w:2 completed Built"])
    }
}
