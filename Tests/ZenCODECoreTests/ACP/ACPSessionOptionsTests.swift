//
//  ACPSessionOptionsTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/12/26.
//
//  session/options, on both versions of ACP: it answers what the setup of the
//  session answers, and opens nothing. And the initial values of the options that
//  an ACP v1 client gives as it opens a session.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct ACPSessionOptionsTests {
    private static func run(
        _ version: ACPProtocolVersion,
        _ body: (_ client: ACPV2SetupConnection) async throws -> Void
    ) async throws {
        try await ACPV2SetupConnection.withWorkspace { workspace in
            let client = try await ACPV2SetupConnection(workspace: workspace, version: version)
            try await body(client)
            await client.bridge.shutdown()
        }
    }

    private static func save(_ sessionID: String, in workspace: URL, modelID: String = "thinker") throws {
        let history = [AgentRuntimeMessage(role: .user, content: "Hello"), AgentRuntimeMessage(role: .assistant, content: "Hi")]
        _ = try TerminalSessionStore.save(TerminalSavedSession(
            name: "Saved \(sessionID)", sessionID: sessionID, cacheKey: nil, workingDirectoryPath: workspace.path,
            createdAt: Date(), savedAt: Date(), modelID: modelID, agentID: nil, agentName: nil,
            selectedTools: [], selectedSkillNames: [], thinkingSelection: "high", systemPrompt: nil,
            history: history, checkpointTree: SessionCheckpointTree.fromLinearHistory(history, sessionID: sessionID),
            autosaveChannel: TerminalSavedSession.acpAutosaveChannel
        ))
    }

    /// The members both answers have, as JSON with sorted keys.
    private static func startingState(_ result: [String: Any]) -> [String: String] {
        ["configOptions", "availableCommands", "modes"].reduce(into: [:]) { state, name in
            state[name] = result[name].map { value in
                let data = try? JSONSerialization.data(withJSONObject: value, options: .sortedKeys)
                return String(decoding: data ?? Data(), as: UTF8.self)
            }
        }
    }

    /// The current value of each option, by its id.
    private static func values(_ result: [String: Any]) -> [String: String] {
        (result["configOptions"] as? [[String: Any]] ?? []).reduce(into: [:]) { values, option in
            if let id = (option["configId"] ?? option["id"]) as? String {
                values[id] = option["currentValue"] as? String
            }
        }
    }

    /// Everything on disk but the lock that every read of the settings takes.
    private static func files(in workspace: URL) -> [String] {
        let root = workspace.deletingLastPathComponent()
        return (FileManager.default.subpaths(atPath: root.path) ?? [])
            .filter { !["support", "support/.manifests.lock"].contains($0) }.sorted()
    }

    // MARK: - session/options

    @Test(arguments: ACPProtocolVersion.allCases)
    func aNewSessionStartsWithTheOptionsItWasToldOf(version: ACPProtocolVersion) async throws {
        try await Self.run(version) { client in
            let files = Self.files(in: client.workspace)
            let options = try client.result(await client.request("session/options", client.setup()))
            #expect(Set(options.keys) == [version == .v2 ? "availableCommands" : "modes", "configOptions"])
            // Only the answers of `initialize` and of this one.
            #expect(client.transport.messageCount == 2)
            #expect(await client.bridge.sessionIDsForTesting.isEmpty)
            #expect(Self.files(in: client.workspace) == files)

            let session = try client.result(await client.request("session/new", client.setup()))
            #expect(Self.startingState(options) == Self.startingState(session))
            #expect(Self.values(options)["model"] == "plain")
        }
    }

    /// The saved model, or the default when the catalog has it no more.
    @Test(arguments: ACPProtocolVersion.allCases, ["thinker", "gone"])
    func aSavedSessionHasTheOptionsOfItsResume(version: ACPProtocolVersion, modelID: String) async throws {
        try await Self.run(version) { client in
            try Self.save("s", in: client.workspace, modelID: modelID)
            let files = Self.files(in: client.workspace)
            let options = try client.result(await client.request("session/options", client.setup("s")))
            #expect(client.transport.messageCount == 2)
            #expect(await client.bridge.sessionIDsForTesting.isEmpty)
            #expect(Self.files(in: client.workspace) == files)
            #expect(Self.values(options) == (modelID == "gone" ? ["model": "plain"] : ["model": "thinker", "thinking": "high"]))

            let resumed = try client.result(await client.request("session/resume", client.setup("s")))
            #expect(Self.startingState(options) == Self.startingState(resumed))
        }
    }

    @Test(arguments: ACPProtocolVersion.allCases)
    func aLiveSessionHasTheOnesItRunsWith(version: ACPProtocolVersion) async throws {
        try await Self.run(version) { client in
            let sessionID = try await client.newSession()
            _ = try client.result(await client.request("session/set_config_option", [
                "sessionId": sessionID, "configId": "model", "type": "id", "value": "thinker",
            ]))
            let index = client.transport.messageCount
            let options = try client.result(await client.request("session/options", client.setup(sessionID)))
            #expect(Self.values(options) == ["model": "thinker", "thinking": "medium"])
            #expect(client.transport.messageCount == index + 1)
        }
    }

    @Test(arguments: ACPProtocolVersion.allCases)
    func whatNamesNoSessionIsRefused(version: ACPProtocolVersion) async throws {
        try await Self.run(version) { client in
            let other = client.workspace.appendingPathComponent("other", isDirectory: true)
            try Self.save("elsewhere", in: other)
            let live = try await client.newSession()
            func code(_ params: [String: Any]) async -> Int? {
                client.transport.errorCode(id: await client.request("session/options", params))
            }
            #expect(await code(client.setup("none")) == -32002)
            // As the resume of each version answers.
            #expect(await code(client.setup("elsewhere")) == (version == .v2 ? -32602 : -32002))
            #expect(await code(["sessionId": live, "cwd": other.path]) == (version == .v2 ? -32602 : nil))
            let invalid: [[String: Any]] = [
                [:], ["cwd": "relative"], ["cwd": 7], ["cwd": client.workspace.path, "sessionId": 7],
                ["cwd": client.workspace.path, "additionalDirectories": ["relative"]],
            ]
            for params in invalid {
                #expect(await code(params) == -32602, "\(params)")
            }
            #expect(await code(["cwd": client.workspace.path, "sessionId": NSNull()]) == nil)
        }
    }

    // MARK: - Initial values on ACP v1

    /// In order: the model decides the levels the next value can be. What the
    /// session does not accept is ignored, and the answer says what it has.
    @Test
    func aV1SessionOpensWithTheValuesItCanHave() async throws {
        let cases: [(values: String, result: [String: String])] = [
            (#"[{"configId":"model","value":"thinker"},{"configId":"thinking","value":"high"}]"#,
             ["model": "thinker", "thinking": "high"]),
            (#"[{"configId":"thinking","value":"high"},{"configId":"model","value":"thinker"}]"#,
             ["model": "thinker", "thinking": "medium"]),
            (#"[{"configId":"model","value":"gone"},{"configId":"other","value":"x"}]"#, ["model": "plain"]),
            (#"[{"configId":"model","type":"boolean","value":true}]"#, ["model": "plain"]),
            (#"[{"configId":"model","type":"future","value":"thinker"}]"#, ["model": "thinker", "thinking": "medium"]),
            ("[]", ["model": "plain"]), ("null", ["model": "plain"]),
        ]
        try await Self.run(.v1) { client in
            for (values, result) in cases {
                let options = try JSONDecoder().decode(JSONValue.self, from: Data(values.utf8)).jsonObject
                let session = try client.result(await client.request("session/new", client.setup(nil, ["configOptions": options])))
                #expect(Self.values(session) == result, "\(values)")
            }
            #expect(client.updates("config_option_update").isEmpty)
        }
    }

    @Test(arguments: [
        #"{}"#, #"["model"]"#, #"[{"value":"thinker"}]"#, #"[{"configId":"model"}]"#, #"[{"configId":"model","value":7}]"#,
        #"[{"configId":"x","type":"boolean","value":"true"}]"#,
        #"[{"configId":"model","value":"plain"},{"configId":"model","value":"thinker"}]"#,
    ], ["session/new", "session/load", "session/resume"])
    func aMalformedValueRefusesAV1Setup(values: String, method: String) async throws {
        try await Self.run(.v1) { client in
            try Self.save("s", in: client.workspace)
            let options = try JSONDecoder().decode(JSONValue.self, from: Data(values.utf8)).jsonObject
            let id = await client.request(method, client.setup(method == "session/new" ? nil : "s", ["configOptions": options]))
            #expect(client.transport.errorCode(id: id) == -32602)
            #expect(await client.bridge.sessionIDsForTesting.isEmpty)
        }
    }

    /// On top of what the session has: saved, live, and live with a prompt that
    /// runs, when it keeps its own.
    @Test(arguments: ["session/load", "session/resume"])
    func aV1RestoreAppliesTheValuesToTheSession(method: String) async throws {
        try await Self.run(.v1) { client in
            try Self.save("s", in: client.workspace)
            func restore(_ values: [String: String]) async throws -> [String: String] {
                let options = values.sorted { $0.key < $1.key }.map { ["configId": $0.key, "value": $0.value] }
                let id = await client.request(method, client.setup("s", ["configOptions": options]))
                return Self.values(try client.result(id))
            }
            #expect(try await restore(["thinking": "off"]) == ["model": "thinker", "thinking": "off"])
            #expect(try await restore(["thinking": "medium"]) == ["model": "thinker", "thinking": "medium"])
            #expect(try await restore([:]) == ["model": "thinker", "thinking": "medium"])

            let prompt = client.start("session/prompt", [
                "sessionId": "s", "prompt": [["type": "text", "text": "Go on"]],
            ])
            let turn = try await client.backend.nextTurn()
            #expect(try await restore(["model": "plain"]) == ["model": "thinker", "thinking": "medium"])
            turn.finish("Done")
            await prompt.handler.value
            #expect(try client.result(prompt.id)["stopReason"] as? String == "end_turn")
            #expect(try await restore(["model": "plain"]) == ["model": "plain"])
            #expect(client.updates("config_option_update").isEmpty)
            // The conversation is the same, whatever model goes on with it.
            #expect(await client.backend.history("s").map(\.content) == ["Hello", "Hi", "Go on", "Done"])
        }
    }
}
