//
//  ACPCompatibilityTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 02/06/26.
//

import Foundation
import Synchronization
@testable import ZenCODECore
import Testing
import ToolCore

private final class ACPWireRecordingTransport: Sendable {
    private let messages = Mutex<[Data]>([])

    var sink: ACPWriter.Sink {
        { [self] data in
            messages.withLock { $0.append(data) }
        }
    }

    private var decodedMessages: [[String: Any]] {
        messages.withLock { rawMessages in
            rawMessages.compactMap { data in
                guard let object = try? JSONSerialization.jsonObject(with: data) else {
                    return nil
                }
                return object as? [String: Any]
            }
        }
    }

    func response(id: Int) -> [String: Any]? {
        decodedMessages.first { message in
            guard let rawID = message["id"] as? NSNumber else {
                return false
            }
            return rawID.intValue == id
        }
    }

    func errorCode(id: Int) -> Int? {
        response(id: id)?["error"]
            .flatMap { ($0 as? [String: Any])?["code"] }
            .flatMap { ($0 as? NSNumber)?.intValue }
    }

    /// Payloads of the `session/update` notifications, in wire order, from
    /// the message at `index` on.
    func sessionUpdates(from index: Int = 0) -> [[String: Any]] {
        decodedMessages.dropFirst(index).compactMap { message in
            guard message["method"] as? String == "session/update",
                  let params = message["params"] as? [String: Any] else {
                return nil
            }
            return params["update"] as? [String: Any]
        }
    }

    /// How many messages reached the wire so far.
    var messageCount: Int {
        messages.withLock { $0.count }
    }
}

/// One prompt's `session/update` stream, split the way the wire baseline
/// compares it: the exact order of every `sessionUpdate` kind except `plan`,
/// and the `plan` updates kept apart.
///
/// The position of `plan` is deliberately not part of the order. The task
/// graph observer publishes it from its own task, concurrently with the turn
/// that publishes every other update, so where it lands depends on actor
/// scheduling. When the observer loses the race, `finishTaskPresentation`
/// publishes it at the end of the turn, deduplicating on `lastPlan`, so it is
/// still published exactly once.
struct ACPSessionUpdateStream {
    /// `sessionUpdate` kinds in wire order, `plan` excluded.
    let orderedKinds: [String]
    /// The `plan` updates, in wire order.
    let plans: [[String: Any]]

    init(updates: [[String: Any]]) {
        var orderedKinds: [String] = []
        var plans: [[String: Any]] = []
        for update in updates {
            guard let kind = update["sessionUpdate"] as? String else { continue }
            if kind == "plan" {
                plans.append(update)
            } else {
                orderedKinds.append(kind)
            }
        }
        self.orderedKinds = orderedKinds
        self.plans = plans
    }
}

private func makeACPWireBridge(
    transport: ACPWireRecordingTransport,
    setupRequired: Bool = false,
    backendFactory: AgentRuntimeBackendFactory? = nil
) throws -> ZenCODEACPBridge {
    // A bridge that still needs its setup has no model: the hosted model list
    // is empty, which keeps the advertised models deterministic instead of
    // reading the settings of the machine running the tests.
    let configuration = try AgentConfiguration(
        hostedModelID: "test-model",
        availableModels: setupRequired ? [] : [
            AgentSettingsModelManifest(
                id: "test-model",
                kind: .remoteAPI,
                modelID: "local/test-model"
            )
        ],
        runMode: .acp,
        workingDirectory: FileManager.default.temporaryDirectory
    )
    return ZenCODEACPBridge(
        configuration: configuration,
        writer: ACPWriter(sink: transport.sink),
        backendFactory: backendFactory,
        setupRequired: setupRequired
    )
}

/// The exact `initialize` line the ACP Registry validator sends (Python
/// `json.dumps`, hence the spaces): terminal authentication is declared under
/// `_meta` and there is no `clientCapabilities.auth` key.
private let acpRegistryValidatorInitializeLine = #"""
{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": 1, "clientInfo": {"name": "ACP Registry Validator", "version": "1.0.0"}, "clientCapabilities": {"terminal": true, "fs": {"readTextFile": true, "writeTextFile": true}, "_meta": {"terminal_output": true, "terminal-auth": true}}}}
"""#

extension ACPCompatibilityTests {
    @Test
    func initializeThroughHandleLineAdvertisesTheEffectiveAuthenticationMethod() async throws {
        let transport = ACPWireRecordingTransport()
        let bridge = try makeACPWireBridge(transport: transport)

        await bridge.handleLine(
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientCapabilities":{"auth":{"terminal":true}}}}"#
        )

        let response = try #require(transport.response(id: 1))
        #expect(response["jsonrpc"] as? String == "2.0")
        let result = try #require(response["result"] as? [String: Any])
        #expect((result["protocolVersion"] as? NSNumber)?.intValue == 1)
        let authMethods = try #require(result["authMethods"] as? [[String: Any]])
        // The standard `auth.terminal: true` also offers the terminal method,
        // after the agent one (see `ACPTerminalAuthenticationTests`).
        #expect(authMethods.map { $0["id"] as? String } == [
            "zencode-client-compatibility",
            "zencode-setup"
        ])
        // The standard `systemPrompt` (append only) of `session/new`,
        // `session/load`, and `session/resume` is a session capability next to
        // `close`, `delete`, `list`, and `resume`, and no extension of `_meta`.
        let agentCapabilities = try #require(result["agentCapabilities"] as? [String: Any])
        let sessionCapabilities = try #require(agentCapabilities["sessionCapabilities"] as? [String: Any])
        let systemPromptCapability = try #require(sessionCapabilities["systemPrompt"] as? [String: Any])
        #expect(systemPromptCapability.isEmpty)
        for existing in ["close", "delete", "list", "resume"] {
            #expect(sessionCapabilities[existing] != nil)
        }
        #expect(agentCapabilities["_meta"] == nil)
    }

    @Test
    func authenticateThroughHandleMessageAcceptsAnAdvertisedMethod() async throws {
        let transport = ACPWireRecordingTransport()
        let bridge = try makeACPWireBridge(transport: transport)

        await bridge.handleLine(
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientCapabilities":{"auth":{"terminal":true}}}}"#
        )
        await bridge.handleMessage([
            "jsonrpc": "2.0",
            "id": 2,
            "method": "authenticate",
            "params": ["methodId": "zencode-client-compatibility"] as [String: Any]
        ])

        let response = try #require(transport.response(id: 2))
        #expect(response["error"] == nil)
        #expect((response["result"] as? [String: Any])?.isEmpty == true)
    }

    @Test
    func authenticateThroughWireRejectsMissingWrongTypeAndUnadvertisedMethods() async throws {
        let transport = ACPWireRecordingTransport()
        let bridge = try makeACPWireBridge(transport: transport)

        await bridge.handleLine(
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientCapabilities":{"auth":{"terminal":true}}}}"#
        )
        await bridge.handleMessage([
            "jsonrpc": "2.0",
            "id": 2,
            "method": "authenticate",
            "params": [:] as [String: Any]
        ])
        await bridge.handleLine(
            #"{"jsonrpc":"2.0","id":3,"method":"authenticate","params":{"methodId":42}}"#
        )
        await bridge.handleMessage([
            "jsonrpc": "2.0",
            "id": 4,
            "method": "authenticate",
            "params": ["methodId": "not-advertised"] as [String: Any]
        ])

        #expect(transport.errorCode(id: 2) == -32602)
        #expect(transport.errorCode(id: 3) == -32602)
        #expect(transport.errorCode(id: 4) == -32602)
    }

    @Test
    func unknownMethodThroughHandleMessageUsesMethodNotFoundError() async throws {
        let transport = ACPWireRecordingTransport()
        let bridge = try makeACPWireBridge(transport: transport)

        await bridge.handleMessage([
            "jsonrpc": "2.0",
            "id": 1,
            "method": "unknown/acp-method",
            "params": [:] as [String: Any]
        ])

        #expect(transport.errorCode(id: 1) == -32601)
    }

    @Test
    func clientWithAuthAndTerminalAuthReceivesAgentMethodThenTerminalSetupMethod() async throws {
        let transport = ACPWireRecordingTransport()
        let bridge = try makeACPWireBridge(transport: transport)

        await bridge.handleLine(
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientCapabilities":{"auth":{"terminal":true},"_meta":{"terminal-auth":true}}}}"#
        )

        let response = try #require(transport.response(id: 1))
        let result = try #require(response["result"] as? [String: Any])
        let authMethods = try #require(result["authMethods"] as? [[String: Any]])
        #expect(authMethods.count == 2)
        #expect(authMethods.first?["id"] as? String == "zencode-client-compatibility")
        #expect(authMethods.first?["type"] as? String == "agent")
        #expect(authMethods.last?["id"] as? String == "zencode-setup")
        #expect(authMethods.last?["type"] as? String == "terminal")
        #expect(authMethods.last?["args"] as? [String] == ["--setup"])
    }

    @Test
    func bridgeAwaitingSetupAnswersAuthRequiredToSessionAndPromptRequests() async throws {
        let transport = ACPWireRecordingTransport()
        let bridge = try makeACPWireBridge(transport: transport, setupRequired: true)
        let cwd = FileManager.default.temporaryDirectory.path

        await bridge.handleLine(acpRegistryValidatorInitializeLine)
        await bridge.handleMessage([
            "jsonrpc": "2.0",
            "id": 2,
            "method": "session/new",
            "params": ["cwd": cwd, "mcpServers": [] as [Any]] as [String: Any]
        ])
        await bridge.handleMessage([
            "jsonrpc": "2.0",
            "id": 3,
            "method": "session/prompt",
            "params": [
                "sessionId": "swift-agent-unknown",
                "prompt": [["type": "text", "text": "Hello"]] as [[String: Any]]
            ] as [String: Any]
        ])
        await bridge.handleMessage([
            "jsonrpc": "2.0",
            "id": 4,
            "method": "session/load",
            "params": [
                "sessionId": "swift-agent-unknown",
                "cwd": cwd,
                "mcpServers": [] as [Any]
            ] as [String: Any]
        ])
        await bridge.handleMessage([
            "jsonrpc": "2.0",
            "id": 5,
            "method": "session/resume",
            "params": [
                "sessionId": "swift-agent-unknown",
                "cwd": cwd,
                "mcpServers": [] as [Any]
            ] as [String: Any]
        ])
        await bridge.handleMessage([
            "jsonrpc": "2.0",
            "id": 6,
            "method": "_zencode/model/preload",
            "params": [:] as [String: Any]
        ])

        for id in 2...6 {
            #expect(transport.errorCode(id: id) == -32000)
            #expect(transport.response(id: id)?["result"] == nil)
        }
        let error = try #require(transport.response(id: 2)?["error"] as? [String: Any])
        let message = try #require(error["message"] as? String)
        #expect(message.contains("Authentication required"))
        #expect(message.contains("Set up ZenCODE"))
        #expect(message == ZenCODEACPBridge.setupRequiredMessage)
        #expect(ZenCODEACPBridge.setupRequiredMessage
            == "Authentication required: ZenCODE is not configured. "
            + "Use the \"Set up ZenCODE\" terminal authentication method, or run `zen --setup` in a terminal.")
        // Nothing may have been created behind the refused requests.
        #expect(await bridge.sessionConfigurationsForTesting().isEmpty)
    }

    /// Characterization of the current wire: the ordered `sessionUpdate` kinds
    /// and the stop reason of a simple text `session/prompt` on an installed
    /// session whose model answers with one content event, from the prompt
    /// line to its result. Texts and timing are deliberately not compared, and
    /// the `plan` position is not constrained (see `ACPSessionUpdateStream`).
    @Test
    func simplePromptPublishesTheCurrentSessionUpdateSequence() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("acp-wire-prompt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try await AppStorageDirectory.withSupportDirectoryURL(root) {
            let transport = ACPWireRecordingTransport()
            let backend = SingleReplyACPBackend()
            let bridge = try makeACPWireBridge(transport: transport, backendFactory: { _, _ in backend })
            let sessionID = "acp-wire-prompt-\(UUID().uuidString)"
            let sessionConfiguration = AgentCoreSessionConfiguration(
                sessionID: sessionID,
                modelID: "test-model",
                workingDirectory: root.appendingPathComponent("workspace", isDirectory: true),
                systemPrompt: "ACP wire baseline",
                cacheKey: nil,
                history: [],
                allowedToolNames: nil
            )
            try await bridge.sessionRunner.createSession(configuration: sessionConfiguration)
            await bridge.installTestSession(sessionConfiguration)

            await bridge.handleMessage([
                "jsonrpc": "2.0",
                "id": 1,
                "method": "session/prompt",
                "params": [
                    "sessionId": sessionID,
                    "prompt": [["type": "text", "text": "Hello"]] as [[String: Any]]
                ] as [String: Any]
            ])

            #expect(transport.errorCode(id: 1) == nil)
            let result = try #require(transport.response(id: 1)?["result"] as? [String: Any])
            #expect(result["stopReason"] as? String == "end_turn")
            let updates = transport.sessionUpdates()
            let stream = ACPSessionUpdateStream(updates: updates)
            // The prompt is not echoed (the client shows its own message). The
            // session is titled by it, and the only agent message is the model
            // reply: the session announces no configuration summary of its own.
            #expect(stream.orderedKinds == [
                "session_info_update",
                "available_commands_update",
                "agent_message_chunk",
            ])
            #expect((updates.first { $0["sessionUpdate"] as? String == "session_info_update" })?["title"] as? String == "Hello")
            // The reply is one message with a non-empty `messageId`.
            let messageIDs = updates
                .filter { $0["sessionUpdate"] as? String == "agent_message_chunk" }
                .map { $0["messageId"] as? String }
            #expect(messageIDs.count == 1)
            #expect(messageIDs.allSatisfy { $0?.isEmpty == false })
            // No task graph: exactly one empty plan.
            #expect(stream.plans.count == 1)
            #expect((stream.plans.first?["entries"] as? [Any])?.isEmpty == true)
        }
    }

    /// While Telegram drives the slot the editor runs only the lines that take
    /// it back. ACP has no `/exit`, `/memory` or `/artifacts` command of its
    /// own, so a line the host admitted would reach the model as a prompt on a
    /// slot Telegram drives: the editor keeps no dormant command (`[]`), and
    /// each of them is answered with the Telegram text instead. With the
    /// editor driving the slot nothing changes: `/exit` is a normal prompt.
    /// The slot switches without a Telegram link (`/telegram` and `/telegram
    /// off` are covered by the admission rule in `ChatSlotAdmissionTests`).
    @Test
    func exitIsRefusedWhileTelegramDrivesTheSessionAndIsAPromptOtherwise() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("acp-wire-dormant-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try await AppStorageDirectory.withSupportDirectoryURL(root) {
            let transport = ACPWireRecordingTransport()
            let backend = SingleReplyACPBackend()
            let bridge = try makeACPWireBridge(transport: transport, backendFactory: { _, _ in backend })
            let sessionID = "acp-wire-dormant-\(UUID().uuidString)"
            let sessionConfiguration = AgentCoreSessionConfiguration(
                sessionID: sessionID,
                modelID: "test-model",
                workingDirectory: root.appendingPathComponent("workspace", isDirectory: true),
                systemPrompt: "ACP dormant baseline",
                cacheKey: nil,
                history: [],
                allowedToolNames: nil
            )
            try await bridge.sessionRunner.createSession(configuration: sessionConfiguration)
            await bridge.installTestSession(sessionConfiguration)

            var nextRequestID = 0
            /// Sends `line` as a prompt and returns the agent messages it wrote.
            func prompt(_ line: String) async throws -> [String] {
                nextRequestID += 1
                let firstMessage = transport.messageCount
                await bridge.handleMessage([
                    "jsonrpc": "2.0",
                    "id": nextRequestID,
                    "method": "session/prompt",
                    "params": [
                        "sessionId": sessionID,
                        "prompt": [["type": "text", "text": line]] as [[String: Any]]
                    ] as [String: Any]
                ])
                #expect(transport.errorCode(id: nextRequestID) == nil, "\(line.debugDescription)")
                let result = try #require(transport.response(id: nextRequestID)?["result"] as? [String: Any])
                #expect(result["stopReason"] as? String == "end_turn", "\(line.debugDescription)")
                return transport.sessionUpdates(from: firstMessage)
                    .filter { $0["sessionUpdate"] as? String == "agent_message_chunk" }
                    .compactMap { ($0["content"] as? [String: Any])?["text"] as? String }
            }

            // Telegram drives the slot: every line but the ones that take it
            // back is answered with the dormant text and never reaches the
            // model, `/exit` included.
            #expect(await bridge.setTelegramDrivingForTesting(true, sessionID: sessionID))
            let refusal = ZenCODEACPBridge.acpImmediateText(ChatSlotAdmission.dormantRefusalText)
            #expect(refusal.contains("driven from Telegram"))
            for line in ["/exit", "  /EXIT  ", "/memory", "/memory context", "/artifacts", "hello"] {
                #expect(try await prompt(line) == [refusal], "\(line.debugDescription)")
            }
            #expect(await backend.prompts().isEmpty)

            // The editor drives the slot again: `/exit` is a normal prompt.
            #expect(await bridge.setTelegramDrivingForTesting(false, sessionID: sessionID))
            #expect(try await prompt("/exit") == ["reply"])
            let prompts = await backend.prompts()
            #expect(prompts.count == 1)
            #expect(prompts.first?.contains("/exit") == true)
        }
    }

    /// `/undo` with arguments in an ACP session, answered at once under the
    /// prompt's command fence: a preview is the shared text, with no patch on
    /// the wire, and writes nothing; only `/undo confirm <token>` applies it;
    /// a usage failure changes nothing; no form reaches the model; the
    /// advertised command names the forms; and while Telegram drives the slot
    /// every form is refused.
    @Test
    func undoPreviewAndConfirmationAreAnsweredWithoutPatchesOrModel() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("acp-wire-undo-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try await AppStorageDirectory.withSupportDirectoryURL(root.appendingPathComponent("support")) {
            let transport = ACPWireRecordingTransport()
            let backend = SingleReplyACPBackend()
            let bridge = try makeACPWireBridge(transport: transport, backendFactory: { _, _ in backend })
            let sessionID = "acp-wire-undo-\(UUID().uuidString)"
            let sessionConfiguration = AgentCoreSessionConfiguration(
                sessionID: sessionID,
                modelID: "test-model",
                workingDirectory: workspace,
                systemPrompt: "ACP undo baseline",
                cacheKey: nil,
                history: [],
                allowedToolNames: nil
            )
            try await bridge.sessionRunner.createSession(configuration: sessionConfiguration)
            await bridge.installTestSession(sessionConfiguration)
            let controller = try #require(await bridge.chatSessionControllerForTesting(sessionID: sessionID))
            let file = workspace.appendingPathComponent("a.txt")
            try "a0\n".write(to: file, atomically: true, encoding: .utf8)
            _ = try await ChatFileUndoControllerTests.recordTurn(on: controller, in: workspace) { turn in
                try await turn.ownWrite("a.txt", "secret a1\n")
            }

            var nextRequestID = 0
            /// Sends `line` as a prompt and returns the agent messages it wrote.
            func prompt(_ line: String) async throws -> [String] {
                nextRequestID += 1
                let firstMessage = transport.messageCount
                await bridge.handleMessage([
                    "jsonrpc": "2.0",
                    "id": nextRequestID,
                    "method": "session/prompt",
                    "params": [
                        "sessionId": sessionID,
                        "prompt": [["type": "text", "text": line]] as [[String: Any]]
                    ] as [String: Any]
                ])
                #expect(transport.errorCode(id: nextRequestID) == nil, "\(line.debugDescription)")
                let result = try #require(transport.response(id: nextRequestID)?["result"] as? [String: Any])
                #expect(result["stopReason"] as? String == "end_turn", "\(line.debugDescription)")
                return transport.sessionUpdates(from: firstMessage)
                    .filter { $0["sessionUpdate"] as? String == "agent_message_chunk" }
                    .compactMap { ($0["content"] as? [String: Any])?["text"] as? String }
            }

            let preview = try await prompt("/undo turn 1").joined()
            #expect(preview.hasPrefix("Undo preview for turn 1: nothing has changed yet.\n"))
            #expect(preview.contains("\n- restore a.txt (turn 1)\n"))
            #expect(!preview.contains("```"))
            #expect(!preview.contains("secret"))
            #expect(try String(contentsOf: file, encoding: .utf8) == "secret a1\n")
            let marker = try #require(preview.range(of: "Apply it with /undo confirm "))
            let token = String(preview[marker.upperBound...].prefix(8))
            #expect(token.count == 8)
            #expect(token.allSatisfy { $0.isHexDigit })

            #expect(try await prompt("/undo turn") == [
                "ZenCODE: /undo turn needs a turn number from /artifacts. "
                    + "Use /undo, /undo file <path>, /undo turn <n>, /undo task <id>, or /undo confirm <token>.",
            ])
            #expect(try String(contentsOf: file, encoding: .utf8) == "secret a1\n")
            #expect(try await prompt("/undo confirm \(token)") == ["File changes reverted."])
            #expect(try String(contentsOf: file, encoding: .utf8) == "a0\n")
            #expect(try await prompt("/undo confirm \(token)") == [
                "This undo preview is no longer valid: preview the undo again.",
            ])
            #expect(await backend.prompts().isEmpty)

            let epoch = await bridge.sessionEpochForTesting(sessionID: sessionID)
            await bridge.publishAvailableCommands(sessionID: sessionID, epoch: epoch)
            let advertised = transport.sessionUpdates()
                .last { $0["sessionUpdate"] as? String == "available_commands_update" }
            let undo = (advertised?["availableCommands"] as? [[String: Any]])?
                .first { $0["name"] as? String == "undo" }
            #expect((undo?["input"] as? [String: Any])?["hint"] as? String
                == "file <path>, turn <n>, task <id>, or confirm <token>")

            // Telegram drives the slot: every form of /undo is refused.
            #expect(await bridge.setTelegramDrivingForTesting(true, sessionID: sessionID))
            let refusal = ZenCODEACPBridge.acpImmediateText(ChatSlotAdmission.dormantRefusalText)
            for line in ["/undo", "/undo turn 1", "/undo file a.txt", "/undo confirm \(token)"] {
                #expect(try await prompt(line) == [refusal], "\(line.debugDescription)")
            }
            #expect(await backend.prompts().isEmpty)
        }
    }
}

/// Minimal backend whose model answers every prompt with one content event,
/// so the reply path of a turn is on the wire. It records the prompts it
/// receives.
private actor SingleReplyACPBackend: AgentRuntimeBackend {
    private var receivedPrompts: [String] = []

    /// The prompts the model received, in order.
    func prompts() -> [String] {
        receivedPrompts
    }

    func createSession(
        id _: String,
        cwd _: String,
        systemPrompt _: String?,
        history _: [AgentRuntimeMessage],
        cacheKey _: String?,
        allowedToolNames _: Set<String>?,
        thinkingSelection _: AgentThinkingSelection?,
        preserveThinking _: Bool
    ) {}

    func createSessionIfNeeded(
        id _: String,
        cwd _: String,
        systemPrompt _: String?,
        history _: [AgentRuntimeMessage],
        cacheKey _: String?,
        allowedToolNames _: Set<String>?,
        thinkingSelection _: AgentThinkingSelection?,
        preserveThinking _: Bool
    ) {}

    func updateSessionOptions(
        id _: String,
        systemPrompt _: String?,
        allowedToolNames _: Set<String>?,
        thinkingSelection _: AgentThinkingSelection?,
        preserveThinking _: Bool
    ) {}

    func closeSession(id _: String) {}
    func shutdown() async {}

    func preloadModel(
        onEvent _: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> String {
        "test-model"
    }

    func activeToolDescriptors() async -> [DirectToolDescriptor] {
        []
    }

    func sendPrompt(
        sessionID _: String,
        prompt: String,
        attachments _: [AgentRuntimeAttachment],
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> DirectAgentResponse {
        receivedPrompts.append(prompt)
        await onEvent(.content("reply"))
        return DirectAgentResponse(text: "reply", stopReason: "end_turn", modelID: "test-model")
    }
}
