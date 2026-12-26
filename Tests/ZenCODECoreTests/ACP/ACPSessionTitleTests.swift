//
//  ACPSessionTitleTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/12/26.
//
//  session/set_title, on both versions of ACP: what a rename changes on disk, in
//  the session, and for the client, and what it never touches.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct ACPSessionTitleTests {
    private static func run(
        _ version: ACPProtocolVersion,
        _ body: (_ client: ACPV2SetupConnection, _ workspace: URL) async throws -> Void
    ) async throws {
        try await ACPV2SetupConnection.withWorkspace { workspace in
            let client = try await ACPV2SetupConnection(workspace: workspace, version: version)
            try await body(client, workspace)
            await client.bridge.shutdown()
        }
    }

    private static func save(
        _ sessionID: String,
        name: String,
        in workspace: URL,
        channel: String? = TerminalSavedSession.acpAutosaveChannel
    ) throws {
        let history = [AgentRuntimeMessage(role: .user, content: "Hello"), AgentRuntimeMessage(role: .assistant, content: "Hi")]
        let date = Date(timeIntervalSince1970: 60)
        _ = try TerminalSessionStore.save(TerminalSavedSession(
            name: name, sessionID: sessionID, cacheKey: "key", workingDirectoryPath: workspace.path,
            createdAt: date, savedAt: date, modelID: "thinker", agentID: nil, agentName: nil,
            selectedTools: ["shell"], selectedSkillNames: ["skill"], thinkingSelection: "high", systemPrompt: "System",
            history: history, checkpointTree: SessionCheckpointTree.fromLinearHistory(history, sessionID: sessionID),
            autosaveChannel: channel
        ))
    }

    /// The saved sessions of the workspace: the name, and `mine` for the ones the
    /// user saved.
    private static func saved(in workspace: URL) throws -> [String] {
        try TerminalSessionStore.savedSessions(for: workspace)
            .map { $0.autosaveChannel == nil ? "\($0.name) mine" : $0.name }.sorted()
    }

    private static func setTitle(
        _ title: Any,
        of sessionID: String,
        _ client: ACPV2SetupConnection
    ) async throws -> String? {
        try client.result(await client.request("session/set_title", ["sessionId": sessionID, "title": title]))["title"]
            as? String
    }

    private static func listed(_ client: ACPV2SetupConnection) async throws -> [String] {
        let result = try client.result(await client.request("session/list", [:]))
        return (result["sessions"] as? [[String: Any]] ?? []).compactMap { $0["title"] as? String }
    }

    /// Runs a whole prompt, which v1 answers at its end.
    private static func prompt(_ text: String, in sessionID: String, _ client: ACPV2SetupConnection) async throws {
        let prompt = client.start("session/prompt", ["sessionId": sessionID, "prompt": [["type": "text", "text": text]]])
        try await client.backend.nextTurn().finish("Hi")
        await prompt.handler.value
    }

    private static func titles(_ client: ACPV2SetupConnection, from index: Int = 0) -> [String?] {
        client.updates("session_info_update", from: index).map { $0["title"] as? String }
    }

    // MARK: - A saved session

    /// Nothing is opened, and nothing but the name changes.
    @Test(arguments: ACPProtocolVersion.allCases)
    func aSavedSessionIsRenamedWithoutOpeningIt(version: ACPProtocolVersion) async throws {
        try await Self.run(version) { client, workspace in
            try Self.save("s", name: "Hello", in: workspace)
            let before = try TerminalSessionStore.load(name: "Hello", workingDirectory: workspace)
            let checkpoint = TerminalSessionStore.engineCheckpointURL(name: "Hello", workingDirectory: workspace)
            try Data("kv".utf8).write(to: checkpoint)
            let count = client.transport.messageCount

            #expect(try await Self.setTitle("  OAuth\n\ttimeout ", of: "s", client) == "OAuth timeout")
            #expect(client.transport.messageCount == count + 1)
            #expect(await client.bridge.sessionIDsForTesting.isEmpty)
            #expect(try Self.saved(in: workspace) == ["OAuth timeout"])
            let after = try TerminalSessionStore.load(name: "OAuth timeout", workingDirectory: workspace)
            #expect(after == before.renamed("OAuth timeout", autosaveChannel: TerminalSavedSession.acpAutosaveChannel))
            #expect(after.savedAt == before.savedAt)
            #expect(!FileManager.default.fileExists(atPath: checkpoint.path))
            #expect(try Data(contentsOf: TerminalSessionStore.engineCheckpointURL(
                name: "OAuth timeout", workingDirectory: workspace
            )) == Data("kv".utf8))
            #expect(try await Self.listed(client) == ["OAuth timeout"])
        }
    }

    /// The name of another session is never taken, nor the one of a session the
    /// user saved, also when it is of the same conversation.
    @Test(arguments: ACPProtocolVersion.allCases)
    func aNameInUseGetsANumber(version: ACPProtocolVersion) async throws {
        try await Self.run(version) { client, workspace in
            try Self.save("s", name: "Hello", in: workspace)
            try Self.save("other", name: "Plan", in: workspace)
            try Self.save("s", name: "Copy", in: workspace, channel: nil)
            #expect(try await Self.setTitle("Plan", of: "s", client) == "Plan (2)")
            // Again: it is its own name now.
            #expect(try await Self.setTitle("Plan", of: "s", client) == "Plan (2)")
            #expect(try Self.saved(in: workspace) == ["Copy mine", "Plan", "Plan (2)"])
            #expect(try await Self.setTitle("Copy", of: "s", client) == "Copy (2)")
            #expect(try Self.saved(in: workspace) == ["Copy (2)", "Copy mine", "Plan"])
        }
    }

    // MARK: - A live session

    /// Also while a turn runs, which goes on: the title is the one of the next
    /// saves, and of the session a new process opens.
    @Test(arguments: ACPProtocolVersion.allCases)
    func aLiveSessionKeepsTheTitleItIsGiven(version: ACPProtocolVersion) async throws {
        try await Self.run(version) { client, workspace in
            let sessionID = try await client.newSession()
            try await Self.prompt("Hello", in: sessionID, client)
            #expect(try await Self.listed(client) == ["Hello"])

            let prompt = client.start("session/prompt", [
                "sessionId": sessionID, "prompt": [["type": "text", "text": "Go on"]],
            ])
            let turn = try await client.backend.nextTurn()
            let index = client.transport.messageCount
            #expect(try await Self.setTitle("OAuth", of: sessionID, client) == "OAuth")
            #expect(Self.titles(client, from: index) == ["OAuth"])
            #expect(client.updates("session_info_update", from: index).first?["updatedAt"] == nil)
            #expect(try await Self.listed(client) == ["OAuth"])
            turn.finish("Done")
            await prompt.handler.value
            #expect(try Self.saved(in: workspace) == ["OAuth"])
            #expect(try TerminalSessionStore.load(name: "OAuth", workingDirectory: workspace).messageCount == 4)
            #expect(Self.titles(client, from: index) == ["OAuth"])

            await client.bridge.shutdown()
            let next = try await ACPV2SetupConnection(workspace: workspace, version: version)
            _ = try next.result(await next.request("session/resume", next.setup(sessionID)))
            #expect(Self.titles(next) == ["OAuth"])
            await next.bridge.shutdown()
        }
    }

    /// Without a turn there is no file: the session keeps the title for the first
    /// one, no prompt changes it, and no other session gets it meanwhile.
    @Test(arguments: ACPProtocolVersion.allCases)
    func aNewSessionIsSavedUnderTheTitleItWasGiven(version: ACPProtocolVersion) async throws {
        try await Self.run(version) { client, workspace in
            let first = try await client.newSession()
            let second = try await client.newSession()
            #expect(try await Self.setTitle("OAuth", of: first, client) == "OAuth")
            #expect(try await Self.setTitle("OAuth", of: second, client) == "OAuth (2)")
            #expect(try Self.saved(in: workspace).isEmpty)
            for sessionID in [second, first] {
                try await Self.prompt("Hello", in: sessionID, client)
            }
            #expect(try Self.saved(in: workspace) == ["OAuth", "OAuth (2)"])
            #expect(Self.titles(client) == ["OAuth", "OAuth (2)"])
        }
    }

    /// A session the user saved stays as it is, also when the client goes on with
    /// its conversation.
    @Test(arguments: ACPProtocolVersion.allCases)
    func aSessionTheUserSavedKeepsItsName(version: ACPProtocolVersion) async throws {
        try await Self.run(version) { client, workspace in
            try Self.save("s", name: "Mine", in: workspace, channel: nil)
            // ACP does not list it.
            let refused = await client.request("session/set_title", ["sessionId": "s", "title": "OAuth"])
            #expect(client.transport.errorCode(id: refused) == -32002)

            _ = try client.result(await client.request("session/resume", client.setup("s")))
            #expect(try await Self.setTitle("OAuth", of: "s", client) == "OAuth")
            #expect(try Self.saved(in: workspace) == ["Mine mine", "OAuth"])
            #expect(try await Self.listed(client) == ["OAuth"])
        }
    }

    /// The close saves the turn it cancels, and the rename comes after it.
    @Test
    func aRenameWaitsForTheCloseOfTheSession() async throws {
        try await Self.run(.v2) { client, workspace in
            let sessionID = try await client.newSession()
            let (turn, _, handler) = try await client.startPrompt("Hello", in: sessionID)
            turn.windDownByHand()
            let close = await client.deliver("session/close", ["sessionId": sessionID])
            let rename = await client.deliver("session/set_title", ["sessionId": sessionID, "title": "OAuth"])
            await client.settle()
            #expect(client.transport.response(id: rename.id) == nil)
            turn.finish("Hi")
            for handler in [handler, close.handler, rename.handler] { await handler.value }
            #expect(try client.result(rename.id)["title"] as? String == "OAuth")
            #expect(try Self.saved(in: workspace) == ["OAuth"])
        }
    }

    // MARK: - What is refused

    @Test(arguments: ACPProtocolVersion.allCases)
    func anUnknownSessionAndAnInvalidTitleAreRefused(version: ACPProtocolVersion) async throws {
        try await Self.run(version) { client, workspace in
            try Self.save("s", name: "Hello", in: workspace)
            let unknown = await client.request("session/set_title", ["sessionId": "none", "title": "A"])
            #expect(client.transport.errorCode(id: unknown) == -32002)
            let error = client.transport.response(id: unknown)?["error"] as? [String: Any]
            #expect((error?["data"] as? [String: Any])?["sessionId"] as? String == "none")
            let invalid: [[String: Any]] = [
                ["sessionId": "s"], ["sessionId": "s", "title": NSNull()], ["sessionId": "s", "title": 7],
                ["sessionId": "s", "title": " \n\u{0}"], ["title": "A"],
            ]
            for params in invalid {
                let id = await client.request("session/set_title", params)
                #expect(client.transport.errorCode(id: id) == -32602, "\(params)")
            }
            // A resume has read the old name.
            await client.bridge.claimRestoreForTesting(of: "s")
            let busy = await client.request("session/set_title", ["sessionId": "s", "title": "A"])
            #expect(client.transport.errorCode(id: busy) == (version == .v2 ? -32600 : -32602))
            #expect(try Self.saved(in: workspace) == ["Hello"])
        }
    }

    @Test
    func aTitleIsOneLineAFileNameCanHold() throws {
        let cases: [(title: String, normalized: String?)] = [
            ("OAuth", "OAuth"), (" a \n\n b\tc ", "a b c"), ("a\u{1B}[31mb", "a [31mb"), ("👩‍👩‍👧 family", "👩‍👩‍👧 family"),
            ("", nil), (" \u{0}\r\n ", nil), (String(repeating: "a", count: 80), String(repeating: "a", count: 80)),
            (String(repeating: "a", count: 81), String(repeating: "a", count: 77) + "..."),
            // Cut after a space, which goes too.
            (String(repeating: "abcdefghij ", count: 9), String(repeating: "abcdefghij ", count: 6) + "abcdefghij..."),
        ]
        for (title, normalized) in cases {
            #expect(ZenCODEACPBridge.normalizedTitle(title) == normalized)
        }
        for title in [String(repeating: "漢", count: 90), String(repeating: "👩‍👩‍👧", count: 90)] {
            let normalized = try #require(ZenCODEACPBridge.normalizedTitle(title))
            #expect(normalized.utf8.count <= 160)
            #expect(TerminalSessionStore.filename(for: "\(normalized) (100)").utf8.count < 215)
        }
    }
}
