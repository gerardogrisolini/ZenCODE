//
//  ACPPresentationTestSupport.swift
//  ZenCODE
//
//  An ACP bridge over a scripted backend with one live session, and the wire
//  it writes, for the tests of what the bridge presents beyond the model's own
//  turn: the delegated agents' tool calls and the live shared chat.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

/// A backend whose turns run a script, then stream one content chunk and
/// answer. The script receives the sub-agent tool event handler the runner
/// handed to the backend and the turn's event callback, as a model turn would.
/// The backend also keeps the transcript and the participants of the session's
/// shared-chat room, which a test sets.
actor ACPPresentationBackend: AgentRuntimeBackend {
    /// What a script can use while its turn runs.
    struct Turn: Sendable {
        let sessionID: String
        let handler: DirectSubAgentToolEventHandler?
        let onEvent: @Sendable (DirectAgentEvent) async -> Void
    }

    typealias Script = @Sendable (Turn) async -> Void

    private var sessions: [String: AgentRuntimeSessionSnapshot] = [:]
    private var handler: DirectSubAgentToolEventHandler?
    private var script: Script?
    private var transcript: [AgentSharedChat.Message] = []
    private var participants: [AgentSharedChat.Participant] = []
    /// How many times the coordinator's mailbox was drained: a presentation
    /// that only reads the transcript never drains it.
    private(set) var drainCount = 0

    func setScript(_ script: Script?) {
        self.script = script
    }

    func setSharedChat(messages: [AgentSharedChat.Message], participants: [AgentSharedChat.Participant] = []) {
        transcript = messages
        self.participants = participants
    }

    func appendSharedChatMessage(_ message: AgentSharedChat.Message) {
        transcript.append(message)
    }

    /// Emits `event` through the handler, as a sub-agent outside a prompt does.
    func emit(_ event: DirectSubAgentToolEvent) async {
        await handler?(event)
    }

    func updateSubAgentToolEventHandler(_ handler: DirectSubAgentToolEventHandler?) {
        self.handler = handler
    }

    func sharedChatTranscriptMessages(rootSessionID _: String) -> [AgentSharedChat.Message] {
        transcript
    }

    func sharedChatParticipants(rootSessionID _: String) -> [AgentSharedChat.Participant] {
        participants
    }

    func drainCoordinatorSharedChatMessages(rootSessionID _: String) -> [AgentSharedChat.Message] {
        drainCount += 1
        return []
    }

    func createSession(
        id: String, cwd: String, systemPrompt: String?, history: [AgentRuntimeMessage],
        cacheKey: String?, allowedToolNames: Set<String>?, thinkingSelection: AgentThinkingSelection?,
        preserveThinking: Bool
    ) {
        sessions[id] = .init(
            sessionID: id, workingDirectoryPath: cwd, systemPrompt: systemPrompt,
            cacheKey: cacheKey, history: history, allowedToolNames: allowedToolNames,
            thinkingSelection: thinkingSelection, preserveThinking: preserveThinking
        )
    }

    func createSessionIfNeeded(
        id: String, cwd: String, systemPrompt: String?, history: [AgentRuntimeMessage],
        cacheKey: String?, allowedToolNames: Set<String>?, thinkingSelection: AgentThinkingSelection?,
        preserveThinking: Bool
    ) {
        guard sessions[id] == nil else { return }
        createSession(
            id: id, cwd: cwd, systemPrompt: systemPrompt, history: history, cacheKey: cacheKey,
            allowedToolNames: allowedToolNames, thinkingSelection: thinkingSelection,
            preserveThinking: preserveThinking
        )
    }

    func updateSessionOptions(
        id: String, systemPrompt: String?, allowedToolNames: Set<String>?,
        thinkingSelection: AgentThinkingSelection?, preserveThinking: Bool
    ) {}

    func closeSession(id: String) { sessions.removeValue(forKey: id) }
    func shutdown() async { sessions.removeAll() }
    func preloadModel(onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void) async throws -> String {
        "test-model"
    }

    func activeToolDescriptors() async -> [DirectToolDescriptor] { [] }
    func snapshotSession(id: String) -> AgentRuntimeSessionSnapshot? { sessions[id] }

    func sendPrompt(
        sessionID: String,
        prompt: String,
        attachments: [AgentRuntimeAttachment],
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> DirectAgentResponse {
        await script?(Turn(sessionID: sessionID, handler: handler, onEvent: onEvent))
        await onEvent(.content("root text"))
        return .init(text: "root text", stopReason: "end_turn", modelID: "test-model")
    }
}

/// A value a backend script sets, for the test to read afterwards.
final class ACPPresentationBox<Value: Sendable>: Sendable {
    private let storage: Mutex<Value>

    init(_ value: Value) {
        storage = Mutex(value)
    }

    func set(_ newValue: Value) {
        storage.withLock { $0 = newValue }
    }

    func get() -> Value {
        storage.withLock { $0 }
    }
}

/// The messages the bridge wrote, decoded, in order.
final class ACPPresentationWire: Sendable {
    private let storage = Mutex<[JSONValue]>([])

    var sink: ACPWriter.Sink {
        { [self] data in
            if let value = try? JSONDecoder().decode(JSONValue.self, from: data) {
                storage.withLock { $0.append(value) }
            }
        }
    }

    /// Every JSON-RPC message written, in order.
    var messages: [JSONValue] {
        storage.withLock { $0 }
    }

    /// The `session/update` payloads written so far, in order.
    func updates() -> [JSONValue] {
        messages.compactMap { message in
            guard message.objectValue?["method"] == .string("session/update") else { return nil }
            return message.objectValue?["params"]?.objectValue?["update"]
        }
    }

    /// The updates of delegated tool calls (`acp:tool:` ids), in order.
    func delegatedUpdates() -> [JSONValue] {
        updates().filter {
            $0.objectValue?["toolCallId"]?.acpStringValue?.hasPrefix("acp:tool:") == true
        }
    }

    /// The `agent_message_chunk` updates written so far, in order, without the
    /// line that names the agent, the model, and the thinking level, which the
    /// first prompt of a session opens with.
    func messageChunks() -> [JSONValue] {
        updates().filter { update in
            guard update.objectValue?["sessionUpdate"] == .string("agent_message_chunk") else { return false }
            let text = update.objectValue?["content"]?.objectValue?["text"]?.acpStringValue ?? ""
            return !(text.hasPrefix("Agent: ") && text.contains(" · Model: "))
        }
    }

    /// The text of every `agent_message_chunk`, in order.
    func messageTexts() -> [String] {
        messageChunks().compactMap { $0.objectValue?["content"]?.objectValue?["text"]?.acpStringValue }
    }

    /// The wire in order: `message:<text>` for an `agent_message_chunk`,
    /// `tool_call:<id>` and `tool_call_update:<id>:<status>` for the tool
    /// calls, `request_permission` for a permission request, `result:<stop
    /// reason>` for a prompt's reply, and the update kind of any other update.
    func timeline() -> [String] {
        messages.compactMap { message in
            let object = message.objectValue
            if object?["method"] == .string("session/request_permission") {
                return "request_permission"
            }
            if let update = object?["params"]?.objectValue?["update"]?.objectValue,
               let kind = update["sessionUpdate"]?.acpStringValue {
                let id = update["toolCallId"]?.acpStringValue ?? "-"
                switch kind {
                case "agent_message_chunk":
                    return "message:" + (update["content"]?.objectValue?["text"]?.acpStringValue ?? "")
                case "tool_call":
                    return "tool_call:\(id)"
                case "tool_call_update":
                    return "tool_call_update:\(id):\(update["status"]?.acpStringValue ?? "-")"
                default:
                    return kind
                }
            }
            if let stopReason = object?["result"]?.objectValue?["stopReason"]?.acpStringValue {
                return "result:\(stopReason)"
            }
            return nil
        }
    }

    /// The delegated wire in order: each delegated update as its kind (and its
    /// status, for a `tool_call_update`), each permission request as its
    /// method.
    func delegatedWire() -> [String] {
        messages.compactMap { message in
            let object = message.objectValue
            if object?["method"] == .string("session/request_permission") {
                return "session/request_permission"
            }
            guard object?["method"] == .string("session/update"),
                  let update = object?["params"]?.objectValue?["update"]?.objectValue,
                  update["toolCallId"]?.acpStringValue?.hasPrefix("acp:tool:") == true,
                  let kind = update["sessionUpdate"]?.acpStringValue else { return nil }
            guard kind == "tool_call_update" else { return kind }
            return "\(kind):\(update["status"]?.acpStringValue ?? "-")"
        }
    }

    /// The first `session/request_permission` written, once it is.
    func permissionRequest() async -> JSONValue? {
        for _ in 0..<4_000 {
            let request = messages.first { $0.objectValue?["method"] == .string("session/request_permission") }
            if let request { return request }
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
        return nil
    }

    /// Waits until `condition` holds for the wire, for at most `seconds`.
    func wait(seconds: Double = 10, until condition: (ACPPresentationWire) -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < deadline {
            if condition(self) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition(self)
    }

    /// The client's answer to `request`: the option `optionID`, or the
    /// cancellation ACP defines when `optionID` is `nil`.
    static func answer(_ request: JSONValue, optionID: String?) throws -> JSONValue {
        let id = try #require(request.objectValue?["id"])
        let outcome: JSONValue = if let optionID {
            .object(["outcome": .string("selected"), "optionId": .string(optionID)])
        } else {
            .object(["outcome": .string("cancelled")])
        }
        return .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "result": .object(["outcome": outcome]),
        ])
    }
}

/// An ACP bridge over an ``ACPPresentationBackend``, with one live session.
struct ACPPresentationHarness {
    let bridge: ZenCODEACPBridge
    let backend: ACPPresentationBackend
    let output: ACPPresentationWire
    let sessionID: String
    let cwd: String

    /// One `session/prompt` of the live session.
    func prompt(_ text: String = "go", id: Int = 2) async throws {
        try await bridge.prompt(id: .number(Double(id)), params: ["sessionId": sessionID, "prompt": text])
    }
}

extension ZenCODEACPBridge {
    /// The working directory of the live session `sessionID`.
    func presentationTestCWD(sessionID: String) -> String? {
        sessions[sessionID]?.cwd
    }

    /// The epoch of the live incarnation of `sessionID`.
    func presentationTestEpoch(sessionID: String) -> UInt64? {
        sessions[sessionID]?.epoch
    }
}

enum ACPPresentationFixture {
    /// Runs `body` in a fresh workspace with a throwaway support directory, so
    /// consent never reads or writes the real application state. `prepare`
    /// runs before the session starts, to set what exists before it (a
    /// message of the shared chat, for instance).
    static func withHarness(
        prepare: (ACPPresentationBackend) async -> Void = { _ in },
        _ body: (ACPPresentationHarness) async throws -> Void
    ) async throws {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("acp-presentation-\(UUID().uuidString)", isDirectory: true)
        let support = FileManager.default.temporaryDirectory
            .appendingPathComponent("acp-presentation-support-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: workspace)
            try? FileManager.default.removeItem(at: support)
        }
        try await AppStorageDirectory.withSupportDirectoryURL(support) {
            let output = ACPPresentationWire()
            let backend = ACPPresentationBackend()
            await prepare(backend)
            let configuration = try AgentConfiguration(
                hostedModelID: "test-model",
                availableModels: [.init(id: "test-model", kind: .remoteAPI, modelID: "local/test-model")],
                runMode: .acp, workingDirectory: workspace, appMode: false
            )
            let bridge = ZenCODEACPBridge(
                configuration: configuration,
                writer: ACPWriter(sink: output.sink),
                backendFactory: { _, _ in backend }
            )
            do {
                try await bridge.newSession(id: .number(1), params: ["cwd": workspace.path, "allowedTools": [String]()])
                let sessionID = try #require(await bridge.testAnySessionID())
                let cwd = try #require(await bridge.presentationTestCWD(sessionID: sessionID))
                try await body(ACPPresentationHarness(
                    bridge: bridge, backend: backend, output: output, sessionID: sessionID, cwd: cwd
                ))
            } catch {
                await bridge.shutdown()
                throw error
            }
            await bridge.shutdown()
        }
    }
}
