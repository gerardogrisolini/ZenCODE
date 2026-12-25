//
//  ACPV1WireIdentityTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  An ACP v1 client that does not declare `subagents` receives what it did before
//  sub-agents had sessions of their own: every message of a whole conversation,
//  compared with the wire that the code of then wrote for the same one.
//
//  `Fixtures/acp-v1-<script>.jsonl` is that wire, recorded from commit 052648076,
//  one message per line. Only what differs from one run to the next is replaced:
//  the random ids, each by its order of appearance, the times, the folder of the
//  test, and the version of ZenCODE. The members of an object are sorted, because
//  the encoder writes them in an order of its own at every launch. Whoever changes
//  what every v1 client reads, a new command for instance, changes these files with
//  it, by hand.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct ACPV1WireIdentityTests {
    /// A conversation with sub-agents. Each one works already when the session begins
    /// to follow them, and every step waits for the one before it, so the wire has
    /// one order.
    enum Script: String, CaseIterable {
        /// An agent that works, writes, asks, and answers; then the session is
        /// loaded, resumed, closed, and loaded from what was saved.
        case work
        /// An agent that fails, and a cancellation of the session.
        case failure
        /// An agent that is closed while it works.
        case closing
        /// An agent that goes on after the prompt that started it, and a session that
        /// closes while it waits for a permission.
        case ending
        /// Sessions whose ids look like the one of a sub-agent.
        case ids
    }

    /// What a client says when it does not read sub-agents as sessions.
    private static let undeclared: [(name: String, capability: JSONValue?)] = [
        ("absent", nil), ("null", .null), ("true", .bool(true)), ("a string", .string("yes")), ("a list", .array([])),
    ]

    @Test(arguments: Script.allCases, undeclared.map(\.name))
    func aClientThatDoesNotDeclareSubAgentsReadsWhatItAlwaysDid(script: Script, capability name: String) async throws {
        var capabilities: [String: JSONValue] = [
            "fs": .object(["readTextFile": .bool(true), "writeTextFile": .bool(true)]),
        ]
        capabilities["subagents"] = Self.undeclared.first { $0.name == name }?.capability
        let wire = try await Self.record(script, capabilities: capabilities)
        let expected = try String(contentsOf: Self.fixture(script), encoding: .utf8)
            .split(separator: "\n").map(String.init)
        for (index, line) in expected.enumerated() {
            guard index < wire.count, wire[index] != line else { continue }
            Issue.record("message \(index) is\n\(wire[index])\ninstead of\n\(line)")
            return
        }
        #expect(wire.count == expected.count, "\(wire.dropFirst(expected.count))")
    }

    private static func fixture(_ script: Script) -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/acp-v1-\(script.rawValue).jsonl")
    }

    /// The wire of `script`, one normalized message per line.
    static func record(_ script: Script, capabilities: [String: JSONValue]) async throws -> [String] {
        let lines = RecordedLines()
        try await ACPSubAgentTestSession.run(capabilities: capabilities) { session in
            let client = IdentityClient(session: session)
            try await withTaskCancellationHandler {
                await client.waitForPlan(after: 1)
                switch script {
                case .work: try await client.playWork()
                case .failure: try await client.playFailure()
                case .closing: try await client.playClosing()
                case .ending: try await client.playEnding()
                case .ids: try await client.playIDs()
                }
            } onCancel: {
                Task { await session.abandon() }
            }
            try Task.checkCancellation()
            var normalizer = WireNormalizer(folder: session.workspace.path)
            await lines.set(try session.transport.rawMessages.map { try normalizer.line(of: $0) })
        }
        return await lines.value
    }
}

private actor RecordedLines {
    private(set) var value: [String] = []

    func set(_ lines: [String]) { value = lines }
}

/// Replaces what is random in a message.
private struct WireNormalizer {
    let folder: String
    private var ids: [String: String] = [:]

    init(folder: String) {
        self.folder = folder
    }

    mutating func line(of data: Data) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let message = normalized(try JSONDecoder().decode(JSONValue.self, from: data))
        return String(decoding: try encoder.encode(message), as: UTF8.self)
    }

    private mutating func normalized(_ value: JSONValue) -> JSONValue {
        switch value {
        case let .string(text):
            return .string(normalized(text))
        case let .array(items):
            var result: [JSONValue] = []
            for item in items { result.append(normalized(item)) }
            return .array(result)
        case let .object(fields):
            var result: [String: JSONValue] = [:]
            // The ids are numbered in one order.
            for (name, value) in fields.sorted(by: { $0.key < $1.key }) {
                result[name] = normalized(value)
            }
            if fields["name"] == .string("ZenCODE"), fields["version"] != nil {
                result["version"] = .string("<version>")
            }
            return .object(result)
        default:
            return value
        }
    }

    private mutating func normalized(_ text: String) -> String {
        var text = text
            .replacingOccurrences(of: "/private\(folder)", with: "<folder>")
            .replacingOccurrences(of: folder, with: "<folder>")
            .replacing(/\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?(Z|[+-]\d\d:\d\d)/, with: "<date>")
            .replacing(/\d\d:\d\d:\d\d/, with: "<time>")
        for match in text.matches(of: /[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}/) {
            let id = String(match.output.0)
            if ids[id.lowercased()] == nil { ids[id.lowercased()] = "<id-\(ids.count + 1)>" }
        }
        for (id, name) in ids where text.localizedCaseInsensitiveContains(id) {
            text = text.replacingOccurrences(of: id, with: name, options: .caseInsensitive)
        }
        return text
    }
}

/// The requests of the agent the client answered.
private final class AnsweredRequests: Sendable {
    private let state = Mutex<Set<Int>>([])

    var ids: Set<Int> { state.withLock(\.self) }

    func insert(_ id: Int) { state.withLock { _ = $0.insert(id) } }
}

/// The client of the scripts, and what the agents do for it.
private struct IdentityClient {
    let session: ACPSubAgentTestSession

    private var transport: ACPWireRecordingTransport { session.transport }

    private static let read = presentedToolCall(
        id: "call_read", name: "local.read", argumentsObject: ["path": "Sources/App.swift"], argumentsJSON: ""
    )
    private static let edit = presentedToolCall(
        id: "call_edit", name: "local.write",
        argumentsObject: ["path": "App.swift", "content": "let a = 2\n"], argumentsJSON: ""
    )
    private static let build = presentedToolCall(
        id: "call_build", name: "local.exec", argumentsObject: ["command": "swift build"], argumentsJSON: ""
    )
    private static let push = presentedToolCall(
        id: "call_push", name: "local.exec", argumentsObject: ["command": "git push"], argumentsJSON: ""
    )
    private static let ok = DirectAgentToolResult(output: "done", summary: "done")

    private func change() -> DirectAgentToolResult {
        DirectAgentToolResult(output: "done", summary: "done", fileChanges: [OperationFileChange(
            path: session.workspace.appendingPathComponent("App.swift").path,
            oldText: "let a = 1\n", newText: "let a = 2\n"
        )])
    }

    // MARK: - Scripts

    func playWork() async throws {
        let (root, request) = try await prompt("Fix the parser", id: 10)
        await root.emit(.content("I ask a worker."))
        let worker = try await startWorker(in: root)
        await worker.emit(.thought("Where is it?"))
        await worker.emit(.content("I read the source first."))
        await worker.run(Self.read, result: Self.ok)
        await worker.run(Self.edit, result: change())
        await worker.run(Self.build, result: DirectAgentToolResult(output: "exit_code: 1\nstderr:\nboom", summary: "exit_code: 1"))
        await worker.run(presentedToolCall(
            id: "call_format", name: "local.exec", argumentsObject: ["command": "swift format"], argumentsJSON: ""
        ), result: change())

        // The files of the client.
        try await worker.inTurn {
            let files = try #require(ClientTextFileSystem.current)
            async let written: Void? = files.write?(session.workspace.appendingPathComponent("App.swift"), "let a = 3\n")
            for contents in ["let a = 2\n", "let a = 2\n", nil, "let a = 3\n"] {
                await answer(try await nextRequest("fs/"), contents.map { ["content": $0] } ?? [:])
            }
            _ = try await written
        }

        for (id, option) in [("call_push", "allow_once"), ("call_build", "reject_once")] {
            let call = id == "call_push" ? Self.push : Self.build
            await worker.emit(.toolCallStarted(call))
            let decision = try await ask(call, by: worker)
            await answer(
                try await nextRequest("session/request_permission"),
                ["outcome": ["outcome": "selected", "optionId": option]]
            )
            _ = await decision.value
            await worker.emit(.toolCallCompleted(call, option == "allow_once" ? Self.ok : DirectAgentToolResult(
                output: "Refused by the operator.", summary: "Refused", status: .permissionDenied
            )))
        }

        let agentID = try #require(worker.agentID)
        try await say("Look at the lexer.", to: .direct([agentID]), during: root)
        // The agent reads it now: it does not wake up for it.
        let chat = try await session.runtime.sharedChat
        _ = await chat.drain(roomID: session.sessionID, participantID: agentID)
        try await say("The parser is broken.", from: agentID, to: .coordinator, during: root)
        try await say("May I delete it?", from: agentID, to: .operator, during: root)
        await worker.emit(.content("All done."))
        worker.finish("All done.")
        _ = try await session.finalRow(of: worker)
        await root.emit(.content("It is fixed."))
        root.finish("It is fixed.")
        await request.value

        await send("session/load", id: 11, ["cwd": session.workspace.path, "mcpServers": [String]()])
        await send("session/resume", id: 12, ["cwd": session.workspace.path, "mcpServers": [String]()])
        await send("session/close", id: 13)
        await send("session/load", id: 14, ["cwd": session.workspace.path, "mcpServers": [String]()])
        await waitForPlan(after: 14)
        await send("session/delete", id: 15)
    }

    func playFailure() async throws {
        let (root, request) = try await prompt("Go", id: 10)
        let worker = try await startWorker(in: root)
        await worker.emit(.toolCallStarted(Self.edit))
        worker.fail(BatchBackendUnavailable(request: 1))
        try await waitForTheEnd(of: worker)
        await send("session/cancel", id: 11)
        await request.value
    }

    func playClosing() async throws {
        let (root, request) = try await prompt("Go", id: 10)
        let worker = try await startWorker(in: root)
        await worker.emit(.toolCallStarted(Self.edit))
        #expect(await session.bridge.sessionRunner.closeSubAgent(id: try #require(worker.agentID)))
        try await waitForTheEnd(of: worker)
        await worker.emit(.toolCallCompleted(Self.edit, change()))
        root.finish("Done")
        await request.value
        await send("session/close", id: 11)
    }

    func playEnding() async throws {
        let (root, request) = try await prompt("Go", id: 10)
        let worker = try await startWorker(in: root)
        await worker.run(Self.read, result: Self.ok)
        root.finish("The worker goes on.")
        await request.value
        await worker.emit(.content("Still here."))
        await worker.emit(.toolCallStarted(Self.push))
        let decision = try await ask(Self.push, by: worker)
        let id = try await nextRequest("session/request_permission")
        await send("session/close", id: 11)
        // An answer that comes too late.
        await answer(id, ["outcome": ["outcome": "selected", "optionId": "allow_once"]])
        _ = await decision.value
    }

    func playIDs() async throws {
        let agentID = "agent_0c0c0c0c-1111-2222-3333-444444444444"
        let unknown: [String: any Sendable] = ["sessionId": "\(session.sessionID)#\(agentID)"]
        let opened = unknown.merging([
            "cwd": session.workspace.path, "mcpServers": [String](),
            "history": [["role": "user", "content": "Hello"], ["role": "assistant", "content": "Hi"]],
        ]) { $1 }
        for (offset, method) in [
            "session/prompt", "session/cancel", "session/close", "session/delete", "session/load", "session/resume",
            "session/set_mode", "session/set_config_option", "_zencode/session/set_model", "session/unknown",
        ].enumerated() {
            await send(method, id: 20 + offset, unknown.merging(["prompt": [["type": "text", "text": "Hi"]]]) { $1 })
        }
        await send("session/load", id: 40, opened)
        await waitForPlan(after: 40)
        let (root, request) = try await prompt("Hi", id: 41, sessionID: "\(session.sessionID)#\(agentID)")
        await root.run(Self.read, result: Self.ok)
        root.finish("Hi")
        await request.value
        await send("session/set_mode", id: 42, unknown.merging(["modeId": "default"]) { $1 })
        await send("session/cancel", id: 43, unknown)
        await send("session/resume", id: 44, opened)
        await send("session/close", id: 45, unknown)
    }

    // MARK: - The client

    /// Sends a request about the session, or about the one `params` names, and
    /// returns once it is answered.
    private func send(_ method: String, id: Int, _ params: [String: any Sendable] = [:]) async {
        await session.bridge.handleMessage([
            "jsonrpc": "2.0", "id": id, "method": method,
            "params": params.merging(["sessionId": session.sessionID]) { given, _ in given },
        ])
    }

    private func prompt(
        _ text: String, id: Int, sessionID: String? = nil
    ) async throws -> (turn: PlayedTurn, request: Task<Void, Never>) {
        let request = Task { [sessionID = sessionID ?? session.sessionID] in
            await send("session/prompt", id: id, [
                "sessionId": sessionID, "prompt": [["type": "text", "text": text]],
            ])
        }
        return (try await session.nextRootTurn(), request)
    }

    /// Creates an agent in a turn of the session's own, and returns once the session
    /// follows it and its row is there: from then on nothing opens another one.
    private func startWorker(in root: PlayedTurn) async throws -> PlayedTurn {
        let worker = try await root.inTurn { try await session.startAgent("Worker") }
        let epoch = await session.bridge.sessionEpochForTesting(sessionID: session.sessionID)
        await session.bridge.ensureSubAgentObserver(sessionID: session.sessionID, epoch: epoch)
        await transport.wait { session.rows()[session.rowID(of: worker)] != nil }
        return worker
    }

    /// Waits for the next request of the agent whose method starts with `method`.
    private func nextRequest(_ method: String) async throws -> Int {
        func request() -> Int? {
            transport.decodedMessages.filter { ($0["method"] as? String)?.hasPrefix(method) == true }
                .compactMap { ($0["id"] as? NSNumber)?.intValue }
                .first { !answered.ids.contains($0) }
        }
        await transport.wait { request() != nil }
        return try #require(request())
    }

    private func answer(_ id: Int, _ result: [String: any Sendable]) async {
        answered.insert(id)
        await session.bridge.handleMessage(["jsonrpc": "2.0", "id": id, "result": result])
    }

    /// Waits for the plan of the session that the answer `id` opened, which its
    /// own observer writes.
    func waitForPlan(after id: Int) async {
        await transport.wait {
            let wire = transport.decodedMessages
            guard let answer = wire.firstIndex(where: { ($0["id"] as? NSNumber)?.intValue == id }) else { return false }
            return wire[answer...].contains { message in
                ((message["params"] as? [String: Any])?["update"] as? [String: Any])?["sessionUpdate"] as? String == "plan"
            }
        }
    }

    /// Waits until the row of the agent and the one of its edit are final.
    private func waitForTheEnd(of worker: PlayedTurn) async throws {
        _ = try await session.finalRow(of: worker)
        await transport.wait { session.rows()["acp:tool:\(worker.agentID ?? ""):call_edit"]?.isFinal == true }
    }

    private let answered = AnsweredRequests()

    /// Asks the permission of `call` as a tool of `agent` does.
    private func ask(_ call: DirectAgentToolCall, by agent: PlayedTurn) async throws -> Task<ChatConsentDecision?, Never> {
        let bridge = session.bridge
        let host = await ACPConsentHost(writer: bridge.writer, presentation: bridge.permissionPresentation())
        let request = AgentToolAuthorizationRequest(
            sessionID: "child", toolCallID: call.id, toolName: call.name, title: "Run it", kind: "execute",
            command: "git push", workingDirectory: session.workspace.path,
            delegatedIdentity: .init(agentID: try #require(agent.agentID), rootSessionID: session.sessionID)
        ).namingDelegatedAgent("Worker")
        return agent.runTool { await host.requestToolConsent(request) }
    }

    /// Sends a message in the room and waits until the client can read it.
    private func say(
        _ text: String, from senderID: String? = nil, to destination: AgentSharedChat.Destination, during root: PlayedTurn
    ) async throws {
        try await session.send(text, from: senderID, to: destination)
        let epoch = await session.bridge.sessionEpochForTesting(sessionID: session.sessionID)
        await session.bridge.presentSharedChatMessages(sessionID: session.sessionID, epoch: epoch)
        await transport.wait {
            transport.rawMessages.contains { String(decoding: $0, as: UTF8.self).contains(text) }
        }
        await root.run(presentedToolCall(
            id: "call_\(transport.messageCount)", name: "agent.list", argumentsObject: [:], argumentsJSON: "{}"
        ), result: Self.ok)
    }
}
