//
//  ACPV1ClientCapabilityTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/12/26.
//
//  What an ACP v1 client reads only when it declared it in
//  `clientCapabilities.session`: the live notices and the compactions.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct ACPV1ClientCapabilityTests {
    /// Values that declare nothing.
    private static let undeclared = ["{}", #"{"session":null}"#, #"{"session":{"notices":null,"compaction":null}}"#,
                                     #"{"session":{"notices":true,"compaction":"yes"}}"#]
    private static let declared = #"{"session":{"notices":{},"compaction":{}}}"#
    private static let compaction = DirectAgentContextCompaction(
        trigger: .automatic, originalEstimatedTokenCount: 900, estimatedTokenCount: 100, contextWindowTokens: 1_000,
        summarizedMessageCount: 8, keptRecentMessageCount: 2
    )

    private static func run(
        _ capabilities: String,
        _ body: (_ client: ACPV2SetupConnection) async throws -> Void
    ) async throws {
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(capabilities.utf8))
        try await ACPV2SetupConnection.withWorkspace { workspace in
            let client = try await ACPV2SetupConnection(
                workspace: workspace, version: .v1, capabilities: try #require(value.jsonObject as? [String: Any])
            )
            try await body(client)
            await client.bridge.shutdown()
        }
    }

    private static func broken(_ client: ACPV2SetupConnection) -> [String: Any] {
        ["mcpServers": [[
            "name": "broken", "command": client.workspace.appendingPathComponent("no-such-server").path,
            "args": [String](), "env": [String](),
        ] as [String: Any]]]
    }

    /// After the answer of each request that opens the session, new, live, or
    /// saved.
    @Test
    func aServerThatDoesNotStartIsANoticeAfterTheAnswer() async throws {
        try await Self.run(Self.declared) { client in
            let sessionID = try await client.newSession(Self.broken(client))
            func expectNotice(after id: Int) throws {
                let messages = client.transport.decodedMessages
                let answer = try #require(messages.lastIndex { $0["id"] as? Int == id })
                let notices = client.updates("notice", from: answer)
                #expect(notices.map { $0["title"] as? String } == ["MCP server unavailable"])
                #expect((notices.first?["description"] as? String)?.contains("broken") == true)
                #expect(notices.first?["severity"] as? String == "warning")
            }
            try expectNotice(after: 2)

            let prompt = client.start("session/prompt", [
                "sessionId": sessionID, "prompt": [["type": "text", "text": "Hello"]],
            ])
            try await client.backend.nextTurn().finish("Hi")
            await prompt.handler.value
            // Without the server, and with it again.
            _ = try client.result(await client.request("session/load", client.setup(sessionID, ["mcpServers": [String]()])))
            try expectNotice(after: await client.request("session/load", client.setup(sessionID, Self.broken(client))))

            _ = try client.result(await client.request("session/close", ["sessionId": sessionID]))
            try expectNotice(after: await client.request("session/resume", client.setup(sessionID, Self.broken(client))))
        }
    }

    /// Before the text the model goes on with, which is another message.
    @Test
    func aCompactionIsMarkedWhereItHappened() async throws {
        try await Self.run(Self.declared) { client in
            let sessionID = try await client.newSession()
            let prompt = client.start("session/prompt", [
                "sessionId": sessionID, "prompt": [["type": "text", "text": "Hello"]],
            ])
            let turn = try await client.backend.nextTurn()
            for event in [.content("A"), .contextCompacted(Self.compaction), .content("B"),
                          .contextCompacted(Self.compaction)] as [DirectAgentEvent] {
                await turn.emit(event)
            }
            turn.finish("AB")
            await prompt.handler.value

            let kinds = ["agent_message_chunk", "compaction_update"]
            let updates = client.transport.sessionUpdates().filter { kinds.contains($0["sessionUpdate"] as? String ?? "") }
            #expect(updates.map { $0["sessionUpdate"] as? String } == [kinds[0], kinds[1], kinds[0], kinds[1]])
            #expect(Set(updates.map { ($0["messageId"] ?? $0["compactionId"]) as? String }).count == 4)
            #expect(updates.compactMap { $0["status"] as? String } == ["completed", "completed"])
        }
    }

    @Test(arguments: undeclared)
    func aClientThatDeclaresNothingReadsNeither(capabilities: String) async throws {
        try await Self.run(capabilities) { client in
            let sessionID = try await client.newSession(Self.broken(client))
            let prompt = client.start("session/prompt", [
                "sessionId": sessionID, "prompt": [["type": "text", "text": "Hello"]],
            ])
            let turn = try await client.backend.nextTurn()
            await turn.emit(.contextCompacted(Self.compaction))
            turn.finish("Hi")
            await prompt.handler.value
            #expect(client.updates("notice").isEmpty)
            #expect(client.updates("compaction_update").isEmpty)
        }
    }
}
