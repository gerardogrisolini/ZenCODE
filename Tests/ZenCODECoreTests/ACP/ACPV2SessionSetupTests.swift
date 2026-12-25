//
//  ACPV2SessionSetupTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  session/new, session/resume without replay, and the config options of an
//  ACP v2 connection.
//

import FeatureMCPBridgeKit
import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct ACPV2SessionSetupTests {
    // MARK: - Validation

    /// JSON of the parameters a setup request adds to a valid one, or replaces
    /// in it: every one refuses the request.
    static let invalidSetups = [
        #"{"cwd":null}"#, #"{"cwd":7}"#, #"{"cwd":""}"#, #"{"cwd":"relative/path"}"#, #"{"cwd":"~/project"}"#,
        #"{"additionalDirectories":["relative"]}"#,
        #"{"systemPrompt":{"mode":"override","content":[{"type":"text","text":"x"}]}}"#,
        #"{"systemPrompt":{"mode":"append","content":[{"type":"image"}]}}"#,
        #"{"mcpServers":{}}"#, #"{"mcpServers":["server"]}"#,
        #"{"mcpServers":[{"type":"stdio","command":"/bin/a"}]}"#,
        #"{"mcpServers":[{"name":"a","command":"/bin/a"}]}"#,
        #"{"mcpServers":[{"type":"sse","name":"a","url":"https://example.invalid"}]}"#,
        #"{"mcpServers":[{"type":"_custom","name":"a"}]}"#,
        #"{"mcpServers":[{"type":"stdio","name":"a","command":"a"}]}"#,
        #"{"mcpServers":[{"type":"stdio","name":"a","command":"/bin/a","args":[1]}]}"#,
        #"{"mcpServers":[{"type":"stdio","name":"a","command":"/bin/a","env":{"KEY":"secret"}}]}"#,
        #"{"mcpServers":[{"type":"stdio","name":"a","command":"/bin/a","env":[{"name":"secret"}]}]}"#,
        #"{"mcpServers":[{"type":"http","name":"a"}]}"#,
        #"{"mcpServers":[{"type":"http","name":"a","url":"file:///tmp/a"}]}"#,
        #"{"mcpServers":[{"type":"http","name":"a","url":"https://example.invalid","headers":[{"name":"X"}]}]}"#,
        #"""
        {"mcpServers":[{"type":"stdio","name":"a","command":"/bin/a"},
                       {"type":"http","name":"a","url":"https://example.invalid"}]}
        """#,
        #"{"configOptions":{}}"#, #"{"configOptions":["model"]}"#,
        #"{"configOptions":[{"type":"id","value":"thinker"}]}"#,
        #"{"configOptions":[{"configId":"model","value":"thinker"}]}"#,
        #"{"configOptions":[{"configId":"model","type":"id"}]}"#,
        #"{"configOptions":[{"configId":"model","type":"id","value":true}]}"#,
        #"{"configOptions":[{"configId":"unknown","type":"boolean","value":"true"}]}"#,
        #"{"configOptions":[{"configId":"unknown","type":"_custom","value":"x"}]}"#,
        #"""
        {"configOptions":[{"configId":"unknown","type":"id","value":"a"},
                          {"configId":"unknown","type":"boolean","value":true}]}
        """#
    ]

    private static func object(_ json: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    @Test(arguments: invalidSetups)
    func invalidSetupIsRefusedBeforeAnythingExists(json: String) async throws {
        try await ACPV2SetupConnection.run { client in
            let extra = try Self.object(json)
            let new = await client.request("session/new", client.setup(nil, extra))
            let resume = await client.request("session/resume", client.setup("some-session", extra))
            for id in [new, resume] {
                #expect(client.transport.errorCode(id: id) == -32602)
            }
            // The two answers and the one of `initialize`, without a secret.
            #expect(client.transport.messageCount == 3)
            #expect(!"\(client.transport.decodedMessages)".contains("secret"))
            #expect(await client.bridge.sessionIDsForTesting.isEmpty)
        }
    }

    @Test(arguments: [#""start""#, "{}", #"{"type":"end"}"#, #"{"type":"_custom"}"#, #"{"type":1}"#, "[]", "false"])
    func aCursorOtherThanStartIsRefused(cursor: String) async throws {
        try await ACPV2SetupConnection.run { client in
            let sessionID = try await client.newSession()
            let index = client.transport.messageCount
            let extra = try Self.object(#"{"replayFrom":\#(cursor)}"#)
            let id = await client.request("session/resume", client.setup(sessionID, extra))
            #expect(client.transport.errorCode(id: id) == -32602)
            // The session stays active, and nothing of it is replayed.
            #expect(client.trace(from: index) == ["error -32602"])
            #expect(await client.bridge.sessionIDsForTesting == [sessionID])
        }
    }

    /// `null` is an omission wherever the schema says so, and what v2 does not
    /// define is ignored, the names and the shapes v1 also takes included.
    @Test
    func nullIsAnOmissionAndOtherParametersAreIgnored() async throws {
        try await ACPV2SetupConnection.run { client in
            let sessionID = try await client.newSession([
                "additionalDirectories": NSNull(), "mcpServers": NSNull(), "systemPrompt": NSNull(),
                "configOptions": NSNull(), "modelId": "thinker", "agentId": "nobody",
                "mcp_servers": [["name": "a"]], "history": [["role": "user", "content": "Hello"]]
            ])
            let configuration = try #require(await client.bridge.configurationForTesting(sessionID: sessionID))
            #expect(configuration.modelID == "plain")
            #expect(configuration.history.isEmpty)
            #expect(await client.bridge.requestedServerIDsForTesting(sessionID: sessionID) == [])
        }
    }

    @Test
    func serversAreReadAsTheClientWroteThem() throws {
        let servers = try ACPV2MCPServerParser.servers(from: .array([
            .object([
                "type": .string("stdio"), "name": .string("tools"), "command": .string("/bin/tools"),
                "args": .array([.string("--stdio"), .string("")]),
                "env": .array([
                    .object(["name": .string("KEY"), "value": .string("first")]),
                    .object(["name": .string("KEY"), "value": .string("")])
                ])
            ]),
            .object([
                "type": .string("http"), "name": .string("web"), "url": .string("https://example.invalid/mcp"),
                "headers": .array([
                    .object(["name": .string("Authorization"), "value": .string("Bearer x")]),
                    .object(["name": .string("accept"), "value": .string("text/html")]),
                    .object(["name": .string("MCP-Protocol-Version"), "value": .string("1")])
                ])
            ])
        ]))
        let definitions = ZenCODEACPBridge.mcpServerDefinitions(from: ["mcpServers": servers.map(\.jsonObject)])
        #expect(definitions.map(\.name) == ["tools", "web"])
        #expect(definitions.first?.configuration.executablePath == "/bin/tools")
        #expect(definitions.first?.configuration.arguments == ["--stdio", ""])
        #expect(definitions.first?.configuration.environment == ["KEY": ""])
        #expect(definitions.last?.configuration.endpointURL?.absoluteString == "https://example.invalid/mcp")
        // The transport's own headers are its own.
        #expect(definitions.last?.configuration.httpHeaders == ["Authorization": "Bearer x"])
    }

    // MARK: - New

    @Test
    func newSessionAnswersWithItsWholeState() async throws {
        try await ACPV2SetupConnection.run { client in
            let index = client.transport.messageCount
            let id = await client.request("session/new", client.setup())
            let result = try client.result(id)
            #expect(Set(result.keys) == ["sessionId", "configOptions", "availableCommands", "_meta"])
            let sessionID = try #require(result["sessionId"] as? String)

            let options = try #require(result["configOptions"] as? [[String: Any]])
            #expect(options.map { $0["configId"] as? String } == ["model"])
            #expect(options.allSatisfy { $0["id"] == nil && $0["type"] as? String == "select" })
            let commands = try #require(result["availableCommands"] as? [[String: Any]])
            #expect(!commands.isEmpty)
            #expect(commands.allSatisfy { $0["type"] as? String == "command" })

            // The answer comes first, and the commands it carries are not sent
            // again, now or with the first prompt.
            #expect(client.trace(from: index).first == "result")
            try await client.prompt("Hello", answer: "Hi", in: sessionID)
            #expect(client.updates("available_commands_update").isEmpty)
            #expect(client.updates("replay_complete").isEmpty)
        }
    }

    /// The entries apply in order: the model decides the levels. The ones the
    /// session does not accept change nothing.
    @Test
    func initialValuesApplyInOrder() async throws {
        try await ACPV2SetupConnection.run { client in
            func options(_ values: [[String: Any]]) async throws -> [String: String] {
                let index = client.transport.messageCount
                let id = await client.request("session/new", client.setup(nil, ["configOptions": values]))
                let result = try client.result(id)
                #expect(client.updates("config_option_update", from: index).isEmpty)
                let options = try #require(result["configOptions"] as? [[String: Any]])
                let sessionID = try #require(result["sessionId"] as? String)
                // The model runs what the answer says.
                let configuration = try #require(await client.bridge.configurationForTesting(sessionID: sessionID))
                #expect(options.first?["currentValue"] as? String == configuration.modelID)
                return Dictionary(uniqueKeysWithValues: options.compactMap { option in
                    guard let id = option["configId"] as? String else { return nil }
                    return (id, option["currentValue"] as? String ?? "?")
                })
            }
            let model: [String: Any] = ["configId": "model", "type": "id", "value": "thinker"]
            let level: [String: Any] = ["configId": "thinking", "type": "id", "value": "high"]
            let inOrder = try await options([model, level])
            #expect(inOrder == ["model": "thinker", "thinking": "high"])
            let levelFirst = try await options([level, model])
            #expect(levelFirst == ["model": "thinker", "thinking": "medium"])
            let notAccepted = try await options([
                ["configId": "unknown", "type": "id", "value": "x"],
                ["configId": "thinking", "type": "boolean", "value": true],
                ["configId": "model", "type": "id", "value": "gone"]
            ])
            #expect(notAccepted == ["model": "plain"])
        }
    }

    // MARK: - Resume

    @Test
    func resumeOfAnUnknownSessionNamesIt() async throws {
        try await ACPV2SetupConnection.run { client in
            let id = await client.request("session/resume", client.setup("nobody", ["replayFrom": ["type": "start"]]))
            #expect(client.transport.errorCode(id: id) == -32002)
            let error = client.transport.response(id: id)?["error"] as? [String: Any]
            #expect((error?["data"] as? [String: Any])?["sessionId"] as? String == "nobody")
            #expect(client.transport.messageCount == 2)
            #expect(await client.bridge.sessionRestores.isEmpty)
        }
    }

    /// Without `replayFrom` there is no history and no marker: the title, the
    /// state, then the answer, for a session that is active and for one that a
    /// new process finds saved.
    @Test
    func resumeWithoutReplaySynchronizesTheStateOnly() async throws {
        try await ACPV2SetupConnection.withWorkspace { workspace in
            let first = try await ACPV2SetupConnection(workspace: workspace)
            let sessionID = try await first.newSession()
            try await first.prompt("Hello", answer: "Hi", in: sessionID)
            var index = first.transport.messageCount
            let active = await first.request("session/resume", first.setup(sessionID, ["replayFrom": NSNull()]))
            #expect(first.trace(from: index) == ["session_info_update", "state idle", "result"])
            #expect(Set(try first.result(active).keys) == ["configOptions", "availableCommands", "_meta"])
            await first.bridge.shutdown()

            let second = try await ACPV2SetupConnection(workspace: workspace)
            index = second.transport.messageCount
            let restored = await second.request("session/resume", second.setup(sessionID))
            #expect(second.trace(from: index).prefix(3) == ["session_info_update", "state idle", "result"])
            #expect(second.updates("session_info_update").first?["title"] as? String == "Hello")
            #expect(Set(try second.result(restored).keys) == ["configOptions", "availableCommands", "_meta"])
            #expect(second.updates("available_commands_update").isEmpty)

            // The model goes on from the conversation.
            let (turn, _, handler) = try await second.startPrompt("More", in: sessionID)
            #expect(await second.backend.history(sessionID).map(\.content) == ["Hello", "Hi", "More"])
            turn.finish("Done")
            await handler.value
            await second.bridge.shutdown()
        }
    }

    /// A directory that is not the session's is refused: the session is not
    /// unknown, and it does not go on somewhere else than the client says.
    @Test
    func resumeInAnotherDirectoryIsRefused() async throws {
        try await ACPV2SetupConnection.withWorkspace { workspace in
            let first = try await ACPV2SetupConnection(workspace: workspace)
            let sessionID = try await first.newSession()
            try await first.prompt("Hello", answer: "Hi", in: sessionID)
            let elsewhere: [String: Any] = ["cwd": workspace.deletingLastPathComponent().path]
            let active = await first.request("session/resume", first.setup(sessionID, elsewhere))
            #expect(first.transport.errorCode(id: active) == -32602)
            // The same directory, written otherwise.
            let same = await first.request("session/resume", first.setup(sessionID, ["cwd": workspace.path + "/"]))
            _ = try first.result(same)
            await first.bridge.shutdown()

            let second = try await ACPV2SetupConnection(workspace: workspace)
            let restored = await second.request("session/resume", second.setup(sessionID, elsewhere))
            #expect(second.transport.errorCode(id: restored) == -32602)
            #expect(await second.bridge.sessionIDsForTesting.isEmpty)
            await second.bridge.shutdown()
        }
    }

    /// Until the resume succeeds the session is not active, whatever the client
    /// received of it.
    @Test
    func aSessionBeingResumedIsNotActive() async throws {
        try await ACPV2SetupConnection.withWorkspace { workspace in
            let first = try await ACPV2SetupConnection(workspace: workspace)
            let sessionID = try await first.newSession()
            try await first.prompt("Hello", answer: "Hi", in: sessionID)
            await first.bridge.shutdown()

            let second = try await ACPV2SetupConnection(workspace: workspace)
            let resume = second.start("session/resume", second.setup(sessionID, ["replayFrom": ["type": "start"]]))
            // The marker is written before the resume can have succeeded.
            await second.transport.wait { !second.updates("replay_complete").isEmpty }
            await resume.handler.value
            _ = try second.result(resume.id)

            await second.bridge.claimRestoreForTesting(of: sessionID)
            for (method, extra) in [
                ("session/prompt", ["prompt": [["type": "text", "text": "x"]]] as [String: Any]),
                ("session/set_config_option", ["configId": "model", "type": "id", "value": "thinker"])
            ] {
                let id = await second.request(method, extra.merging(["sessionId": sessionID]) { $1 })
                #expect(second.transport.errorCode(id: id) == -32002, "\(method)")
            }
            // And a second resume does not open it again.
            let again = await second.request("session/resume", second.setup(sessionID))
            #expect(second.transport.errorCode(id: again) == -32600)
            await second.bridge.shutdown()
        }
    }

    @Test
    func aDeletedSessionIsGone() async throws {
        try await ACPV2SetupConnection.run { client in
            let sessionID = try await client.newSession()
            try await client.prompt("Hello", answer: "Hi", in: sessionID)
            _ = try client.result(await client.request("session/delete", ["sessionId": sessionID]))
            let list = try client.result(await client.request("session/list", [:]))
            #expect((list["sessions"] as? [Any])?.isEmpty == true)
            let resume = await client.request("session/resume", client.setup(sessionID))
            #expect(client.transport.errorCode(id: resume) == -32002)
        }
    }

    /// The servers of the request are the whole list: none when it has none.
    /// One that does not start does not stop the session, and the user is told.
    @Test
    func resumeReplacesTheServersAndNamesTheOnesThatFail() async throws {
        try await ACPV2SetupConnection.run { client in
            let missing = client.workspace.appendingPathComponent("no-such-server").path
            let servers: [[String: Any]] = [["type": "stdio", "name": "broken", "command": missing]]
            let id = await client.request("session/new", client.setup(nil, ["mcpServers": servers]))
            let sessionID = try #require(try client.result(id)["sessionId"] as? String)
            let notice = try #require(client.updates("notice").first)
            #expect(notice["severity"] as? String == "warning")
            #expect((notice["description"] as? String)?.contains("broken") == true)

            #expect(await client.bridge.requestedServerIDsForTesting(sessionID: sessionID) == ["broken"])
            _ = try client.result(await client.request("session/resume", client.setup(sessionID)))
            #expect(await client.bridge.requestedServerIDsForTesting(sessionID: sessionID) == [])
            #expect(client.updates("notice").count == 1)
        }
    }

    /// The turn that runs goes on whatever the resume asks. One that asks for
    /// other servers fails, and changes nothing; the same servers are no change.
    @Test
    func resumeDuringATurnDoesNotChangeTheServers() async throws {
        try await ACPV2SetupConnection.run { client in
            let sessionID = try await client.newSession()
            let (turn, _, handler) = try await client.startPrompt("Hello", in: sessionID)
            let servers = [["type": "http", "name": "web", "url": "http://127.0.0.1:9/mcp"]]
            var index = client.transport.messageCount
            await client.request("session/resume", client.setup(sessionID, [
                "mcpServers": servers, "configOptions": [["configId": "model", "type": "id", "value": "thinker"]]
            ]))
            #expect(client.trace(from: index) == ["error -32602"])
            #expect(await client.bridge.requestedServerIDsForTesting(sessionID: sessionID) == [])
            #expect(await client.bridge.configurationForTesting(sessionID: sessionID)?.modelID == "plain")

            index = client.transport.messageCount
            let id = await client.request("session/resume", client.setup(sessionID, [
                "mcpServers": [], "configOptions": [["configId": "model", "type": "id", "value": "thinker"]]
            ]))
            #expect(client.trace(from: index) == ["session_info_update", "state running", "result"])
            let options = try client.result(id)["configOptions"] as? [[String: Any]]
            #expect(options?.first?["currentValue"] as? String == "thinker")
            turn.finish("Hi")
            await handler.value
            #expect(await client.bridge.configurationForTesting(sessionID: sessionID)?.modelID == "thinker")
        }
    }

    // MARK: - Options

    /// The change is accepted while a turn runs, leaves it alone, and holds for
    /// the next one.
    @Test
    func anOptionChangesWhileATurnRuns() async throws {
        try await ACPV2SetupConnection.run { client in
            let sessionID = try await client.newSession()
            let (turn, _, handler) = try await client.startPrompt("Hello", in: sessionID)
            var index = client.transport.messageCount
            func set(_ option: String, _ value: String) async -> Int {
                await client.request("session/set_config_option", [
                    "sessionId": sessionID, "configId": option, "type": "id", "value": value
                ])
            }
            let id = await set("model", "thinker")
            // The client is told as every other would be, before the answer.
            #expect(client.trace(from: index) == ["config_option_update", "result"])
            let options = try #require(try client.result(id)["configOptions"] as? [[String: Any]])
            #expect(options.map { $0["configId"] as? String } == ["model", "thinking"])
            #expect(options.map { $0["currentValue"] as? String } == ["thinker", "medium"])
            let levels = (options.last?["options"] as? [[String: Any]])?.compactMap { $0["value"] as? String }
            #expect(levels == ["off", "medium", "high"])
            let update = try #require(client.updates("config_option_update").first)
            #expect(update["configOptions"] as? NSArray == options as NSArray)

            // The same value again changes nothing.
            index = client.transport.messageCount
            _ = try client.result(await set("model", "thinker"))
            #expect(client.trace(from: index) == ["result"])
            _ = try client.result(await set("thinking", "high"))

            turn.finish("Hi")
            await handler.value
            let configuration = try #require(await client.bridge.configurationForTesting(sessionID: sessionID))
            #expect(configuration.modelID == "thinker")
            #expect(configuration.thinkingSelection == .high)
            let (next, _, nextHandler) = try await client.startPrompt("More", in: sessionID)
            #expect(await client.backend.snapshotSession(id: sessionID)?.thinkingSelection == .high)
            #expect(await client.backend.history(sessionID).map(\.content) == ["Hello", "Hi", "More"])
            next.finish("Done")
            await nextHandler.value
        }
    }

    @Test(arguments: [
        (#"{"configId":"model","type":"id","value":"gone"}"#, -32602),
        (#"{"configId":"unknown","type":"id","value":"x"}"#, -32602),
        (#"{"configId":"model","type":"boolean","value":true}"#, -32602),
        (#"{"configId":"model","type":"_custom","value":"thinker"}"#, -32602),
        (#"{"configId":"model","value":"thinker"}"#, -32602),
        (#"{"id":"model","type":"id","value":"thinker"}"#, -32602),
        (#"{"sessionId":"nobody","configId":"model","type":"id","value":"thinker"}"#, -32002),
        (#"{"sessionId":null,"configId":"model","type":"id","value":"thinker"}"#, -32602)
    ])
    func anInvalidOptionChangesNothing(json: String, code: Int) async throws {
        try await ACPV2SetupConnection.run { client in
            let sessionID = try await client.newSession()
            let index = client.transport.messageCount
            let id = await client.request(
                "session/set_config_option",
                ["sessionId": sessionID].merging(try Self.object(json)) { $1 }
            )
            #expect(client.transport.errorCode(id: id) == code)
            #expect(client.trace(from: index) == ["error \(code)"])
            #expect(await client.bridge.configurationForTesting(sessionID: sessionID)?.modelID == "plain")
        }
    }

    /// The extension that sets the model writes nothing in v1 shape either.
    @Test
    func theModelExtensionSpeaksV2() async throws {
        try await ACPV2SetupConnection.run { client in
            let sessionID = try await client.newSession()
            let index = client.transport.messageCount
            let id = await client.request("_zencode/session/set_model", ["sessionId": sessionID, "modelId": "thinker"])
            #expect(try client.result(id).isEmpty)
            #expect(client.trace(from: index) == ["config_option_update", "result"])
            let options = client.updates("config_option_update").first?["configOptions"] as? [[String: Any]]
            #expect(options?.map { $0["configId"] as? String } == ["model", "thinking"])
        }
    }

    /// The values a client opens a session with are for that session: only
    /// session/set_config_option changes the user's defaults, as in v1.
    @Test
    func initialValuesAreNotSavedAsDefaults() async throws {
        try await ACPV2SetupConnection.withWorkspace { workspace in
            try AgentSettingsManifestStore.save(AgentSettingsManifest(
                models: ACPV2SetupConnection.models, selectedModelID: "plain"
            ))
            try AgentProfileStore.save(AgentProfileStore.defaultProfiles())
            let client = try await ACPV2SetupConnection(
                workspace: workspace,
                configuration: AgentConfiguration(arguments: ["zen", "--acp", "--working-directory", workspace.path])
            )
            func selectedModelID() throws -> String? {
                try AgentSettingsManifestStore.loadRequired().selectedModelID
            }
            let sessionID = try await client.newSession([
                "configOptions": [["configId": "model", "type": "id", "value": "thinker"]]
            ])
            #expect(await client.bridge.configurationForTesting(sessionID: sessionID)?.modelID == "thinker")
            #expect(try selectedModelID() == "plain")

            _ = try client.result(await client.request("session/resume", client.setup(sessionID, [
                "configOptions": [["configId": "thinking", "type": "id", "value": "high"]]
            ])))
            #expect(await client.bridge.configurationForTesting(sessionID: sessionID)?.thinkingSelection == .high)
            #expect(try AgentSettingsManifestStore.loadRequired().selectedThinkingSelection != .high)

            // The choice of a value the session already has is a choice too.
            for (option, value) in [("model", "thinker"), ("thinking", "off")] {
                _ = try client.result(await client.request("session/set_config_option", [
                    "sessionId": sessionID, "configId": option, "type": "id", "value": value
                ]))
            }
            #expect(try selectedModelID() == "thinker")
            #expect(try AgentSettingsManifestStore.loadRequired().selectedThinkingSelection == .off)
            await client.bridge.shutdown()
        }
    }
}

private extension ZenCODEACPBridge {
    /// Claims `sessionID` as the resume that opens it does.
    func claimRestoreForTesting(of sessionID: String) {
        _ = reserveSessionRestore(sessionID, operation: .max)
    }
}
