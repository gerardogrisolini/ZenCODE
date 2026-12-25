//
//  ACPSubAgentTestSession.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 13/12/26.
//
//  An ACP session over a real sub-agent runtime, whose turns the test plays by
//  hand: the root's and every sub-agent's. The client side folds the wire into
//  rows, as a client does.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

/// One turn of a model, played by the test. ``emit(_:)`` returns once the
/// runtime and the bridge handled the event, so what it wrote is on the wire.
final class PlayedTurn: Sendable {
    let agentID: String?
    let prompt: String
    private let onEvent: @Sendable (DirectAgentEvent) async -> Void
    private let results: AsyncThrowingStream<String, Error>
    private let result: AsyncThrowingStream<String, Error>.Continuation
    private let tools = Mutex<[Task<Void, Never>]>([])
    private let windsDownByHand = Mutex(false)

    init(agentID: String?, prompt: String, onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void) {
        self.agentID = agentID
        self.prompt = prompt
        self.onEvent = onEvent
        (results, result) = AsyncThrowingStream.makeStream()
    }

    func emit(_ event: DirectAgentEvent) async {
        await onEvent(event)
    }

    /// Starts and completes `toolCall`.
    func run(_ toolCall: DirectAgentToolCall, result: DirectAgentToolResult) async {
        await emit(.toolCallStarted(toolCall))
        await emit(.toolCallCompleted(toolCall, result))
    }

    func finish(_ text: String) {
        result.yield(text)
        result.finish()
    }

    func fail(_ error: Error) {
        result.finish(throwing: error)
    }

    /// Runs `body` as the runtime runs a tool: a cancelled turn cancels it, and
    /// waits for it to return before it ends.
    func runTool<Value: Sendable>(_ body: @escaping @Sendable () async -> Value) -> Task<Value, Never> {
        let tool = Task { await body() }
        tools.withLock { tools in
            tools.append(Task {
                await withTaskCancellationHandler { _ = await tool.value } onCancel: { tool.cancel() }
            })
        }
        return tool
    }

    /// Keeps the turn open when it is cancelled, until ``finish(_:)`` or
    /// ``fail(_:)``: a turn that winds down slowly.
    func windDownByHand() {
        windsDownByHand.withLock { $0 = true }
    }

    fileprivate func response() async throws -> DirectAgentResponse {
        let response = Task {
            for try await text in results {
                return DirectAgentResponse(text: text, stopReason: "end_turn", modelID: "test-model")
            }
            throw CancellationError()
        }
        do {
            return try await withTaskCancellationHandler {
                try await response.value
            } onCancel: {
                if !windsDownByHand.withLock(\.self) {
                    response.cancel()
                }
            }
        } catch {
            let tools = tools.withLock(\.self)
            tools.forEach { $0.cancel() }
            for tool in tools { await tool.value }
            throw error
        }
    }
}

private final class PlayedTurns: Sendable {
    private let stream: AsyncStream<PlayedTurn>
    private let sink: AsyncStream<PlayedTurn>.Continuation
    private let turns = Mutex<[PlayedTurn]>([])

    init() {
        (stream, sink) = AsyncStream.makeStream()
    }

    func play(_ turn: PlayedTurn) async throws -> DirectAgentResponse {
        turns.withLock { $0.append(turn) }
        sink.yield(turn)
        return try await turn.response()
    }

    func next() async throws -> PlayedTurn {
        for await turn in stream { return turn }
        throw CancellationError()
    }

    /// Ends every turn that still runs.
    func failAll() {
        turns.withLock(\.self).forEach { $0.fail(CancellationError()) }
    }
}

private actor PlayedSubAgentBackend: InertAgentBackend {
    private let agentID: String?
    private let turns: PlayedTurns

    init(agentID: String?, turns: PlayedTurns) {
        self.agentID = agentID
        self.turns = turns
    }

    func sendPrompt(
        sessionID _: String,
        prompt: String,
        attachments _: [AgentRuntimeAttachment],
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> DirectAgentResponse {
        try await turns.play(PlayedTurn(agentID: agentID, prompt: prompt, onEvent: onEvent))
    }
}

/// The backend of the root session: its turns are played too, and its
/// sub-agents run in a real `DirectSubAgentRuntime`.
private actor PlayedRootBackend: InertAgentBackend {
    private let turns: PlayedTurns
    private let runtime: DirectSubAgentRuntime

    init(turns: PlayedTurns, runtime: DirectSubAgentRuntime) {
        self.turns = turns
        self.runtime = runtime
    }

    func sendPrompt(
        sessionID _: String,
        prompt: String,
        attachments _: [AgentRuntimeAttachment],
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> DirectAgentResponse {
        try await turns.play(PlayedTurn(agentID: nil, prompt: prompt, onEvent: onEvent))
    }

    func installTaskOrchestrator(_ orchestrator: SessionTaskOrchestrator) async {
        await runtime.installTaskOrchestrator(orchestrator)
    }

    func updateSubAgentToolEventHandler(_ handler: DirectSubAgentToolEventHandler?) async {
        await runtime.updateSubAgentToolEventHandler(handler)
    }

    func subAgentSnapshots() async -> [DirectSubAgentRuntime.AgentSnapshot] {
        await runtime.snapshots()
    }

    func subAgentSnapshotEvents(rootSessionID: String) async -> AsyncStream<[DirectSubAgentRuntime.AgentSnapshot]> {
        await runtime.snapshotEvents(rootSessionID: rootSessionID)
    }

    func closeSubAgent(id: String) async -> Bool {
        await runtime.closeAgent(id: id)
    }

    func interruptSubAgents(rootSessionID: String) async -> Int {
        await runtime.interruptAgents(rootSessionID: rootSessionID)
    }

    func sharedChatParticipants(rootSessionID: String) async -> [AgentSharedChat.Participant] {
        await runtime.sharedChatParticipants(rootSessionID: rootSessionID)
    }

    func sharedChatTranscriptMessages(rootSessionID: String) async -> [AgentSharedChat.Message] {
        await runtime.sharedChatTranscriptMessages(rootSessionID: rootSessionID)
    }

    func shutdown() async {
        await runtime.shutdown()
    }
}

/// The sub-agent runtimes of the backends built so far, one each.
private final class PlayedRuntimes: Sendable {
    private let runtimes = Mutex<[DirectSubAgentRuntime]>([])

    var latest: DirectSubAgentRuntime? { runtimes.withLock { $0.last } }

    func make(agentTurns: PlayedTurns) -> DirectSubAgentRuntime {
        let developer = AgentProfile(id: "developer", name: "Developer", role: .developer, tools: ["sub-agents"])
        let runtime = DirectSubAgentRuntime(
            contextualBackendFactory: { context in
                PlayedSubAgentBackend(agentID: context.sharedChatSenderID, turns: agentTurns)
            },
            profileResolver: { _ in developer },
            modelCatalogProvider: { .available(models: []) },
            profileCatalogProvider: { [developer] },
            coordinatesLiveManifestReads: false,
            parentProfileID: developer.id,
            parentProfileRole: developer.role
        )
        runtimes.withLock { $0.append(runtime) }
        return runtime
    }
}

/// A row as a client keeps it: the `tool_call` with every update merged in.
struct ACPClientRow {
    var title: String?
    var kind: String?
    var status: String?
    /// The text blocks of the content, in order.
    var texts: [String] = []
    var diffPaths: [String] = []

    var isFinal: Bool { status == "completed" || status == "failed" }

    fileprivate mutating func merge(_ update: [String: Any]) {
        title = update["title"] as? String ?? title
        kind = update["kind"] as? String ?? kind
        status = update["status"] as? String ?? status
        guard let content = update["content"] as? [[String: Any]] else { return }
        texts = content.compactMap { ($0["content"] as? [String: Any])?["text"] as? String }
        diffPaths = content.filter { $0["type"] as? String == "diff" }.compactMap { $0["path"] as? String }
    }
}

/// An open ACP session whose root and sub-agent turns the test plays.
final class ACPSubAgentTestSession: Sendable {
    let bridge: ZenCODEACPBridge
    let transport: ACPWireRecordingTransport
    let sessionID: String
    let workspace: URL
    private let runtimes: PlayedRuntimes
    private let rootTurns: PlayedTurns
    private let agentTurns: PlayedTurns

    // MARK: - The agent side

    /// The runtime of the current backend.
    var runtime: DirectSubAgentRuntime {
        get throws { try #require(runtimes.latest) }
    }

    func nextAgentTurn() async throws -> PlayedTurn { try await agentTurns.next() }

    /// The next turn of the session's own agent.
    func nextRootTurn() async throws -> PlayedTurn { try await rootTurns.next() }

    /// Creates a sub-agent that starts to work, and returns its first turn.
    func startAgent(_ name: String, taskID: String? = nil) async throws -> PlayedTurn {
        var item: [String: JSONValue] = [
            "name": .string(name), "profile": .string("Developer"), "prompt": .string("Do the work."),
        ]
        item["taskID"] = taskID.map(JSONValue.string)
        _ = try await runtime.createAgents(
            arguments: ["agents": .array([.object(item)])],
            workingDirectory: workspace,
            parentAllowedToolNames: nil,
            rootSessionID: sessionID
        )
        return try await nextAgentTurn()
    }

    /// Sends a shared-chat message, from the coordinator when `senderID` is
    /// `nil`. The reader of a running prompt may claim it before the tool call
    /// that follows does, and still be writing it when that call returns: what
    /// the message puts on the wire is awaited (`transport.wait`), not read at
    /// once.
    func send(_ text: String, from senderID: String? = nil, to destination: AgentSharedChat.Destination) async throws {
        let chat = try await runtime.sharedChat
        _ = try await chat.registerCoordinator(roomID: sessionID)
        try await chat.send(
            roomID: sessionID,
            senderID: senderID ?? AgentSharedChat.coordinatorID(for: sessionID),
            destination: destination,
            text: text
        )
    }

    // MARK: - The client side

    /// Sends a prompt whose turn calls a tool, and returns the turn and the
    /// task of the request.
    func startPrompt(_ text: String = "Go", id: Int = 100) async throws -> (turn: PlayedTurn, request: Task<Void, Never>) {
        let request = Task { [bridge, sessionID] in
            await bridge.handleMessage([
                "jsonrpc": "2.0", "id": id, "method": "session/prompt",
                "params": [
                    "sessionId": sessionID,
                    "prompt": [["type": "text", "text": text]] as [[String: Any]],
                ] as [String: Any],
            ])
        }
        let turn = try await rootTurns.next()
        await turn.run(
            DirectAgentToolCall(id: "root_\(id)", name: "agent.list", argumentsObject: [:], argumentsJSON: "{}"),
            result: DirectAgentToolResult(output: "", summary: "")
        )
        return (turn, request)
    }

    /// Runs a whole prompt, so the backend exists and no prompt runs.
    func warmUp() async throws {
        let (turn, request) = try await startPrompt("Hello", id: 99)
        turn.finish("Hi")
        await request.value
    }

    /// Runs a prompt of another session in another folder: the client's
    /// sessions share one backend, which is built again.
    func replaceBackend() async throws {
        let folder = workspace.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        await bridge.handleMessage([
            "jsonrpc": "2.0", "id": 97, "method": "session/new",
            "params": acpSessionRequest(workspace: folder, sessionID: nil, withHistory: false, extra: [:]),
        ])
        let result = try #require(transport.response(id: 97)?["result"] as? [String: Any])
        let otherSessionID = try #require(result["sessionId"] as? String)
        let request = Task { [bridge] in
            await bridge.handleMessage([
                "jsonrpc": "2.0", "id": 98, "method": "session/prompt",
                "params": [
                    "sessionId": otherSessionID, "prompt": [["type": "text", "text": "Hi"]] as [[String: Any]],
                ] as [String: Any],
            ])
        }
        try await rootTurns.next().finish("")
        await request.value
    }

    /// The rows of the sub-agents and of their calls. Records an issue for a row created twice, updated
    /// before it was created, or written after its final state.
    func rows() -> [String: ACPClientRow] {
        var rows: [String: ACPClientRow] = [:]
        for update in transport.sessionUpdates() {
            guard let id = update["toolCallId"] as? String, id.hasPrefix("acp:") else { continue }
            let isCreation = update["sessionUpdate"] as? String == "tool_call"
            #expect((rows[id] == nil) == isCreation, "\(id) must be created once, and first")
            #expect(rows[id]?.isFinal != true, "\(id) must not change after its final state")
            rows[id, default: ACPClientRow()].merge(update)
        }
        return rows
    }

    func row(of turn: PlayedTurn, execution: Int = 1) throws -> ACPClientRow {
        try #require(rows()[rowID(of: turn, execution: execution)])
    }

    /// Waits until the row of the execution is final, and returns it.
    func finalRow(of turn: PlayedTurn, execution: Int = 1) async throws -> ACPClientRow {
        let id = rowID(of: turn, execution: execution)
        await transport.wait { rows()[id]?.isFinal == true }
        return try row(of: turn, execution: execution)
    }

    func rowID(of turn: PlayedTurn, execution: Int = 1) -> String {
        "acp:work:\(turn.agentID ?? ""):\(execution)"
    }

    /// The text of every `agent_message_chunk`, in order.
    func messages() -> [String] {
        transport.sessionUpdates()
            .filter { $0["sessionUpdate"] as? String == "agent_message_chunk" }
            .compactMap { ($0["content"] as? [String: Any])?["text"] as? String }
    }

    // MARK: - Setup

    /// Ends every turn and shuts the bridge down, so nothing waits any more:
    /// for a test that ran out of time.
    func abandon() async {
        rootTurns.failAll()
        agentTurns.failAll()
        await bridge.shutdown()
    }

    /// Runs `body` with a session open on a connection that speaks `version`.
    static func run(
        version: ACPProtocolVersion = .v1,
        _ body: (ACPSubAgentTestSession) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("acp-sub-agents-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await AppStorageDirectory.withSupportDirectoryURL(root) {
            let session = try await ACPSubAgentTestSession(workspace: workspace, version: version)
            try await body(session)
            await session.bridge.shutdown()
        }
    }

    private init(workspace: URL, version: ACPProtocolVersion) async throws {
        let transport = ACPWireRecordingTransport()
        let rootTurns = PlayedTurns()
        let agentTurns = PlayedTurns()
        let runtimes = PlayedRuntimes()
        let bridge = ZenCODEACPBridge(
            configuration: try AgentConfiguration(
                hostedModelID: "test-model",
                availableModels: [
                    AgentSettingsModelManifest(id: "test-model", kind: .remoteAPI, modelID: "local/test-model"),
                ],
                runMode: .acp,
                workingDirectory: workspace
            ),
            writer: ACPWriter(sink: transport.sink),
            backendFactory: { _, _ in
                PlayedRootBackend(turns: rootTurns, runtime: runtimes.make(agentTurns: agentTurns))
            }
        )
        if version == .v2 {
            await bridge.handleMessage([
                "jsonrpc": "2.0", "id": "initialize", "method": "initialize",
                "params": [
                    "protocolVersion": 2, "info": ["name": "client", "version": "1"], "capabilities": [String: Any](),
                ] as [String: Any],
            ])
        }
        await bridge.handleMessage([
            "jsonrpc": "2.0", "id": 1, "method": "session/new",
            "params": version == .v1
                ? acpSessionRequest(workspace: workspace, sessionID: nil, withHistory: false, extra: [:])
                : ["cwd": workspace.path] as [String: Any],
        ])
        let result = try #require(transport.response(id: 1)?["result"] as? [String: Any])
        self.sessionID = try #require(result["sessionId"] as? String)
        self.bridge = bridge
        self.transport = transport
        self.workspace = workspace
        self.runtimes = runtimes
        self.rootTurns = rootTurns
        self.agentTurns = agentTurns
    }
}
