//
//  ScreenFrameInjectionTestSupport.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import NIOCore
import Synchronization
import Testing
@testable import ZenCODERuntime

// MARK: - Stop of the capture

// MARK: - Fixture

enum RemoteEndpointKind: String, Sendable, CustomTestStringConvertible {
    case chatCompletions
    case responses
    case anthropicMessages

    var testDescription: String { rawValue }
}

protocol ScreenShareBackend: Actor {
    var screenShareExecutor: DirectToolExecutor { get }
    func shutdown() async
}

extension RemoteGenerationClient: ScreenShareBackend {
    var screenShareExecutor: DirectToolExecutor { toolExecutor }
}

extension AnthropicSubscriptionGenerationClient: ScreenShareBackend {
    var screenShareExecutor: DirectToolExecutor { toolExecutor }
}

/// The events a turn emitted, and its diagnostics.
final class EventLog: Sendable {
    private let events = Mutex<[DirectAgentEvent]>([])

    func record(_ event: DirectAgentEvent) {
        events.withLock { $0.append(event) }
    }

    var recorded: [DirectAgentEvent] {
        events.withLock { $0 }
    }

    var diagnostics: [String] {
        events.withLock { events in
            events.compactMap { event in
                if case let .diagnostic(message) = event {
                    return message
                }
                return nil
            }
        }
    }
}

/// One server, one UUID working directory, and the clients of one test.
final class RemoteClientFixture: Sendable {
    let server: RecordingHTTPServer
    let kind: RemoteEndpointKind
    let workingDirectory: URL
    private let runtimes = Mutex<[ObjectIdentifier: SwiftFeatureRuntime]>([:])
    private let clients = Mutex<[any ScreenShareBackend]>([])

    init(server: RecordingHTTPServer, kind: RemoteEndpointKind, workingDirectory: URL) {
        self.server = server
        self.kind = kind
        self.workingDirectory = workingDirectory
    }

    func configuration(modelID: String? = nil, maxToolRounds: Int = 4) -> AgentRuntimeConfiguration {
        AgentRuntimeConfiguration(
            modelID: modelID,
            workingDirectory: workingDirectory,
            maxToolRounds: maxToolRounds,
            toolAuthorizationHandler: nil
        )
    }

    /// A `RemoteGenerationClient` for `kind` with a feature runtime of its own
    /// that loads no feature.
    func makeClient() -> RemoteGenerationClient {
        let provider: AgentRemoteProvider
        switch kind {
        case .chatCompletions:
            provider = AgentRemoteProvider(name: "Loopback", baseURL: server.baseURL, modelID: "loopback-screen")
        case .responses:
            provider = AgentRemoteProvider(
                name: "Loopback",
                baseURL: server.baseURL,
                modelID: "loopback-screen",
                chatEndpoint: .responses
            )
        case .anthropicMessages:
            provider = AgentRemoteProvider(
                name: "Loopback",
                baseURL: server.baseURL,
                modelID: "loopback-screen",
                protocolProfileID: .anthropicMessages
            )
        }
        let runtime = SwiftFeatureRuntime(features: [])
        let client = RemoteGenerationClient(
            configuration: configuration(),
            provider: provider,
            apiKey: "screen-test-key",
            swiftFeatureRuntime: runtime
        )
        register(client, runtime: runtime)
        return client
    }

    func makeAnthropicSubscriptionClient() async throws -> AnthropicSubscriptionGenerationClient {
        let runtime = SwiftFeatureRuntime(features: [])
        let client = AnthropicSubscriptionGenerationClient(
            configuration: configuration(modelID: "claude:claude-screen-test"),
            provider: AgentRemoteProvider(
                name: "Claude",
                baseURL: AgentRemoteProvider.anthropicSubscriptionBaseURL,
                modelID: "claude-screen-test",
                protocolProfileID: .anthropicClaudeSubscription
            ),
            messagesEndpointURLOverride: URL(string: "\(server.baseURL)/v1/messages"),
            swiftFeatureRuntime: runtime
        )
        let credentials = AnthropicSubscriptionCredentials(
            accessToken: "screen-test-token",
            refreshToken: "screen-test-refresh",
            expiresAt: Date().addingTimeInterval(86_400)
        )
        await client.setCredentialProviders(load: { credentials }, refresh: { $0 })
        register(client, runtime: runtime)
        return client
    }

    private func register(_ client: any ScreenShareBackend, runtime: SwiftFeatureRuntime) {
        runtimes.withLock { $0[ObjectIdentifier(client)] = runtime }
        clients.withLock { $0.append(client) }
    }

    func runtime(of client: any ScreenShareBackend) -> SwiftFeatureRuntime {
        runtimes.withLock { $0[ObjectIdentifier(client)]! }
    }

    /// Opens the share of `client`'s executor for `sessionID`.
    func openShare(on client: any ScreenShareBackend, sessionID: String) async throws -> Owner {
        let executor = await client.screenShareExecutor
        let owner = Owner(executorID: executor.screenShareOwnerID, sessionID: sessionID)
        let share = runtime(of: client).screenShare
        #expect(share.delivery(executorID: owner.executorID) == .imagePerRequest)
        _ = try #require(share.begin(owner: owner))
        return owner
    }

    /// One turn on a session with no tools, created on first use.
    @discardableResult
    func turn(
        _ client: any ScreenShareBackend,
        sessionID: String,
        prompt: String,
        events: EventLog = EventLog()
    ) async throws -> DirectAgentResponse {
        let onEvent: @Sendable (DirectAgentEvent) async -> Void = { events.record($0) }
        let cwd = workingDirectory.path
        return try await withDeadline {
            switch client {
            case let client as RemoteGenerationClient:
                if await client.snapshotSession(id: sessionID) == nil {
                    await client.createSession(id: sessionID, cwd: cwd, allowedToolNames: [])
                }
                return try await client.sendPrompt(sessionID: sessionID, prompt: prompt, attachments: [], onEvent: onEvent)
            case let client as AnthropicSubscriptionGenerationClient:
                if await client.snapshotSession(id: sessionID) == nil {
                    await client.createSession(id: sessionID, cwd: cwd, allowedToolNames: [])
                }
                return try await client.sendPrompt(sessionID: sessionID, prompt: prompt, attachments: [], onEvent: onEvent)
            default:
                throw RemoteGenerationClientError.missingSession
            }
        }
    }

    func shutdown() async {
        for client in clients.withLock({ $0 }) {
            await client.shutdown()
        }
    }
}

func withRemoteClients(
    kind: RemoteEndpointKind = .chatCompletions,
    responder: @escaping @Sendable (RecordingHTTPServer.Request, Int) -> RecordingHTTPServer.Response,
    _ body: (RemoteClientFixture) async throws -> Void
) async throws {
    // The global AGENTS.md and every other support file live in a directory
    // of this test only, never in the user's real one.
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("ScreenFrameInjectionTests-\(UUID().uuidString)", isDirectory: true)
    let support = root.appendingPathComponent("support", isDirectory: true)
    let workingDirectory = root.appendingPathComponent("work", isDirectory: true)
    try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let server = try await RecordingHTTPServer(responder: responder)
    let fixture = RemoteClientFixture(server: server, kind: kind, workingDirectory: workingDirectory)
    let recorder = UsageStatisticsRecorder(directory: { support }, isEnabled: false)
    do {
        try await AppStorageDirectory.withSupportDirectoryURL(support) {
            try await UsageStatisticsRecorder.$current.withValue(recorder) {
                try await body(fixture)
            }
        }
    } catch {
        await fixture.shutdown()
        await server.stop()
        throw error
    }
    await fixture.shutdown()
    await server.stop()
}

// MARK: - Server

/// This server records every request and answers each with `responder`, which
/// also gets the index of the request.
final class RecordingHTTPServer: Sendable {
    typealias Request = LocalHTTPServer.Request

    struct Response: Sendable {
        let status: Int
        let contentType: String
        let body: String

        static func sse(_ body: String) -> Response {
            Response(status: 200, contentType: "text/event-stream", body: body)
        }

        static func error(_ status: Int, _ body: String) -> Response {
            Response(status: status, contentType: "application/json", body: body)
        }
    }

    /// A finished text answer in the format the request path asks for.
    static let textResponder: @Sendable (Request, Int) -> Response = { request, _ in
        if request.path.hasSuffix("/responses") {
            return .sse(
                "data: {\"type\":\"response.output_text.delta\",\"delta\":\"Hello world\"}\n\n"
                    + "data: {\"type\":\"response.completed\",\"response\":{}}\n\n"
            )
        }
        if request.path.hasSuffix("/messages") {
            return .sse(
                "data: {\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":3}}}\n\n"
                    + "data: {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"text\",\"text\":\"\"}}\n\n"
                    + "data: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"Hello world\"}}\n\n"
                    + "data: {\"type\":\"content_block_stop\",\"index\":0}\n\n"
                    + "data: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"},\"usage\":{\"output_tokens\":2}}\n\n"
                    + "data: {\"type\":\"message_stop\"}\n\n"
            )
        }
        return .sse(
            "data: {\"choices\":[{\"delta\":{\"content\":\"Hello\"}}]}\n\n"
                + "data: {\"choices\":[{\"delta\":{\"content\":\" world\"},\"finish_reason\":\"stop\"}]}\n\n"
                + "data: [DONE]\n\n"
        )
    }

    private let server: LocalHTTPServer

    init(responder: @escaping @Sendable (Request, Int) -> Response) async throws {
        server = try await LocalHTTPServer { request, channel in
            let response = responder(request, request.index)
            LocalHTTPServer.write(
                "HTTP/1.1 \(response.status) \(response.status == 200 ? "OK" : "Error")\r\n"
                    + "Content-Type: \(response.contentType)\r\n"
                    + "Content-Length: \(response.body.utf8.count)\r\n\r\n\(response.body)",
                to: channel
            )
        }
    }

    var baseURL: String { server.baseURL }
    var requests: [Request] { server.requests }

    func stop() async {
        await server.stop()
    }
}
