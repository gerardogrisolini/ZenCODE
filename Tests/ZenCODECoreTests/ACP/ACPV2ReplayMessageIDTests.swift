//
//  ACPV2ReplayMessageIDTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  The ids an ACP v2 replay gives the messages no prompt of the client
//  inserted: the ones of the agent, and those of another channel.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct ACPV2ReplayMessageIDTests {
    private typealias Client = ACPV2SetupConnection

    private struct Message: Equatable {
        let kind: String
        let text: String
    }

    /// Replays the session and returns its messages by kind and id, in order.
    private func replay(_ sessionID: String, on client: Client) async throws -> [(id: String, message: Message)] {
        let index = client.transport.messageCount
        _ = try client.result(await client.request(
            "session/resume", client.setup(sessionID, ["replayFrom": ["type": "start"]])
        ))
        return client.transport.sessionUpdates(from: index).compactMap { update in
            guard let kind = update["sessionUpdate"] as? String, let id = update["messageId"] as? String else { return nil }
            let text = (update["content"] as? [[String: Any]])?.first?["text"] as? String ?? ""
            return ("\(kind) \(id)", Message(kind: kind, text: text))
        }
    }

    /// The messages a replay of `history` gives, by kind and id.
    private func messages(of history: [AgentRuntimeMessage], on client: Client) async -> [String: Message] {
        let entries = await client.bridge.replayEntries(history: history, sessionID: "session", displayTexts: [:])
        return Dictionary(entries.compactMap { entry -> (String, Message)? in
            switch entry {
            case let .userText(text, id): ("user \(id)", Message(kind: "user", text: text))
            case let .thought(text, id): ("thought \(id)", Message(kind: "thought", text: text))
            case let .assistantText(text, id): ("agent \(id)", Message(kind: "agent", text: text))
            default: nil
            }
        }, uniquingKeysWith: { first, _ in first })
    }

    /// An exchange of another channel, with a call between its two messages.
    private static func exchange(_ prompt: String, _ answer: String, file: String? = nil) -> [AgentRuntimeMessage] {
        let call = file.map { file in
            [
                AgentRuntimeMessage(
                    role: .assistant,
                    content: "",
                    toolCalls: [AgentRuntimeToolCall(id: nil, name: "local.read", argumentsJSON: #"{"path":"\#(file)"}"#)]
                ),
                AgentRuntimeMessage(role: .tool, content: "text", toolName: "local.read"),
            ]
        } ?? []
        return [AgentRuntimeMessage(role: .user, content: prompt)] + call
            + [AgentRuntimeMessage(role: .assistant, content: answer, reasoningContent: "Thinking of \(prompt)")]
    }

    /// The same message has the same id in every replay, also after a restart,
    /// and an id never passes to another message: not when the conversation
    /// grows, nor when a compaction drops its beginning.
    @Test
    func anIDStaysWithItsMessage() async throws {
        try await Client.withWorkspace { workspace in
            let first = try await Client(workspace: workspace)
            let sessionID = try await first.newSession()
            try await first.prompt("Start", answer: "Ready", in: sessionID)
            await first.backend.record(
                Self.exchange("One", "Done", file: "a.txt") + Self.exchange("Two", "Done", file: "b.txt")
                    + Self.exchange("Three", "Three is ready"),
                sessionID: sessionID
            )
            let replayed = try await replay(sessionID, on: first)
            #expect(Set(replayed.map(\.id)).count == replayed.count, "an id is of one message")
            #expect(try await replay(sessionID, on: first).map(\.id) == replayed.map(\.id))
            try await first.prompt("End", answer: "Bye", in: sessionID)
            await first.bridge.shutdown()

            let next = try await Client(workspace: workspace)
            let restarted = try await replay(sessionID, on: next)
            #expect(restarted.map(\.id).starts(with: replayed.map(\.id)))

            let history = await first.backend.history(sessionID)
            let whole = await messages(of: history, on: next)
            for count in 1..<history.count {
                let compacted = await messages(of: Array(history.dropFirst(count)), on: next)
                #expect(compacted.allSatisfy { whole[$0.key] ?? $0.value == $0.value }, "\(count) dropped")
                // Only the first message can get another id, because the one
                // before it is gone.
                #expect(compacted.keys.count { whole[$0] == nil } <= 1, "\(count) dropped")
            }
            await next.bridge.shutdown()
        }
    }

    /// The `local.exec` calls of a provider that numbers its calls per turn.
    private static func calls(_ commands: [String], id: String = "call_1") -> [AgentRuntimeMessage] {
        commands.flatMap { command in
            [
                AgentRuntimeMessage(role: .user, content: "Run \(command)"),
                AgentRuntimeMessage(role: .assistant, content: "", toolCalls: [
                    AgentRuntimeToolCall(id: id, name: "local.exec", argumentsJSON: #"{"command":"\#(command)"}"#)
                ]),
                AgentRuntimeMessage(role: .tool, content: "ok", toolCallID: id, toolName: "local.exec"),
            ]
        }
    }

    private static func toolCallIDs(of history: [AgentRuntimeMessage]) -> [String: String] {
        let entries = ACPHistoryReplay.entries(
            history: history, sessionID: "session", displayTexts: [:], protocolVersion: .v2
        )
        return Dictionary(entries.compactMap { entry -> (String, String)? in
            guard case let .toolCall(call, id) = entry else { return nil }
            return (id, call.argumentsJSON)
        }, uniquingKeysWith: { first, _ in first })
    }

    /// Calls that share an id get one each, which a compaction does not pass to
    /// another call. The first one left has the id of the provider.
    @Test
    func aReusedCallIDStaysWithItsCall() {
        let history = Self.calls(["a", "b", "c", "d"])
        let whole = Self.toolCallIDs(of: history)
        #expect(whole.count == 4)
        for count in 1...3 {
            let compacted = Self.toolCallIDs(of: Array(history.dropFirst(3 * count)))
            #expect(compacted.count == 4 - count)
            for (id, arguments) in compacted where id != "call_1" {
                #expect(whole[id] == arguments)
            }
        }
    }

    /// Of the calls that share an id, the process belongs to the last command.
    @Test
    func aProcessBelongsToTheCallThatStartedIt() {
        let history = Self.calls(["a", "b"]) + [
            AgentRuntimeMessage(role: .assistant, content: "", toolCalls: [
                AgentRuntimeToolCall(id: "call_1", name: "local.read", argumentsJSON: #"{"path":"a.txt"}"#)
            ]),
            AgentRuntimeMessage(role: .tool, content: "text", toolCallID: "call_1", toolName: "local.read"),
        ]
        let entities = ACPHistoryReplay.entities(of: ACPHistoryReplay.entries(
            history: history, sessionID: "session", displayTexts: [:], protocolVersion: .v2
        ))
        let jobs = ACPHistoryReplay.backgroundJobIDs(["call_1": "job", "gone": "other"], in: entities)
        #expect(jobs.count == 1)
        guard let position = jobs.keys.first, case let .toolCall(call, _, _) = entities[position] else {
            Issue.record("No call has the process.")
            return
        }
        #expect(call.argumentsJSON == #"{"command":"b"}"#)
    }

    /// Exchanges that are all the same are still told apart, in order.
    @Test
    func equalMessagesHaveDifferentIDs() async throws {
        try await Client.run { client in
            let sessionID = try await client.newSession()
            try await client.prompt("Start", answer: "Ready", in: sessionID)
            for count in 1...3 {
                await client.backend.record(Self.exchange("Go on", "Done"), sessionID: sessionID)
                let replayed = try await replay(sessionID, on: client)
                #expect(replayed.count == 2 + 3 * count)
                #expect(Set(replayed.map(\.id)).count == replayed.count)
            }
        }
    }
}
