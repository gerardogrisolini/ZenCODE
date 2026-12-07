//
//  RealtimeVoiceRunnerTests.swift
//  ZenCODECoreTests
//
//  The live voice attachment as the session runner wires it: the same
//  preparation a prompt turn performs, the link's own authorization turn for
//  the tool calls the server sends outside a text turn, the consent handler of
//  the attachment asked with that turn, its entry removed when the link
//  closes, and a model that is not live attaching nothing.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODERuntime

@Suite
struct RealtimeVoiceRunnerTests {
    @Test
    func voiceToolsRunUnderTheLinkTurnAndLoseTheirConsentWhenItCloses() async throws {
        try await withVoiceRunner { fixture in
            let consent = VoiceConsentProbe()
            let probe = VoiceToolProbe()
            let link = try #require(try await fixture.runner.attachRealtimeVoice(
                configuration: fixture.configuration,
                authorizeTool: { request in await consent.authorize(request) }
            ))
            #expect(link.isOpen)
            #expect(link.modelDisplayName == voiceRunnerModel)
            #expect(await fixture.runner.supportsRealtimeVoice(configuration: fixture.configuration))

            let setupSocket = try await fixture.socket(index: 0)
            try await setupSocket.waitForConfiguration()
            let client = try #require(fixture.client)
            // The probe arrives after the attachment, so the live connection
            // is reopened to advertise it: a voice turn resolves its tool
            // calls against the catalog the connection was opened with.
            await client.updateToolProviders([probe.provider], sessionID: voiceRunnerSessionID)
            await client.updateSessionOptions(
                id: voiceRunnerSessionID,
                systemPrompt: "Speak naturally and briefly.",
                allowedToolNames: fixture.configuration.allowedToolNames,
                thinkingSelection: nil,
                preserveThinking: false
            )
            let socket = try await fixture.socket(index: 1)
            try await socket.waitForConfiguration()
            let advertised = await socket.advertisedToolNames
            #expect(advertised.contains(voiceRunnerProbeWireName))
            #expect(advertised.contains(voiceRunnerLocalExecWireName))

            // A tool call the server sends on its own, without any text turn.
            await socket.emit(try voiceRunnerToolCall(
                id: "call-probe",
                name: voiceRunnerProbeWireName,
                arguments: "{}"
            ))
            await socket.emit(voiceRunnerResponseDone)
            try await waitForVoiceRunner("the probe tool call") { probe.turnIDs == [link.id] }

            await socket.emit(try voiceRunnerToolCall(
                id: "call-shell",
                name: voiceRunnerLocalExecWireName,
                arguments: #"{"command":"ls -la"}"#
            ))
            await socket.emit(voiceRunnerResponseDone)
            try await waitForVoiceRunner("the consent request") { await consent.requests.count == 1 }
            let request = try #require(await consent.requests.first)
            #expect(request.turnID == link.id)
            #expect(request.sessionID == voiceRunnerSessionID)
            #expect(request.toolName == "local.exec")

            // While the link is open its turn reaches the attachment's handler.
            let asked = await consent.requests.count
            let answeredWhileOpen = await fixture.runner.authorizeTool(
                voiceRunnerConsentRequest(turnID: link.id)
            )
            #expect(answeredWhileOpen == false)
            #expect(await consent.requests.count == asked + 1)

            await link.close()
            try await waitForVoiceRunner("the removal of the link's consent entry") {
                let recorded = await consent.requests.count
                _ = await fixture.runner.authorizeTool(voiceRunnerConsentRequest(turnID: link.id))
                return await consent.requests.count == recorded
            }
        }
    }

    @Test
    func aGatedVoiceToolWithoutAHandlerIsRefused() async throws {
        try await withVoiceRunner { fixture in
            let link = try #require(try await fixture.runner.attachRealtimeVoice(
                configuration: fixture.configuration,
                authorizeTool: nil
            ))
            let socket = try await fixture.socket(index: 0)
            try await socket.waitForConfiguration()
            await socket.emit(try voiceRunnerToolCall(
                id: "call-shell",
                name: voiceRunnerLocalExecWireName,
                arguments: #"{"command":"ls -la"}"#
            ))
            await socket.emit(voiceRunnerResponseDone)
            try await waitForVoiceRunner("the refusal of the gated voice tool") {
                await socket.toolOutputs.contains { $0.contains("did not approve") }
            }
            #expect(link.isOpen)
            await link.close()
        }
    }

    @Test
    func aModelThatIsNotLiveAttachesNothing() async throws {
        try await withVoiceRunnerStorage { workspace in
            let runner = ChatSessionRuntimeFactory.makeSessionRunner(
                toolAuthorizationHandler: nil,
                backendFactory: { _, _ in HostTestBackend() }
            )
            do {
                let configuration = voiceRunnerConfiguration(workingDirectory: workspace)
                let link = try await runner.attachRealtimeVoice(
                    configuration: configuration,
                    authorizeTool: nil
                )
                #expect(link == nil)
                let supported = await runner.supportsRealtimeVoice(configuration: configuration)
                #expect(supported == false)
            } catch {
                await runner.shutdown()
                throw error
            }
            await runner.shutdown()
        }
    }
}

// MARK: - Fixture

private let voiceRunnerSessionID = "voice-runner-session"
private let voiceRunnerModel = "fixture-voice-live"
private let voiceRunnerProbeTool = "voice.probe"
private let voiceRunnerProbeWireName = "tool_voice_probe"
private let voiceRunnerLocalExecWireName = "tool_local_exec"
private let voiceRunnerResponseDone = #"{"type":"response.done"}"#

private struct VoiceRunnerFixture: Sendable {
    let factory: VoiceRunnerBackendFactory
    let server: VoiceRunnerServer
    let runner: AgentCoreSessionRunner
    let configuration: AgentCoreSessionConfiguration

    /// The live client the runner's factory built, once the runner resolved it.
    var client: RealtimeGenerationClient? { factory.client }

    func socket(index: Int) async throws -> VoiceRunnerSocket {
        try await waitForVoiceRunner("live socket \(index)") { await server.socketCount > index }
        return try #require(await server.socket(at: index))
    }
}

/// Builds the live client of the runner from the configuration the runner
/// hands its factory, so the client carries the runner's own tool
/// authorization routing.
private final class VoiceRunnerBackendFactory: Sendable {
    let server: VoiceRunnerServer
    private let storage = Mutex<RealtimeGenerationClient?>(nil)

    var client: RealtimeGenerationClient? { storage.withLock { $0 } }

    init(server: VoiceRunnerServer) {
        self.server = server
    }

    func makeBackend(_ configuration: AgentRuntimeConfiguration) -> any AgentRuntimeBackend {
        let client = RealtimeGenerationClient(
            configuration: configuration,
            match: RealtimeModelMatch(
                entry: RealtimeModelRegistry.entries[1],
                modelID: voiceRunnerModel,
                endpoint: URL(string: "wss://voice.invalid/realtime")!,
                headers: [],
                providerDisplayName: "Fixture Live"
            ),
            swiftFeatureRuntime: configuration.swiftFeatureRuntime,
            socketFactory: { [server] in await server.connect() },
            // The production deadlines: they are watchdogs of the connection
            // and of the turn, not limits of the test, and no test here waits
            // for one to expire. Suites run in parallel, so a pause between
            // two steps must never be able to trip them.
            timing: .production
        )
        storage.withLock { $0 = client }
        return client
    }
}

private func voiceRunnerConfiguration(
    workingDirectory: URL
) -> AgentCoreSessionConfiguration {
    AgentCoreSessionConfiguration(
        sessionID: voiceRunnerSessionID,
        modelID: voiceRunnerModel,
        workingDirectory: workingDirectory,
        systemPrompt: "Speak naturally.",
        cacheKey: nil,
        history: [],
        allowedToolNames: [voiceRunnerProbeTool, "local.exec"]
    )
}

/// Runs `body` with a UUID-named temporary root that holds the workspace and a
/// private support directory, and scopes the support directory to it for the
/// whole of `body`: the permission manifest, the saved sessions, and every
/// other piece of persistent state the runner and its tools touch live there,
/// never in the real `~/.zencode`. The root is removed afterwards.
///
/// The scope is a task-local value, so it belongs to this test alone and
/// every task `body` starts inherits it: suites keep running in parallel.
private func withVoiceRunnerStorage(
    _ body: (_ workspace: URL) async throws -> Void
) async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("zencode-voice-runner-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = root.appendingPathComponent("workspace", isDirectory: true)
    let support = root.appendingPathComponent("support", isDirectory: true)
    try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    try await AppStorageDirectory.withSupportDirectoryURL(support) {
        try await body(workspace)
    }
}

/// Runs `body` against a runner whose backend factory returns a live client
/// with a scripted socket, and shuts both down afterwards, all under a private
/// support directory.
private func withVoiceRunner(
    _ body: (VoiceRunnerFixture) async throws -> Void
) async throws {
    try await withVoiceRunnerStorage { workspace in
        let server = VoiceRunnerServer()
        let factory = VoiceRunnerBackendFactory(server: server)
        let runner = ChatSessionRuntimeFactory.makeSessionRunner(
            toolAuthorizationHandler: nil,
            backendFactory: { configuration, _ in factory.makeBackend(configuration) }
        )
        let fixture = VoiceRunnerFixture(
            factory: factory,
            server: server,
            runner: runner,
            configuration: voiceRunnerConfiguration(workingDirectory: workspace)
        )
        do {
            try await body(fixture)
        } catch {
            await runner.shutdown()
            throw error
        }
        await runner.shutdown()
    }
}

// MARK: - Probes

/// A tool provider whose executor records the authorization turn it ran under.
private final class VoiceToolProbe: Sendable {
    private let recorder: VoiceTurnRecorder
    let provider: AgentToolProvider

    var turnIDs: [UUID?] { recorder.turnIDs }

    init() {
        let recorder = VoiceTurnRecorder()
        self.recorder = recorder
        provider = AgentToolProvider(
            tools: [ToolDescriptor(
                name: voiceRunnerProbeTool,
                description: "Fixture voice tool",
                inputSchema: #"{"type":"object"}"#
            )],
            executor: { call in
                recorder.record(AgentToolAuthorizationContext.turnID)
                return "voice output \(call.id)"
            }
        )
    }
}

/// The authorization turns a probe saw, one entry per call.
private final class VoiceTurnRecorder: Sendable {
    private let turns = Mutex<[UUID?]>([])

    var turnIDs: [UUID?] { turns.withLock { $0 } }

    func record(_ turnID: UUID?) {
        turns.withLock { $0.append(turnID) }
    }
}

/// Records the consent requests of a live voice turn and refuses them, so a
/// gated command never runs.
private actor VoiceConsentProbe {
    private(set) var requests: [AgentToolAuthorizationRequest] = []

    func authorize(_ request: AgentToolAuthorizationRequest) -> Bool {
        requests.append(request)
        return false
    }
}

private func voiceRunnerToolCall(id: String, name: String, arguments: String) throws -> String {
    try RealtimeWireJSON.encode([
        "type": "response.function_call_arguments.done",
        "call_id": id,
        "name": name,
        "arguments": arguments
    ])
}

private func voiceRunnerConsentRequest(turnID: UUID) -> AgentToolAuthorizationRequest {
    AgentToolAuthorizationRequest(
        turnID: turnID,
        sessionID: voiceRunnerSessionID,
        toolCallID: "manual-call",
        toolName: "local.exec",
        title: "Run ls",
        kind: "shell",
        command: "ls",
        workingDirectory: FileManager.default.temporaryDirectory.path
    )
}

// MARK: - Scripted socket

private actor VoiceRunnerServer {
    private var sockets: [VoiceRunnerSocket] = []

    var socketCount: Int { sockets.count }

    func socket(at index: Int) -> VoiceRunnerSocket? {
        sockets.indices.contains(index) ? sockets[index] : nil
    }

    func connect() -> VoiceRunnerSocket {
        let socket = VoiceRunnerSocket()
        sockets.append(socket)
        return socket
    }
}

/// A socket that answers the session configuration and scripts server events.
private actor VoiceRunnerSocket: RealtimeSocket {
    private var sent: [String] = []
    private var incoming: [String] = [#"{"type":"session.created"}"#]
    private var reader: CheckedContinuation<String?, any Error>?
    private(set) var isClosed = false

    func send(_ text: String) throws {
        sent.append(text)
        let message = try? RealtimeWireJSON.decodeObject(text)
        if message?["type"] as? String == "session.update" {
            emit(#"{"type":"session.updated"}"#)
        }
    }

    func receive() async throws -> String? {
        if !incoming.isEmpty { return incoming.removeFirst() }
        if isClosed { return nil }
        return try await withCheckedThrowingContinuation { reader = $0 }
    }

    func close() {
        isClosed = true
        incoming.removeAll()
        reader?.resume(returning: nil)
        reader = nil
    }

    func emit(_ text: String) {
        guard !isClosed else { return }
        if let reader {
            self.reader = nil
            reader.resume(returning: text)
        } else {
            incoming.append(text)
        }
    }

    var advertisedToolNames: [String] {
        let messages = sent.compactMap { try? RealtimeWireJSON.decodeObject($0) }
        let session = messages.first { $0["type"] as? String == "session.update" }?["session"] as? [String: Any]
        return (session?["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
    }

    var toolOutputs: [String] {
        sent.compactMap { try? RealtimeWireJSON.decodeObject($0) }.compactMap { message in
            let item = message["item"] as? [String: Any]
            guard item?["type"] as? String == "function_call_output" else { return nil }
            return item?["output"] as? String
        }
    }

    func waitForConfiguration() async throws {
        try await waitForVoiceRunner("the session configuration") { !self.sent.isEmpty }
    }
}

private func waitForVoiceRunner(
    _ label: String,
    isolation: isolated (any Actor)? = #isolation,
    _ condition: () async -> Bool
) async throws {
    let deadline = ContinuousClock.now + .seconds(30)
    while !(await condition()) {
        try #require(ContinuousClock.now < deadline, "Timed out waiting for \(label)")
        try await Task.sleep(for: .milliseconds(5))
    }
}
