//
//  ACPV1ChildSessionTestSupport.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  A session of an ACP v1 client that reads child sessions. It sends, and reads
//  the wire, as the one of ACP v2 (`ACPV2PromptTestSession`).
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

extension ACPV2PromptTestSession {
    /// Runs `body` with an open session, then checks that the whole wire keeps
    /// the rules of the child sessions (`ACPV2WireRules+V1.swift`).
    static func runV1(
        isAssistant: Bool = false,
        capabilities: [String: JSONValue] = [:],
        _ body: (ACPV2PromptTestSession) async throws -> Void
    ) async throws {
        let capabilities = capabilities.merging(["subagents": .object([:])]) { given, _ in given }
        try await ACPSubAgentTestSession.run(isAssistant: isAssistant, capabilities: capabilities) { played in
            let session = ACPV2PromptTestSession(played: played, version: .v1)
            try await withTaskCancellationHandler {
                try await body(session)
            } onCancel: {
                Task { await played.abandon() }
            }
            try Task.checkCancellation()
            await session.settle()
            try session.expectChildSessionRules(isWhole: await !session.bridge.isShutDown)
        }
    }

    /// Runs `body` with an agent that works, after the prompt that started it was
    /// answered.
    static func runV1(
        withAgent name: String,
        capabilities: [String: JSONValue] = [:],
        _ body: (ACPV2PromptTestSession, PlayedTurn) async throws -> Void
    ) async throws {
        try await runV1(capabilities: capabilities) { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let agent = try await turn.inTurn { try await session.played.startAgent(name) }
            turn.finish("Done")
            await handler.value
            await session.transport.wait { session.tree().contains("root: mirror \(name) running") }
            try await body(session, agent)
        }
    }

    /// Sends a `session/load` or a `session/resume` of the session.
    func restore(_ method: String, id: Int) async throws -> Task<Void, Never> {
        try await deliver(method, id: .number(Double(id)), params: [
            "cwd": .string(played.workspace.path), "mcpServers": .array([]),
        ])
    }

    /// The position of the answer to the request `id` on the wire.
    func position(ofAnswer id: Int) -> Int? {
        transport.decodedMessages.firstIndex { message in
            message["method"] == nil && (message["id"] as? NSNumber)?.intValue == id
        }
    }

    /// The `subagent_update` of the child `childID` in the messages of `range`.
    func announcements(of childID: String, in range: Range<Int>) -> [[String: Any]] {
        transport.decodedMessages[range].compactMap { message in
            guard let update = (message["params"] as? [String: Any])?["update"] as? [String: Any],
                  update["sessionUpdate"] as? String == "subagent_update",
                  update["sessionId"] as? String == childID else { return nil }
            return update
        }
    }
}
