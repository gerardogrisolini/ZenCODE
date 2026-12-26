//
//  ACPCompatibilityTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 02/06/26.
//

import Foundation
@testable import ZenCODECore
import Testing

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

private extension ZenCODEACPBridge {
    /// ``installSession(configuration:selectedAgent:)`` without its result,
    /// which is not `Sendable` and so cannot leave the bridge.
    func installACPWireSession(
        configuration: AgentCoreSessionConfiguration,
        selectedAgent: AgentProfile
    ) async throws {
        _ = try await installSession(
            configuration: configuration,
            selectedAgent: selectedAgent
        )
    }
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
        for existing in ["close", "delete", "list", "options", "resume", "title"] {
            #expect(sessionCapabilities[existing] is [String: Any])
        }
        #expect(agentCapabilities["_meta"] == nil)
    }

    /// The id of a message without a method is the one of a request of the
    /// agent: an error with that id would answer a request the client never sent.
    @Test
    func malformedMessageIsAnsweredWithTheIDOfARequestOnly() async throws {
        let transport = ACPWireRecordingTransport()
        let bridge = try makeACPWireBridge(transport: transport)
        await bridge.handleLine(#"{"id":1,"result":{}}"#)
        await bridge.handleLine(#"{"id":2,"method":"session/list"}"#)
        await bridge.handleLine(#"{"jsonrpc":"2.0","id":3,"method":5}"#)
        // Nobody waits for these.
        await bridge.handleLine(#"{"jsonrpc":"2.0","id":4,"result":{}}"#)
        await bridge.handleLine(#"{"method":"session/cancel"}"#)

        let messages = transport.decodedMessages
        #expect(messages.count == 3)
        #expect(messages.first?["id"] is NSNull)
        #expect(messages.dropFirst().map { $0["id"] as? Int } == [2, 3])
        #expect(messages.allSatisfy { ($0["error"] as? [String: Any])?["code"] as? Int == -32600 })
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

            func prompt(_ line: String) async throws -> [String] {
                try await transport.prompt(line, sessionID: sessionID, on: bridge)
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
    /// prompt's command fence: a selective undo applies at once and answers the
    /// shared text, with no patch on the wire; a usage failure changes nothing;
    /// no form reaches the model; the advertised command names the forms; and
    /// while Telegram drives the slot every form is refused.
    @Test
    func selectiveUndoIsAppliedAtOnceWithoutPatchesOrModel() async throws {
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

            func prompt(_ line: String) async throws -> [String] {
                try await transport.prompt(line, sessionID: sessionID, on: bridge)
            }

            let usage = "Use /undo, /undo file <path>, /undo turn <n>, or /undo task <id>."
            #expect(try await prompt("/undo turn") == [
                "ZenCODE: /undo turn needs a turn number from /artifacts. \(usage)",
            ])
            #expect(try String(contentsOf: file, encoding: .utf8) == "secret a1\n")

            #expect(try await prompt("/undo turn 1") == ["File changes reverted."])
            #expect(try String(contentsOf: file, encoding: .utf8) == "a0\n")
            #expect(try await prompt("/undo turn 1") == ["The file changes of turn 1 were already undone."])
            #expect(await backend.prompts().isEmpty)

            let epoch = await bridge.sessionEpochForTesting(sessionID: sessionID)
            await bridge.publishAvailableCommands(sessionID: sessionID, epoch: epoch)
            let advertised = transport.sessionUpdates()
                .last { $0["sessionUpdate"] as? String == "available_commands_update" }
            let undo = (advertised?["availableCommands"] as? [[String: Any]])?
                .first { $0["name"] as? String == "undo" }
            #expect((undo?["input"] as? [String: Any])?["hint"] as? String
                == "file <path>, turn <n>, or task <id>")

            // Telegram drives the slot: every form of /undo is refused.
            #expect(await bridge.setTelegramDrivingForTesting(true, sessionID: sessionID))
            let refusal = ZenCODEACPBridge.acpImmediateText(ChatSlotAdmission.dormantRefusalText)
            for line in ["/undo", "/undo turn 1", "/undo file a.txt", "/undo task t1"] {
                #expect(try await prompt(line) == [refusal], "\(line.debugDescription)")
            }
            #expect(await backend.prompts().isEmpty)
        }
    }

    /// `/skills install` in an ACP session adds the installed skill to the
    /// skills the session runs with, whether the agent profile declares them or
    /// an earlier `/skills` chose them, and no line reaches the model.
    @Test
    func skillsInstallAddsToTheSkillsTheSessionRunsWith() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("acp-wire-skills-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try await AppStorageDirectory.withSupportDirectoryURL(root.appendingPathComponent("support")) {
            func writeSkill(_ name: String, in parent: URL) throws -> URL {
                let directory = parent.appendingPathComponent(name, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try """
                ---
                name: \(name)
                description: Test skill \(name).
                ---

                Guidance of \(name).
                """.write(
                    to: directory.appendingPathComponent("SKILL.md"),
                    atomically: true,
                    encoding: .utf8
                )
                return directory
            }

            let catalog = PromptSkillCatalog.appCatalogSearchRoots()[0]
            _ = try writeSkill("alpha", in: catalog)
            _ = try writeSkill("beta", in: catalog)
            let sources = root.appendingPathComponent("sources", isDirectory: true)
            let gamma = try writeSkill("gamma", in: sources)
            let delta = try writeSkill("delta", in: sources)
            let profile = AgentProfile(
                id: "developer",
                name: "Developer",
                role: .developer,
                skills: [AgentProfileSkill(name: "alpha"), AgentProfileSkill(name: "beta")]
            )

            let transport = ACPWireRecordingTransport()
            let backend = SingleReplyACPBackend()
            let bridge = try makeACPWireBridge(transport: transport, backendFactory: { _, _ in backend })
            let sessionID = "acp-wire-skills-\(UUID().uuidString)"
            let sessionConfiguration = AgentCoreSessionConfiguration(
                sessionID: sessionID,
                modelID: "test-model",
                workingDirectory: workspace,
                systemPrompt: "ACP skills baseline",
                cacheKey: nil,
                history: [],
                allowedToolNames: nil
            )
            try await bridge.sessionRunner.createSession(configuration: sessionConfiguration)
            try await bridge.installACPWireSession(
                configuration: sessionConfiguration,
                selectedAgent: profile
            )

            func prompt(_ line: String) async throws {
                _ = try await transport.prompt(line, sessionID: sessionID, on: bridge)
            }
            func effectiveSkillNames() async -> [String] {
                await bridge.effectiveAgentSkills(sessionID: sessionID, selectedAgent: profile)
                    .map(\.canonicalName)
            }

            try await prompt("/skills install \(gamma.path)")
            let addedToProfile = await effectiveSkillNames()
            #expect(addedToProfile == ["alpha", "beta", "gamma"])

            try await prompt("/skills beta")
            let chosen = await effectiveSkillNames()
            #expect(chosen == ["beta"])
            try await prompt("/skills install \(delta.path)")
            let addedToChoice = await effectiveSkillNames()
            #expect(addedToChoice == ["beta", "delta"])

            #expect(await backend.prompts().isEmpty)
        }
    }

    /// `/skills none` is restored as a choice after `zen --acp` restarted. A
    /// session without any `/skills`, and a file whose empty selection does
    /// not say it was chosen, come back with the skills of the profile.
    @Test
    func skillsNoneSurvivesARestartOnlyWhenTheFileSaysItWasChosen() async throws {
        try await withSkillSelectionWorkspace { workspace, profile in
            let transport = ACPWireRecordingTransport()
            let first = try makeSkillSelectionBridge(
                profile,
                transport: transport,
                backend: SingleReplyACPBackend()
            )
            // Opens a session, runs `line` in it, and saves it as a turn does.
            func savedSessionID(after line: String?) async throws -> String {
                let session = try await openAdditionalDirectoriesSession(first, workspace: workspace)
                if let line {
                    _ = try await transport.prompt(line, sessionID: session.sessionID, on: first)
                }
                let epoch = await first.sessionEpochForTesting(sessionID: session.sessionID)
                await first.saveSession(
                    sessionID: session.sessionID,
                    epoch: epoch,
                    snapshot: endOfTurnSnapshot(of: session)
                )
                return session.sessionID
            }
            let none = try await savedSessionID(after: "/skills none")
            let untouched = try await savedSessionID(after: nil)
            await first.shutdown()

            #expect(try await restoredSkillNames(of: none, in: workspace, profile: profile) == [])
            #expect(try await restoredSkillNames(of: untouched, in: workspace, profile: profile) == ["alpha"])

            // The same file without the key, as files were written before it.
            let file = try #require(TerminalSessionStore.autosavedSessionFiles(
                sessionID: none,
                autosaveChannel: TerminalSavedSession.acpAutosaveChannel
            ).first)
            var propertyList = try #require(
                try PropertyListSerialization.propertyList(
                    from: Data(contentsOf: file.url),
                    format: nil
                ) as? [String: Any]
            )
            #expect(propertyList.removeValue(forKey: "skillSelectionIsExplicit") != nil)
            try PropertyListSerialization.data(
                fromPropertyList: propertyList,
                format: .binary,
                options: 0
            ).write(to: file.url)

            #expect(try await restoredSkillNames(of: none, in: workspace, profile: profile) == ["alpha"])
        }
    }

    /// `/skills` saves the conversation as soon as it applies a selection, so
    /// the choice survives a process that ends before another turn.
    @Test
    func skillsSelectionIsSavedWithoutWaitingForATurn() async throws {
        try await withSkillSelectionWorkspace { workspace, profile in
            let transport = ACPWireRecordingTransport()
            let backend = SingleReplyACPBackend()
            let first = try makeSkillSelectionBridge(profile, transport: transport, backend: backend)
            let sessionID = "acp-wire-skills-save-\(UUID().uuidString)"
            // A conversation the client brings: something to save, and no turn.
            try await first.resumeSession(
                id: nil,
                params: acpSessionRequest(
                    workspace: workspace,
                    sessionID: sessionID,
                    withHistory: true,
                    extra: [:]
                )
            )
            #expect(await first.savedACPSession(id: sessionID, workingDirectory: workspace) == nil)

            _ = try await transport.prompt("/skills beta", sessionID: sessionID, on: first)

            let saved = try #require(await first.savedACPSession(id: sessionID, workingDirectory: workspace))
            #expect(saved.selectedSkillNames == ["beta"])
            #expect(saved.skillSelectionIsExplicit == true)
            #expect(saved.history.map(\.content) == ["Hello", "Hi"])
            #expect(await backend.prompts().isEmpty)
            await first.shutdown()

            #expect(try await restoredSkillNames(of: sessionID, in: workspace, profile: profile) == ["beta"])
        }
    }

    /// Runs `body` with a workspace and a support directory of its own, never
    /// the real `~/.zencode`, whose catalog holds `alpha` and `beta`, and with
    /// an agent profile that declares `alpha`.
    private func withSkillSelectionWorkspace(
        _ body: (URL, AgentProfile) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("acp-wire-skill-selection-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try await AppStorageDirectory.withSupportDirectoryURL(root.appendingPathComponent("support")) {
            for name in ["alpha", "beta"] {
                let directory = PromptSkillCatalog.appCatalogSearchRoots()[0]
                    .appendingPathComponent(name, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try "---\nname: \(name)\ndescription: Test skill \(name).\n---\n\nGuidance of \(name).\n"
                    .write(
                        to: directory.appendingPathComponent("SKILL.md"),
                        atomically: true,
                        encoding: .utf8
                    )
            }
            try await body(workspace, AgentProfile(
                id: "developer",
                name: "Developer",
                role: .developer,
                skills: [AgentProfileSkill(name: "alpha")]
            ))
        }
    }

    private func makeSkillSelectionBridge(
        _ profile: AgentProfile,
        transport: ACPWireRecordingTransport,
        backend: SingleReplyACPBackend
    ) throws -> ZenCODEACPBridge {
        try makeBridge(
            models: [
                AgentSettingsModelManifest(
                    id: "test-model",
                    kind: .remoteAPI,
                    modelID: "local/test-model"
                )
            ],
            availableAgents: [profile],
            backendFactory: { _, _ in backend },
            writer: ACPWriter(sink: transport.sink)
        )
    }

    /// The skills the session `sessionID` runs with once a second bridge, as
    /// `zen --acp` after a restart, restored it from its saved file.
    private func restoredSkillNames(
        of sessionID: String,
        in workspace: URL,
        profile: AgentProfile
    ) async throws -> [String] {
        let restarted = try makeSkillSelectionBridge(
            profile,
            transport: ACPWireRecordingTransport(),
            backend: SingleReplyACPBackend()
        )
        try await restarted.resumeSession(
            id: nil,
            params: acpSessionRequest(
                workspace: workspace,
                sessionID: sessionID,
                withHistory: false,
                extra: [:]
            )
        )
        #expect(await restarted.selectedAgentIDForTesting(sessionID: sessionID) == profile.id)
        let names = await restarted.effectiveAgentSkills(sessionID: sessionID, selectedAgent: profile)
            .map(\.canonicalName)
        await restarted.shutdown()
        return names
    }
}

/// Minimal backend whose model answers every prompt with one content event,
/// so the reply path of a turn is on the wire. It records the prompts it
/// receives.
private actor SingleReplyACPBackend: InertAgentBackend {
    private var receivedPrompts: [String] = []

    /// The prompts the model received, in order.
    func prompts() -> [String] {
        receivedPrompts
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
