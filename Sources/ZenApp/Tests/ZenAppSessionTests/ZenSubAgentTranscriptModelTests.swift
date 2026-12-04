//
//  ZenSubAgentTranscriptModelTests.swift
//  ZenAppSessionTests
//
//  The projection of a sub-agent transcript and the model of a sub-agent tab
//  over a scripted source and a sleep the test releases, with the fixtures
//  they share.
//

import Foundation
import Synchronization
import Testing
import ToolCore
import ZenCODECore
@testable import ZenAppSession

private func call(_ id: String, _ name: String = "local.exec") -> DirectAgentToolCall {
    DirectAgentToolCall(id: id, name: name, argumentsObject: [:], argumentsJSON: "{}")
}

private func result(_ output: String) -> DirectAgentToolResult {
    DirectAgentToolResult(output: output, summary: output)
}

private func transcript(
    _ kinds: [ChatTurnEntry.Kind],
    agentID: String = "agent-1"
) -> ChatSubAgentTranscript {
    ChatSubAgentTranscript(agentID: agentID, kinds: kinds)
}

private let brief = ChatTurnEntry.Kind.userPrompt(text: "Brief", attachments: [], origin: .unknown)

@Suite("Sub-agent transcript projection")
struct ZenSubAgentTranscriptProjectionTests {
    @Test("One row per kind with stable ids; results merge into their call; prompts start turns; phases add no row")
    func projectsTheKinds() {
        let kinds: [ChatTurnEntry.Kind] = [
            brief,
            .thought("Planning the read"),
            .assistantText("Reading."),
            .toolCallStarted(call("a")),
            .toolCallStarted(call("b", "local.read")),
            .toolCallCompleted(call("b", "local.read"), result: result("B")),
            .toolCallCompleted(call("a"), result: result("A")),
            .turnPhase(.modelReturned),
            .userPrompt(text: "Follow-up", attachments: [], origin: .unknown),
            .assistantText("Done."),
            .toolCallStarted(call("c")),
        ]
        let items = ZenSubAgentTranscriptProjection.items(for: kinds, agentID: "agent-1")
        #expect(items.map(\.id) == [0, 1, 2, 3, 4, 8, 9, 10].map { "subagent-agent-1-\($0)" })
        #expect(items.map(\.content) == [
            .userPrompt(text: "Brief", attachments: [], origin: .unknown),
            .thought("Planning the read", isStreaming: false),
            .assistantText("Reading.", isStreaming: false),
            .toolCall(call: call("a"), result: result("A")),
            .toolCall(call: call("b", "local.read"), result: result("B")),
            .userPrompt(text: "Follow-up", attachments: [], origin: .unknown),
            .assistantText("Done.", isStreaming: false),
            // A call still running has no result.
            .toolCall(call: call("c"), result: nil),
        ])
        // Every prompt starts a turn, so a separator goes before the second.
        #expect(items.map(\.startsTurn) == [true, false, false, false, false, true, false, false])
        #expect(items.allSatisfy { $0.turnID == nil })
    }


    @Test("A growing transcript keeps the ids of its rows, and the ids name the agent")
    func idsAreStable() {
        let kinds: [ChatTurnEntry.Kind] = [
            brief,
            .assistantText("Reading."),
            .toolCallStarted(call("a")),
            .toolCallCompleted(call("a"), result: result("A")),
            .assistantText("Done."),
        ]
        let early = ZenSubAgentTranscriptProjection.items(for: Array(kinds.prefix(3)), agentID: "agent-1")
        let late = ZenSubAgentTranscriptProjection.items(for: kinds, agentID: "agent-1")
        #expect(early.map(\.id) == Array(late.map(\.id).prefix(3)))
        #expect(early[2].content == .toolCall(call: call("a"), result: nil))
        #expect(late[2].content == .toolCall(call: call("a"), result: result("A")))
        #expect(ZenSubAgentTranscriptProjection.items(for: kinds, agentID: "agent-2").first?.id == "subagent-agent-2-0")
        #expect(ZenSubAgentTranscriptProjection.rowIDPrefix(agentID: "agent-2") == "subagent-agent-2-")
        #expect(ZenSubAgentTranscriptProjection.items(for: [], agentID: "agent-1").isEmpty)
        #expect(ZenSubAgentTranscriptProjection.items(for: [.turnPhase(.started)], agentID: "agent-1").isEmpty)
    }

}

@MainActor
@Suite("Sub-agent tab model")
struct ZenSubAgentTranscriptModelTests {
    /// A short real sleep: the model never waits for the test.
    private static let quickSleep: @Sendable (Duration) async throws -> Void = { _ in
        try await Task.sleep(for: .milliseconds(1))
    }

    private func model(
        _ feed: ZenSubAgentFeed,
        snapshot: DirectSubAgentRuntime.AgentSnapshot? = nil,
        sleep: @escaping @Sendable (Duration) async throws -> Void = quickSleep
    ) -> ZenSubAgentTranscriptModel {
        ZenSubAgentTranscriptModel(
            agentID: "agent-1",
            snapshot: snapshot,
            source: feed.source,
            updateInterval: .milliseconds(500),
            resubscribeInterval: .seconds(1),
            sleep: sleep
        )
    }

    /// Lets the model's task run for a while, for the checks that nothing
    /// happens.
    private func settle() async {
        try? await Task.sleep(for: .milliseconds(80))
    }











    @Test("A tab keeps the metadata of a call and reads its output only when a detail asks for it")
    func keepsNoToolOutput() async {
        let toolCall = call("call-1")
        let kinds: [ChatTurnEntry.Kind] = [
            .toolCallStarted(toolCall),
            .toolCallCompleted(toolCall, result: result("the file contents")),
        ]
        let feed = ZenSubAgentFeed(transcript: transcript(kinds))
        feed.setToolCallOutput("the file contents", forCallID: "call-1")
        let model = model(feed, sleep: Self.quickSleep)
        model.start()
        await waitUntil("the transcript is applied") { !model.items.isEmpty }

        // The row shows the call without its output: nothing read anything yet.
        let row = model.items.compactMap { item -> DirectAgentToolResult? in
            guard case let .toolCall(_, result) = item.content else { return nil }
            return result
        }.first
        #expect(feed.toolCallDetailReads.isEmpty)
        #expect(row?.output.isEmpty == true)
        #expect(row?.status == DirectAgentToolResult.Status.completed)

        // A detail reads the call's result, and only that one.
        let detail = await model.toolCallDetail(callID: "call-1")
        #expect(detail?.output == "the file contents")
        #expect(feed.toolCallDetailReads == ["call-1"])
        #expect(await model.toolCallDetail(callID: "call-2") == nil)
        #expect(feed.toolCallDetailReads == ["call-1", "call-2"])
        model.stop()
    }

    @Test("A stream that finished is subscribed again after the interval; a session that is gone ends the model's work")
    func resubscribes() async {
        let feed = ZenSubAgentFeed(transcript: transcript([brief]), finishedStreams: 1)
        let gate = ZenSleepGate()
        let model = model(feed, sleep: gate.sleep)
        model.start()
        // The first stream finished at once (no backend yet): wait, then again.
        await waitUntil("the model waits to subscribe again") { gate.requests == [.seconds(1)] }
        #expect(feed.subscriptionCount == 1)
        gate.releaseOne()
        await waitUntil("the model subscribes again") { feed.subscriptionCount == 2 && feed.isSubscribed }

        feed.yield([agent(activity: "Back.", second: 1)])
        await waitUntil("the update is applied") { model.snapshot?.currentActivity == "Back." }
        await waitUntil("the model waits") { gate.requests.count == 2 }
        #expect(gate.requests.last == .milliseconds(500))

        // The stream ends, and the session is gone by the next subscription.
        feed.goAway()
        feed.finishStream()
        gate.releaseOne()
        await waitUntil("the model waits to subscribe again") { gate.requests.count == 3 }
        #expect(gate.requests.last == .seconds(1))
        gate.releaseOne()
        await waitUntil("the model asks once more") { feed.subscriptionCount == 3 }
        await settle()
        #expect(feed.subscriptionCount == 3)
        #expect(gate.requests.count == 3)
        #expect(model.snapshot?.currentActivity == "Back.")
        model.stop()
    }


}
