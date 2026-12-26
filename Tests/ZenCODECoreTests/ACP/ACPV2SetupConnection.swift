//
//  ACPV2SetupConnection.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  One ACP v2 connection, as a client drives it, over a model whose turns the
//  test plays. The backend keeps the conversation as the remote ones do: the
//  prompt at once, then what each round leaves.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

/// One turn of the model. ``emit(_:)`` returns once the bridge handled the
/// event, so what it wrote is on the wire or held back.
final class ACPV2SetupTurn: Sendable {
    let prompt: String
    private let onEvent: @Sendable (DirectAgentEvent) async -> Void
    private let results: AsyncThrowingStream<String, Error>
    private let result: AsyncThrowingStream<String, Error>.Continuation
    private let windsDownByHand = Mutex(false)

    fileprivate init(prompt: String, onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void) {
        self.prompt = prompt
        self.onEvent = onEvent
        (results, result) = AsyncThrowingStream.makeStream()
    }

    func emit(_ event: DirectAgentEvent) async {
        await onEvent(event)
    }

    func finish(_ text: String) {
        result.yield(text)
        result.finish()
    }

    /// Keeps the turn open when it is cancelled, until ``finish(_:)``: a turn
    /// that winds down slowly.
    func windDownByHand() {
        windsDownByHand.withLock { $0 = true }
    }

    fileprivate func text() async throws -> String {
        let text = Task { [results] in
            for try await text in results { return text }
            throw CancellationError()
        }
        return try await withTaskCancellationHandler {
            try await text.value
        } onCancel: {
            if !windsDownByHand.withLock(\.self) {
                text.cancel()
            }
        }
    }
}

/// The conversations of one agent process, and the turns it runs.
actor ACPV2SetupBackend: InertAgentBackend {
    private var sessions: [String: AgentRuntimeSessionSnapshot] = [:]
    private let turns: AsyncStream<ACPV2SetupTurn>
    private let newTurn: AsyncStream<ACPV2SetupTurn>.Continuation

    init() {
        (turns, newTurn) = AsyncStream.makeStream()
    }

    func createSession(
        id: String,
        cwd: String,
        systemPrompt: String?,
        history: [AgentRuntimeMessage],
        cacheKey: String?,
        allowedToolNames: Set<String>?,
        thinkingSelection: AgentThinkingSelection?,
        preserveThinking: Bool
    ) {
        let separated = AgentRuntimeDynamicContext.separating(from: history)
        sessions[id] = AgentRuntimeSessionSnapshot(
            sessionID: id,
            modelID: "on-the-wire",
            workingDirectoryPath: cwd,
            systemPrompt: systemPrompt,
            dynamicContext: separated.context,
            cacheKey: cacheKey,
            history: separated.history,
            allowedToolNames: allowedToolNames,
            thinkingSelection: thinkingSelection,
            preserveThinking: preserveThinking
        )
    }

    func snapshotSession(id: String) -> AgentRuntimeSessionSnapshot? {
        sessions[id]
    }

    /// Adds what a round of the running turn leaves in the conversation.
    func record(_ messages: [AgentRuntimeMessage], sessionID: String) {
        guard let session = sessions[sessionID] else { return }
        sessions[sessionID] = session.replacingHistory(session.history + messages)
    }

    func history(_ sessionID: String) -> [AgentRuntimeMessage] {
        sessions[sessionID]?.history ?? []
    }

    func sendPrompt(
        sessionID: String,
        prompt: String,
        attachments: [AgentRuntimeAttachment],
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> DirectAgentResponse {
        record([AgentRuntimeMessage(role: .user, content: prompt, attachments: attachments)], sessionID: sessionID)
        let turn = ACPV2SetupTurn(prompt: prompt, onEvent: onEvent)
        newTurn.yield(turn)
        let text = try await turn.text()
        record([AgentRuntimeMessage(role: .assistant, content: text)], sessionID: sessionID)
        return DirectAgentResponse(text: text, stopReason: "end_turn", modelID: "test-model")
    }

    nonisolated func nextTurn() async throws -> ACPV2SetupTurn {
        for await turn in turns { return turn }
        throw CancellationError()
    }
}

/// The handling of a request, waited for as long as the test runs: the time
/// limit of a suite ends the wait, which `Task.value` alone would not.
struct ACPV2SetupHandler: Sendable {
    let task: Task<Void, Never>

    var value: Void {
        get async {
            let (end, ended) = AsyncStream.makeStream(of: Void.self)
            let watch = Task { [task] in
                await task.value
                ended.finish()
            }
            for await _ in end {}
            watch.cancel()
        }
    }
}

/// An agent process and the client connected to it.
struct ACPV2SetupConnection: Sendable {
    private final class RequestIDs: Sendable {
        let last = Mutex(0)
    }

    let bridge: ZenCODEACPBridge
    let transport = ACPWireRecordingTransport()
    let backend = ACPV2SetupBackend()
    let workspace: URL
    private let requestIDs = RequestIDs()

    /// Runs `body` with a workspace and a support directory of its own, never
    /// the real `~/.zencode`.
    static func withWorkspace(_ body: (URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("acp-v2-setup-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await AppStorageDirectory.withSupportDirectoryURL(root.appendingPathComponent("support")) {
            try await body(workspace)
        }
    }

    /// Runs `body` with one connection over a workspace of its own.
    static func run(_ body: (ACPV2SetupConnection) async throws -> Void) async throws {
        try await withWorkspace { workspace in
            let connection = try await ACPV2SetupConnection(workspace: workspace)
            try await body(connection)
            await connection.bridge.shutdown()
        }
    }

    /// The models of the process: the second one has thinking levels.
    static let models: [AgentSettingsModelManifest] = [
        AgentSettingsModelManifest(
            id: "plain",
            kind: .remoteAPI,
            modelID: "local/plain",
            provider: AgentRemoteProvider(name: "remote", baseURL: "http://127.0.0.1", modelID: "local/plain")
        ),
        AgentSettingsModelManifest(
            id: "thinker",
            kind: .remoteAPI,
            modelID: "local/thinker",
            provider: AgentRemoteProvider(name: "remote", baseURL: "http://127.0.0.1", modelID: "local/thinker"),
            thinkingOptions: [.high, .off, .medium],
            defaultThinkingSelection: .medium
        )
    ]

    init(
        workspace: URL,
        version: ACPProtocolVersion = .v2,
        capabilities: [String: Any] = [:],
        configuration: AgentConfiguration? = nil
    ) async throws {
        self.workspace = workspace
        let backend = backend
        bridge = ZenCODEACPBridge(
            configuration: try configuration ?? AgentConfiguration(
                hostedModelID: "plain",
                availableModels: Self.models,
                runMode: .acp,
                workingDirectory: workspace
            ),
            writer: ACPWriter(sink: transport.sink),
            backendFactory: { _, _ in backend }
        )
        await request("initialize", [
            "protocolVersion": version.rawValue,
            version == .v1 ? "clientCapabilities" : "capabilities": capabilities,
            "info": ["name": "client", "version": "1"]
        ])
    }

    // MARK: - Requests

    /// Sends a request and returns its id once it was answered.
    @discardableResult
    func request(_ method: String, _ params: [String: Any]) async -> Int {
        let (id, handler) = start(method, params)
        await handler.value
        return id
    }

    /// Sends a request and goes on, with the task that ends once its handler
    /// did.
    func start(_ method: String, _ params: [String: Any]) -> (id: Int, handler: ACPV2SetupHandler) {
        let (id, line) = line(method, params)
        return (id, ACPV2SetupHandler(task: Task { [bridge] in await bridge.handleLine(line) }))
    }

    /// ``start(_:_:)`` as the input loop delivers a request: its handler runs up
    /// to its first suspension before this returns, so the agent receives the
    /// requests in the order of the calls.
    func deliver(_ method: String, _ params: [String: Any]) async -> (id: Int, handler: ACPV2SetupHandler) {
        let (id, line) = line(method, params)
        return (id, ACPV2SetupHandler(task: await bridge.deliverLineForTesting(line)))
    }

    /// Lets whatever can run now run, through the actors a request goes
    /// through: work that must not have started had its chance.
    func settle() async {
        for _ in 0..<50 {
            _ = await bridge.isShutDown
            _ = await bridge.host.isShutDown
            _ = await bridge.writer.protocolVersion
            _ = await backend.history("")
            await Task.yield()
        }
    }

    private func line(_ method: String, _ params: [String: Any]) -> (id: Int, line: String) {
        let id = requestIDs.last.withLock { last in
            last += 1
            return last
        }
        let message: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
        return (id, JSONValue(jsonObject: message).compactString())
    }

    func result(_ id: Int) throws -> [String: Any] {
        try #require(transport.response(id: id)?["result"] as? [String: Any], "\(transport.response(id: id) ?? [:])")
    }

    /// The parameters of a setup request in the workspace.
    func setup(_ sessionID: String? = nil, _ extra: [String: Any] = [:]) -> [String: Any] {
        var params: [String: Any] = ["cwd": workspace.path]
        params["sessionId"] = sessionID
        return params.merging(extra) { $1 }
    }

    func newSession(_ extra: [String: Any] = [:]) async throws -> String {
        try #require(try result(await request("session/new", setup(nil, extra)))["sessionId"] as? String)
    }

    /// Sends a prompt and returns its turn, once the model runs it.
    func startPrompt(
        _ text: String,
        in sessionID: String,
        key: String? = nil
    ) async throws -> (turn: ACPV2SetupTurn, messageID: String, handler: ACPV2SetupHandler) {
        var params: [String: Any] = ["sessionId": sessionID, "prompt": [["type": "text", "text": text]]]
        params["idempotencyKey"] = key
        let (id, handler) = start("session/prompt", params)
        let turn = try await backend.nextTurn()
        return (turn, try #require(try result(id)["messageId"] as? String), handler)
    }

    /// Runs a whole prompt and returns the id of its message.
    @discardableResult
    func prompt(_ text: String, answer: String, in sessionID: String, key: String? = nil) async throws -> String {
        let (turn, messageID, handler) = try await startPrompt(text, in: sessionID, key: key)
        turn.finish(answer)
        await handler.value
        return messageID
    }

    /// Runs `prompt` as a turn of the linked Telegram chat, as its channel does;
    /// `nil` when the session is not there.
    func startTelegramTurn(_ prompt: String, in sessionID: String) async -> ACPV2SetupHandler? {
        let host = await bridge.host
        guard let slotID = await bridge.slotIDForTesting(sessionID: sessionID),
              let channel = await host.telegramChannelCreatingIfNeeded(in: slotID) else { return nil }
        _ = await bridge.setTelegramDrivingForTesting(true, sessionID: sessionID)
        return ACPV2SetupHandler(task: Task { @ChatSessionActor in
            let turn = Task { @ChatSessionActor in
                _ = try? await host.runTelegramTurn(in: slotID, prompt: prompt)
            }
            channel.activeTurnTask = turn
            await turn.value
            channel.activeTurnTask = nil
            _ = host.setActiveChannelForTesting(.primary, in: slotID)
        })
    }

    // MARK: - The wire

    /// What reached the client from the message at `index` on, one line each:
    /// the kind, the id, and what tells its content. The empty plan of a session
    /// without tasks is left out: its observer writes it from its own task.
    func trace(from index: Int = 0) -> [String] {
        transport.decodedMessages.dropFirst(index).compactMap { message in
            let params = message["params"] as? [String: Any]
            guard let update = params?["update"] as? [String: Any] else {
                if let method = message["method"] as? String { return method }
                let error = message["error"] as? [String: Any]
                return error.map { "error \(($0["code"] as? NSNumber)?.intValue ?? 0)" } ?? "result"
            }
            let kind = update["sessionUpdate"] as? String ?? "?"
            switch kind {
            case "user_message", "agent_message", "agent_thought":
                return "\(kind) \(Self.text(update["content"]))"
            case "agent_message_chunk", "agent_thought_chunk":
                return "\(kind) \(Self.text([update["content"] ?? [:]]))"
            case "tool_call_update":
                return "\(update["toolCallId"] as? String ?? "?") \(update["status"] as? String ?? "-")"
            case "plan_update":
                let entries = (update["plan"] as? [String: Any])?["entries"] as? [Any]
                return entries?.isEmpty == true ? nil : kind
            case "state_update":
                return "state \(update["state"] as? String ?? "?")"
            default:
                return kind
            }
        }
    }

    private static func text(_ content: Any?) -> String {
        (content as? [[String: Any]] ?? []).map { block in
            block["text"] as? String ?? "<\(block["type"] as? String ?? "?")>"
        }.joined(separator: "|")
    }

    /// The updates of `kind` from the message at `index` on.
    func updates(_ kind: String, from index: Int = 0) -> [[String: Any]] {
        transport.sessionUpdates(from: index).filter { $0["sessionUpdate"] as? String == kind }
    }
}

extension ZenCODEACPBridge {
    var sessionIDsForTesting: [String] {
        Array(sessions.keys)
    }

    func deliverLineForTesting(_ line: String) -> Task<Void, Never> {
        Task.immediate { await self.handleLine(line) }
    }

    /// The ids of the MCP servers the session was last provided with.
    func requestedServerIDsForTesting(sessionID: String) -> [String]? {
        sessions[sessionID].map { mcpComposition(of: $0).requestedServers.keys.sorted() }
    }

    func messageIDForTesting(idempotencyKey: String, sessionID: String) -> String? {
        sessions[sessionID]?.userMessages.messageID(forIdempotencyKey: idempotencyKey)
    }
}
