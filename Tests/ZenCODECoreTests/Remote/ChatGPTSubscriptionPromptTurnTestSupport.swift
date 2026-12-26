//
//  ChatGPTSubscriptionPromptTurnTestSupport.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 22/12/26.
//
//  A scripted Responses WebSocket for the prompt turn of the ChatGPT
//  Subscription client: every request sent takes the next reply of the script,
//  on whatever connection it arrives. Nothing here opens a connection.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODERuntime

// MARK: - Journal

/// The observable steps of one turn in one order: the credentials load, the
/// requests sent, and the events emitted.
final class PromptTurnJournal: Sendable {
    private let entries = Mutex<[String]>([])
    private let compactions = Mutex<[DirectAgentContextCompaction]>([])

    var steps: [String] { entries.withLock { $0 } }
    var contextCompactions: [DirectAgentContextCompaction] { compactions.withLock { $0 } }

    func append(_ step: String) {
        entries.withLock { $0.append(step) }
    }

    func record(_ event: DirectAgentEvent) {
        if case let .contextCompacted(compaction) = event {
            compactions.withLock { $0.append(compaction) }
        }
        append(Self.step(of: event))
    }

    /// Times are left out: they are the only part of an event that changes
    /// from one run to the next.
    private static func step(of event: DirectAgentEvent) -> String {
        func number(_ value: Int?) -> String { value.map(String.init) ?? "-" }
        switch event {
        case let .modelLoaded(name):
            return "model \(name)"
        case let .content(text):
            return "content \(text)"
        case let .thought(text):
            return "thought \(text)"
        case let .diagnostic(message):
            return "diagnostic \(message)"
        case let .metrics(metrics):
            return "metrics new=\(number(metrics.promptTokenCount)) cached=\(number(metrics.cachedPromptTokenCount))"
                + " output=\(number(metrics.completionTokenCount))"
        case let .contextWindow(status):
            return "context \(number(status.usedTokens))/\(number(status.maxTokens))"
        case let .contextCompacted(compaction):
            return "compacted \(compaction.trigger.rawValue)"
        case let .toolCallStarted(toolCall):
            return "started \(toolCall.name)"
        case let .toolCallCompleted(toolCall, result):
            return "finished \(toolCall.name) \(result.status.rawValue)"
        default:
            return "unexpected \(event)"
        }
    }
}

// MARK: - Script

/// What the server does with one request.
struct ScriptedReply: Sendable {
    /// Refuses the request before any frame, as a rejected upgrade does.
    var refusal: RemoteTransportError?
    /// Frames sent back; the connection then closes, so a reply without a
    /// terminal frame is an interrupted response.
    var frames: [String] = []

    static func refused(status: Int) -> ScriptedReply {
        ScriptedReply(refusal: .upgradeRejected(status: status, body: ""))
    }

    /// A completed response with `text`. When `repeatsText` is false the final
    /// frame omits the text, which then exists in the deltas only.
    static func text(
        _ text: String,
        id: String,
        inputTokens: Int = 100,
        repeatsText: Bool = true
    ) -> ScriptedReply {
        ScriptedReply(frames: [
            created(id),
            delta(text),
            completed(id, output: repeatsText ? [message(text)] : [], inputTokens: inputTokens)
        ])
    }

    /// A completed response that calls one tool after an optional comment.
    static func toolCall(
        _ wireName: String,
        arguments: String,
        id: String,
        comment: String? = nil,
        inputTokens: Int = 100
    ) -> ScriptedReply {
        let item: [String: Any] = [
            "type": "function_call",
            "id": "fc_\(id)",
            "call_id": "call_\(id)",
            "name": wireName,
            "arguments": arguments
        ]
        return ScriptedReply(
            frames: [created(id)]
                + (comment.map { [delta($0)] } ?? [])
                + [
                    frame(["type": "response.output_item.done", "output_index": 0, "item": item]),
                    completed(id, output: comment.map { [message($0)] } ?? [], inputTokens: inputTokens)
                ]
        )
    }

    /// A response cut by the connection after `text`.
    static func interrupted(after text: String, id: String) -> ScriptedReply {
        ScriptedReply(frames: [created(id), delta(text)])
    }

    /// An error frame no transient-failure rule recognizes, so it reaches the
    /// prompt loop as it is.
    static func error(_ message: String) -> ScriptedReply {
        ScriptedReply(frames: [
            frame(["type": "error", "error": ["type": "invalid_request_error", "message": message]])
        ])
    }

    private static func created(_ id: String) -> String {
        frame(["type": "response.created", "response": ["id": id]])
    }

    private static func delta(_ text: String) -> String {
        frame(["type": "response.output_text.delta", "delta": text])
    }

    private static func message(_ text: String) -> [String: Any] {
        ["type": "message", "content": [["type": "output_text", "text": text]]]
    }

    private static func completed(_ id: String, output: [[String: Any]], inputTokens: Int) -> String {
        frame([
            "type": "response.completed",
            "response": [
                "id": id,
                "status": "completed",
                "output": output,
                "usage": [
                    "input_tokens": inputTokens,
                    "input_tokens_details": ["cached_tokens": 0],
                    "output_tokens": 7
                ]
            ]
        ])
    }

    private static func frame(_ object: [String: Any]) -> String {
        JSONValue(jsonObject: object).compactString(sortedKeys: true)
    }
}

// MARK: - Server

final class ScriptedResponsesServer: Sendable {
    struct Request: Sendable {
        /// The connection the request arrived on, from 1.
        let connection: Int
        let headers: [String: String]
        let body: Data

        func payload() throws -> [String: Any] { try jsonObject(body) }

        func input() throws -> [[String: Any]] {
            try #require(try payload()["input"] as? [[String: Any]])
        }

        var previousResponseID: String? {
            get throws { try payload()["previous_response_id"] as? String }
        }
    }

    private struct State {
        var replies: [ScriptedReply]
        var connectionCount = 0
        var requests: [Request] = []
    }

    private let state: Mutex<State>
    private let journal: PromptTurnJournal

    init(replies: [ScriptedReply], journal: PromptTurnJournal) {
        state = Mutex(State(replies: replies))
        self.journal = journal
    }

    var requests: [Request] { state.withLock { $0.requests } }
    var unusedReplyCount: Int { state.withLock { $0.replies.count } }

    func connect(_ request: RemoteWebSocketRequest) -> any ChatGPTSubscriptionWebSocketTask {
        let connection = state.withLock { state in
            state.connectionCount += 1
            return state.connectionCount
        }
        return ScriptedWebSocketTask(
            server: self,
            connection: connection,
            headers: Dictionary(request.headers.map { ($0.name, $0.value) }) { first, _ in first }
        )
    }

    fileprivate func reply(to body: Data, connection: Int, headers: [String: String]) throws -> [String] {
        let reply = state.withLock { state -> ScriptedReply? in
            state.requests.append(Request(connection: connection, headers: headers, body: body))
            return state.replies.isEmpty ? nil : state.replies.removeFirst()
        }
        journal.append("request on \(connection)")
        guard let reply else {
            throw RemoteTransportError.protocolViolation("The script has no reply left.")
        }
        if let refusal = reply.refusal {
            throw refusal
        }
        return reply.frames
    }
}

private final class ScriptedWebSocketTask: ChatGPTSubscriptionWebSocketTask {
    private struct State {
        var frames: [String] = []
        var closeCode: UInt16?
        var isClosed = false
    }

    private let server: ScriptedResponsesServer
    private let connection: Int
    private let headers: [String: String]
    private let storage = Mutex(State())

    init(server: ScriptedResponsesServer, connection: Int, headers: [String: String]) {
        self.server = server
        self.connection = connection
        self.headers = headers
    }

    var closeCode: UInt16? { storage.withLock(\.closeCode) }
    var state: ChatGPTSubscriptionWebSocketTaskState {
        storage.withLock { $0.isClosed ? .completed : .running }
    }

    func resume() {}
    func sendPing() async throws {}
    func sendHeartbeatPing() async throws {}

    func send(_ message: ChatGPTSubscriptionWebSocketMessage) async throws {
        guard case let .text(text) = message, !storage.withLock(\.isClosed) else {
            throw RemoteTransportError.closed
        }
        let frames = try server.reply(to: Data(text.utf8), connection: connection, headers: headers)
        storage.withLock { $0.frames = frames }
    }

    func receive() async throws -> ChatGPTSubscriptionWebSocketMessage {
        let frame = storage.withLock { state -> String? in
            guard !state.isClosed, !state.frames.isEmpty else {
                state.isClosed = true
                return nil
            }
            return state.frames.removeFirst()
        }
        guard let frame else {
            throw RemoteTransportError.closed
        }
        return .text(frame)
    }

    func cancel(with closeCode: UInt16?, reason _: Data?) {
        storage.withLock { state in
            state.isClosed = true
            state.closeCode = closeCode
        }
    }
}

// MARK: - Fixture

/// One client on a scripted server, in UUID-named directories of its own.
struct PromptTurnFixture: Sendable {
    static let credentials = CodexAgentCredentials(
        accessToken: "access-old",
        refreshToken: "refresh-old-\(UUID().uuidString)",
        expiresAt: Date(timeIntervalSince1970: 2_000_000_000),
        accountID: "account-test"
    )

    let client: ChatGPTSubscriptionGenerationClient
    let server: ScriptedResponsesServer
    let journal: PromptTurnJournal
    let runtime: SwiftFeatureRuntime
    let statistics: UsageStatisticsRecorder
    let workingDirectory: URL
    let sessionID: String

    /// Sends `prompt`; `intercept` runs on the turn's task after each event is
    /// recorded.
    @discardableResult
    func send(
        _ prompt: String,
        intercept: @escaping @Sendable (DirectAgentEvent) -> Void = { _ in }
    ) async throws -> DirectAgentResponse {
        try await withDeadline { [client, journal, sessionID] in
            try await client.sendPrompt(
                sessionID: sessionID,
                prompt: prompt,
                attachments: [],
                loadCredentials: {
                    let latest = await client.snapshotSession(id: sessionID)?.history.last
                    journal.append("credentials after \(latest?.role.rawValue ?? "-"): \(latest?.content ?? "-")")
                    return Self.credentials
                },
                onEvent: { event in
                    journal.record(event)
                    intercept(event)
                }
            )
        }
    }

    /// The conversation the session keeps, one `role: text` per message.
    func transcript() async throws -> [String] {
        try #require(await client.snapshotSession(id: sessionID)).history.map { message in
            let calls = message.toolCalls.map(\.name).joined(separator: ",")
            return "\(message.role.rawValue): \(message.content)" + (calls.isEmpty ? "" : " [\(calls)]")
        }
    }

    /// The requests counted by the usage statistics, with their input tokens.
    func countedUsage() -> (requests: Int, inputTokens: Int) {
        statistics.pendingSnapshot().values.reduce(into: (requests: 0, inputTokens: 0)) { sum, entry in
            sum.requests += entry.totals.requests
            sum.inputTokens += entry.totals.inputTokens
        }
    }
}

func withPromptTurn(
    replies: [ScriptedReply],
    history: [AgentRuntimeMessage] = [],
    allowedToolNames: Set<String> = [],
    contextWindow: Int? = nil,
    _ body: (PromptTurnFixture) async throws -> Void
) async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("ChatGPTPromptTurn-\(UUID().uuidString)", isDirectory: true)
    let support = root.appendingPathComponent("support", isDirectory: true)
    let workingDirectory = root.appendingPathComponent("work", isDirectory: true)
    try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let journal = PromptTurnJournal()
    let server = ScriptedResponsesServer(replies: replies, journal: journal)
    let statistics = UsageStatisticsRecorder(directory: { support }, isEnabled: true)
    try await AppStorageDirectory.withSupportDirectoryURL(support) {
        try await UsageStatisticsRecorder.$current.withValue(statistics) {
            let pool = ChatGPTSubscriptionWebSocketPool(
                heartbeatIntervalNanoseconds: ChatGPTSubscriptionWebSocketPool.defaultHeartbeatIntervalNanoseconds,
                webSocketTaskFactory: { server.connect($0) },
                httpStreamOpener: { _ in throw RemoteTransportError.shutdown }
            )
            let runtime = SwiftFeatureRuntime(features: [])
            let client = ChatGPTSubscriptionGenerationClient(
                configuration: AgentRuntimeConfiguration(
                    modelID: "chatgpt:gpt-test",
                    workingDirectory: workingDirectory,
                    configuredContextWindowLimit: contextWindow,
                    maxToolRounds: 4,
                    toolAuthorizationHandler: nil
                ),
                webSocketPool: pool,
                swiftFeatureRuntime: runtime
            )
            let fixture = PromptTurnFixture(
                client: client,
                server: server,
                journal: journal,
                runtime: runtime,
                statistics: statistics,
                workingDirectory: workingDirectory,
                sessionID: "session-\(UUID().uuidString)"
            )
            await client.createSession(
                id: fixture.sessionID,
                cwd: workingDirectory.path,
                systemPrompt: "Be brief.",
                history: history,
                allowedToolNames: allowedToolNames
            )
            let result: Result<Void, any Error>
            do {
                result = .success(try await body(fixture))
            } catch {
                result = .failure(error)
            }
            await client.forgetStoredPromptCacheKeys()
            await client.shutdown()
            await pool.shutdown()
            try result.get()
            #expect(server.unusedReplyCount == 0)
        }
    }
}

extension ChatGPTSubscriptionGenerationClient {
    /// Removes what the turns of this client wrote in the user defaults of the
    /// test process, the one place a turn persists outside the support
    /// directory.
    fileprivate func forgetStoredPromptCacheKeys() {
        let written = promptCacheKeysByIdentity.keys.map(\.promptCachePersistenceKey)
        Self.promptCachePersistenceLock.withLock { _ in
            let key = Self.promptCacheKeyStoreUserDefaultsKey
            guard var stored = UserDefaults.standard.dictionary(forKey: key) else {
                return
            }
            written.forEach { stored[$0] = nil }
            UserDefaults.standard.set(stored, forKey: key)
        }
    }
}

// MARK: - Bodies

func jsonObject(_ data: Data) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

func text(_ data: Data) -> String {
    String(decoding: data, as: UTF8.self)
}
