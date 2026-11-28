//
//  ACPSessionReplayCharacterizationTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 01/11/26.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODECore

/// The exact wire of `session/load`'s history replay
/// (``ZenCODEACPBridge/replaySessionHistory(_:)``), pinned on a history with
/// every element a runtime history holds: prompts, a blank prompt with
/// attachments, blocks with and without reasoning, a block of blank text,
/// tool calls with and without an id and their results, a failed result, and
/// the transcript's truncation marker. The text chunks are the golden captured
/// from the replay that walked the runtime messages, before the replay
/// rendered the log entries rebuilt from them
/// (``ChatTurnEntry/kinds(fromTranscript:)``): their text and `messageId` are
/// unchanged. Between them are now the tool calls with their results, and
/// after the text of a prompt the images it holds.
@Suite(.serialized)
struct ACPSessionReplayCharacterizationTests {
    /// The workspace the replayed tool locations resolve against. Nothing is
    /// read there: the replay touches no file.
    static let workingDirectoryPath = "/acp-replay/workspace"

    @Test
    func replayingAHistoryPutsTheSameMessagesOnTheWire() async throws {
        let wire = ReplayWire()
        let bridge = try Self.makeBridge(wire: wire)
        let sessionID = "acp-replay-characterization"

        await bridge.replaySessionHistory(AgentRuntimeSessionSnapshot(
            sessionID: sessionID,
            modelID: "replay-model",
            workingDirectoryPath: Self.workingDirectoryPath,
            systemPrompt: nil,
            cacheKey: nil,
            history: Self.history,
            allowedToolNames: nil,
            thinkingSelection: nil,
            preserveThinking: false
        ))

        let messages = try wire.messages()
        let golden = try Self.golden(sessionID: sessionID)
        #expect(messages.count == golden.count)
        for (index, (message, expected)) in zip(messages, golden).enumerated() {
            #expect(message == expected, "Message \(index)")
        }
    }

    /// Every replayed entry is a message with a `messageId`, derived from the
    /// session id and the position of the entry in the rebuilt log: the same
    /// history gives the same ids at every replay (even in another bridge,
    /// as after a restart), and no two entries of one replay share an id; the
    /// images of a prompt share its id. A tool call keeps its own id, and its
    /// result has the same one.
    @Test
    func replayingTheSameHistoryAgainGivesTheSameMessageIDs() async throws {
        let sessionID = "acp-replay-stable-ids"
        func replayedIDs(_ history: [AgentRuntimeMessage]) async throws -> (messages: [String], toolCalls: [String]) {
            let wire = ReplayWire()
            let bridge = try Self.makeBridge(wire: wire)
            await bridge.replaySessionHistory(AgentRuntimeSessionSnapshot(
                sessionID: sessionID,
                modelID: "replay-model",
                workingDirectoryPath: Self.workingDirectoryPath,
                systemPrompt: nil,
                cacheKey: nil,
                history: history,
                allowedToolNames: nil,
                thinkingSelection: nil,
                preserveThinking: false
            ))
            var messages: [String] = []
            var toolCalls: [String] = []
            for message in try wire.messages() {
                let update = try #require(message.objectValue?["params"]?.objectValue?["update"]?.objectValue)
                if let toolCallID = update["toolCallId"]?.stringValue {
                    #expect(update["messageId"] == nil)
                    toolCalls.append(toolCallID)
                } else {
                    messages.append(try #require(update["messageId"]?.stringValue))
                }
            }
            return (messages, toolCalls)
        }

        let first = try await replayedIDs(Self.history)
        let second = try await replayedIDs(Self.history)
        // Ten entries, two of them prompts with an image each.
        #expect(first.messages.count == 12)
        #expect(Set(first.messages).count == 10)
        #expect(first.messages == second.messages)
        #expect(first.toolCalls == second.toolCalls)
        // Not the id of a live message (a UUID): derived from the session.
        #expect(first.messages.allSatisfy { $0.hasPrefix("\(sessionID)#") })
        // The calls keep the ids they had; the one without an id has the
        // rebuild's, from its position in the history.
        #expect(first.toolCalls == [
            "call-1", "restored-tool-2-1", "call-1", "restored-tool-2-1",
            "call-orphan", "call-orphan", "call-2", "call-2",
        ])
        // More history after the replayed one leaves the ids of the earlier
        // entries as they were.
        let longer = try await replayedIDs(Self.history + [
            AgentRuntimeMessage(role: .user, content: "And the lexer?"),
            AgentRuntimeMessage(role: .assistant, content: "Also fine."),
        ])
        #expect(longer.messages.count == first.messages.count + 2)
        #expect(Array(longer.messages.prefix(first.messages.count)) == first.messages)
        #expect(longer.toolCalls == first.toolCalls)
    }

    // MARK: - Fixture

    /// A history with every element a runtime history holds, oldest first.
    static let history: [AgentRuntimeMessage] = [
        // The transcript's truncation marker (`ChatSessionController`).
        AgentRuntimeMessage(
            role: .system,
            content: "[Earlier detailed transcript omitted to keep session memory bounded.]"
        ),
        AgentRuntimeMessage(role: .user, content: "  Read the parser\n"),
        AgentRuntimeMessage(
            role: .assistant,
            content: "\nI will read it.  ",
            reasoningContent: "  The parser is in Sources.  ",
            toolCalls: [
                AgentRuntimeToolCall(id: "call-1", name: "local.read", argumentsJSON: #"{"path":"Parser.swift"}"#),
                AgentRuntimeToolCall(id: nil, name: "local.ls", argumentsJSON: "{}"),
            ]
        ),
        AgentRuntimeMessage(role: .tool, content: "struct Parser {}\n", toolCallID: "call-1", toolName: "local.read"),
        AgentRuntimeMessage(role: .tool, content: "", toolName: "local.ls"),
        AgentRuntimeMessage(
            role: .tool,
            content: "permission denied",
            toolCallID: "call-orphan",
            toolName: "local.exec",
            toolResultIsError: true
        ),
        AgentRuntimeMessage(role: .assistant, content: "   ", reasoningContent: "Only a thought."),
        AgentRuntimeMessage(role: .assistant, content: "The parser is fine."),
        AgentRuntimeMessage(
            role: .user,
            content: "",
            attachments: [AgentRuntimeAttachment(kind: .image, data: Data([0x89]), contentType: "image/png", originalFilename: "screen.png")]
        ),
        AgentRuntimeMessage(role: .assistant, content: "I see a screenshot.", reasoningContent: "   "),
        AgentRuntimeMessage(role: .user, content: "   "),
        AgentRuntimeMessage(
            role: .user,
            content: "Compare with this",
            attachments: [AgentRuntimeAttachment(kind: .image, data: Data([0x89]), contentType: "image/png", originalFilename: "other.png")]
        ),
        AgentRuntimeMessage(
            role: .assistant,
            content: "",
            toolCalls: [AgentRuntimeToolCall(id: "call-2", name: "local.read", argumentsJSON: "{}")]
        ),
        AgentRuntimeMessage(role: .tool, content: "same", toolCallID: "call-2", toolName: "local.read"),
        AgentRuntimeMessage(role: .assistant, content: "They match.\n\n", reasoningContent: "Compared."),
    ]

    /// The wire the replay writes for ``history``, one JSON-RPC message per
    /// line, compared with the wire by JSON value: each line is parsed, so
    /// that neither key order nor escaping (`\/`, a tab) tells two equal
    /// messages apart. A text is escaped by the JSON encoder. The text chunks
    /// are the lines the replay wrote before it replayed tool calls and
    /// images, unchanged.
    static func golden(sessionID: String) throws -> [JSONValue] {
        func literal(_ text: String) throws -> String {
            String(decoding: try JSONEncoder().encode(text), as: UTF8.self)
        }
        func line(_ text: String) throws -> JSONValue {
            try #require(ReplayWire.jsonValue(Data(text.utf8)), "Not JSON: \(text)")
        }
        func update(_ kind: String, _ text: String, _ index: Int) throws -> JSONValue {
            try line(#"{"jsonrpc":"2.0","method":"session\/update","params":{"sessionId":"#
                + (try literal(sessionID))
                + #","update":{"content":{"text":"#
                + (try literal(text))
                + #","type":"text"},"messageId":"#
                + (try literal("\(sessionID)#replay-\(index)"))
                + #","sessionUpdate":"#
                + (try literal(kind))
                + #"}}}"#)
        }
        func notification(_ update: [String: JSONValue]) -> JSONValue {
            .object([
                "jsonrpc": .string("2.0"),
                "method": .string("session/update"),
                "params": .object(["sessionId": .string(sessionID), "update": .object(update)]),
            ])
        }
        func image(_ base64: String, _ mimeType: String, _ index: Int) -> JSONValue {
            notification([
                "sessionUpdate": .string("user_message_chunk"),
                "content": .object([
                    "type": .string("image"),
                    "mimeType": .string(mimeType),
                    "data": .string(base64),
                ]),
                "messageId": .string("\(sessionID)#replay-\(index)"),
            ])
        }
        func text(_ text: String) -> JSONValue {
            .object(["type": .string("content"), "content": .object(["type": .string("text"), "text": .string(text)])])
        }
        func locations(_ paths: [String]) -> JSONValue {
            .array(paths.map { .object(["path": .string($0)]) })
        }
        // The `tool_call` a live turn writes: pending, titled after the tool
        // and its target, with the tool and its arguments as content.
        func toolCall(
            _ id: String,
            name: String,
            title: String,
            kind: String,
            rawInput: [String: JSONValue],
            arguments: String,
            locations paths: [String]
        ) -> JSONValue {
            notification([
                "sessionUpdate": .string("tool_call"),
                "toolCallId": .string(id),
                "title": .string(title),
                "name": .string(name),
                "kind": .string(kind),
                "status": .string("pending"),
                "rawInput": .object(rawInput),
                "locations": locations(paths),
                "content": .array([text("Tool: \(name)\n\(arguments)")]),
            ])
        }
        // The completing `tool_call_update`: the final status, the tool and
        // its arguments again, then the output when it is not blank.
        func completion(
            _ id: String,
            name: String,
            kind: String,
            status: String,
            arguments: String,
            output: String?,
            locations paths: [String]
        ) -> JSONValue {
            notification([
                "sessionUpdate": .string("tool_call_update"),
                "toolCallId": .string(id),
                "kind": .string(kind),
                "status": .string(status),
                "locations": locations(paths),
                "content": .array([text("Tool: \(name)\n\(arguments)")] + (output.map { [text($0)] } ?? [])),
            ])
        }
        let parser = "\(workingDirectoryPath)/Parser.swift"
        // A restored call has no presentation (runtime descriptor metadata a
        // history does not keep), so its ACP kind is `other`.
        // The index is the position of the entry in the rebuilt log (the
        // entries of tool calls and the blank prompt take indexes too).
        return [
            try update("user_message_chunk", "Read the parser", 0),
            try update("agent_thought_chunk", "The parser is in Sources.", 1),
            try update("agent_message_chunk", "I will read it.", 2),
            toolCall(
                "call-1", name: "local.read", title: "local.read Parser.swift", kind: "other",
                rawInput: ["path": .string("Parser.swift")], arguments: "Arguments:\n  path: Parser.swift",
                locations: [parser]
            ),
            toolCall(
                "restored-tool-2-1", name: "local.ls", title: "local.ls", kind: "other",
                rawInput: [:], arguments: "Arguments: none", locations: []
            ),
            completion(
                "call-1", name: "local.read", kind: "other", status: "completed",
                arguments: "Arguments:\n  path: Parser.swift", output: "struct Parser {}\n", locations: [parser]
            ),
            completion(
                "restored-tool-2-1", name: "local.ls", kind: "other", status: "completed",
                arguments: "Arguments: none", output: nil, locations: []
            ),
            // A result whose call the history does not hold is announced by a
            // call of its own.
            toolCall(
                "call-orphan", name: "local.exec", title: "local.exec", kind: "other",
                rawInput: [:], arguments: "Arguments: none", locations: []
            ),
            completion(
                "call-orphan", name: "local.exec", kind: "other", status: "failed",
                arguments: "Arguments: none", output: "permission denied", locations: []
            ),
            try update("agent_thought_chunk", "Only a thought.", 9),
            try update("agent_message_chunk", "The parser is fine.", 10),
            try update("user_message_chunk", "Analyze the attached media.", 11),
            image("iQ==", "image/png", 11),
            try update("agent_message_chunk", "I see a screenshot.", 12),
            try update("user_message_chunk", "Compare with this", 14),
            image("iQ==", "image/png", 14),
            toolCall(
                "call-2", name: "local.read", title: "local.read", kind: "other",
                rawInput: [:], arguments: "Arguments: none", locations: []
            ),
            completion(
                "call-2", name: "local.read", kind: "other", status: "completed",
                arguments: "Arguments: none", output: "same", locations: []
            ),
            try update("agent_thought_chunk", "Compared.", 17),
            try update("agent_message_chunk", "They match.", 18),
        ]
    }

    private static func makeBridge(wire: ReplayWire) throws -> ZenCODEACPBridge {
        let workingDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("acp-replay-\(UUID().uuidString)", isDirectory: true)
        let configuration = try AgentConfiguration(
            hostedModelID: "replay-model",
            availableAgents: AgentProfileStore.defaultProfiles(),
            availableModels: [
                AgentSettingsModelManifest(id: "replay-model", kind: .remoteAPI, modelID: "local/replay-model"),
            ],
            runMode: .acp,
            workingDirectory: workingDirectory,
            appMode: false
        )
        return ZenCODEACPBridge(configuration: configuration, writer: ACPWriter(sink: wire.sink))
    }
}

/// The messages the bridge writes, each parsed as a JSON value: the writer
/// encodes dictionaries in no fixed key order, so the comparison by value is
/// the exact one that holds across processes.
private final class ReplayWire: Sendable {
    private let storage = Mutex<[Data]>([])

    var sink: ACPWriter.Sink {
        { [self] data in
            storage.withLock { $0.append(data) }
        }
    }

    func messages() throws -> [JSONValue] {
        try storage.withLock { $0 }.map { data in
            try #require(Self.jsonValue(data), "Not JSON: \(String(decoding: data, as: UTF8.self))")
        }
    }

    static func jsonValue(_ data: Data) -> JSONValue? {
        try? JSONDecoder().decode(JSONValue.self, from: data)
    }
}
