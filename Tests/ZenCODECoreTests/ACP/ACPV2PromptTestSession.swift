//
//  ACPV2PromptTestSession.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  The client side of an ACP v2 session whose turns the test plays by hand
//  (`ACPSubAgentTestSession`): it sends messages as the input loop of the agent
//  delivers them, and reads the wire as a trace of short lines.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

extension ZenCODEACPBridge {
    /// Delivers one message as the input loop does: its handler runs up to its
    /// first suspension before this returns, so the messages are received in
    /// the order of the calls.
    func deliver(_ message: [String: JSONValue]) throws -> Task<Void, Never> {
        let line = String(decoding: try JSONEncoder().encode(JSONValue.object(message)), as: UTF8.self)
        return Task.immediate { await self.handleLine(line) }
    }

    /// Delivers `message` in the very step in which the queued prompts have all
    /// left the queue: the message of the last one is inserted, and its answer
    /// may not be written yet.
    func deliverOnceTheQueueIsEmpty(_ message: [String: JSONValue]) async throws -> Task<Void, Never> {
        while !promptQueue.isEmpty { await Task.yield() }
        return try deliver(message)
    }

    /// Registers a startup offer of old task graphs the client never answers.
    func offerTaskGraphsForTesting(sessionID: String) {
        guard let epoch = sessions[sessionID]?.epoch else { return }
        let task = Task {
            let (never, end) = AsyncStream.makeStream(of: Void.self)
            for await _ in never {}
            end.finish()
            finishResumableTaskGraphOffer(sessionID: sessionID, epoch: epoch)
        }
        resumableTaskGraphOffers[sessionID] = ResumableTaskGraphOffer(epoch: epoch, task: task)
    }
}

extension ACPPromptQueue {
    var isEmpty: Bool {
        var queue = self
        return queue.takeAll().isEmpty
    }
}

struct ACPV2PromptTestSession: Sendable {
    let played: ACPSubAgentTestSession

    var bridge: ZenCODEACPBridge { played.bridge }
    var transport: ACPWireRecordingTransport { played.transport }
    var sessionID: String { played.sessionID }

    /// Runs `body` with an open session, then checks that the whole wire keeps
    /// the rules of the protocol.
    static func run(_ body: (ACPV2PromptTestSession) async throws -> Void) async throws {
        try await ACPSubAgentTestSession.run(version: .v2) { played in
            let session = ACPV2PromptTestSession(played: played)
            // An event that never comes fails the test at its time limit: the
            // handlers it waits for end with the bridge.
            try await withTaskCancellationHandler {
                try await body(session)
            } onCancel: {
                Task { await played.abandon() }
            }
            try Task.checkCancellation()
            await session.settle()
            // A shutdown closes the transport: it ends nothing on the wire.
            session.expectProtocolRules(endsIdle: await !session.bridge.isShutDown)
        }
    }

    // MARK: - Sending

    func deliver(_ method: String, id: JSONValue? = nil, params: [String: JSONValue]) async throws -> Task<Void, Never> {
        try await bridge.deliver(message(method, id: id, params: params))
    }

    func message(_ method: String, id: JSONValue? = nil, params: [String: JSONValue] = [:]) -> [String: JSONValue] {
        var message: [String: JSONValue] = [
            "jsonrpc": .string("2.0"),
            "method": .string(method),
            "params": .object(params.merging(["sessionId": .string(sessionID)]) { given, _ in given }),
        ]
        message["id"] = id
        return message
    }

    /// Sends a prompt and returns the task of its handler, which ends with the
    /// turn. The prompt is in the queue when this returns.
    @discardableResult
    func prompt(_ text: String, id: Int, key: String? = nil) async throws -> Task<Void, Never> {
        var params: [String: JSONValue] = ["prompt": .array([.object(["type": .string("text"), "text": .string(text)])])]
        params["idempotencyKey"] = key.map(JSONValue.string)
        return try await deliver("session/prompt", id: .number(Double(id)), params: params)
    }

    @discardableResult
    func cancel() async throws -> Task<Void, Never> {
        try await deliver("session/cancel", params: [:])
    }

    @discardableResult
    func cancelRequest(_ id: Int) async throws -> Task<Void, Never> {
        try await deliver("$/cancel_request", params: ["requestId": .number(Double(id))])
    }

    /// Answers the permission request `id` of the agent.
    func answerPermission(_ id: Int, _ optionID: String) async throws {
        try await bridge.deliver([
            "jsonrpc": .string("2.0"),
            "id": .number(Double(id)),
            "result": .object(["outcome": .object([
                "outcome": .string("selected"), "optionId": .string(optionID),
            ])]),
        ]).value
    }

    // MARK: - Playing

    /// Asks the client a permission for `toolCallID` as a tool of `turn` does.
    func askPermission(
        _ toolCallID: String,
        in turn: PlayedTurn,
        delegatedIdentity: AgentToolAuthorizationRequest.DelegatedIdentity? = nil
    ) async -> Task<ChatConsentDecision?, Never> {
        let consent = await ACPConsentHost(writer: bridge.writer, presentation: bridge.permissionPresentation())
        let request = AgentToolAuthorizationRequest(
            sessionID: delegatedIdentity == nil ? sessionID : "child",
            toolCallID: toolCallID,
            toolName: "local.exec",
            title: "Run git",
            kind: "execute",
            command: "git push",
            workingDirectory: played.workspace.path,
            delegatedIdentity: delegatedIdentity
        )
        return turn.runTool { await consent.requestToolConsent(request) }
    }

    /// Plays every turn of the session's own agent until the task is cancelled:
    /// one call that completes, and one the turn leaves open.
    func playEveryRootTurn() async {
        var count = 0
        while let turn = try? await played.nextRootTurn() {
            count += 1
            await turn.run(Self.toolCall("done_\(count)"), result: Self.toolResult)
            await turn.emit(.toolCallStarted(Self.toolCall("open_\(count)")))
            turn.finish("Done")
        }
    }

    static func toolCall(_ id: String, _ name: String = "local.exec") -> DirectAgentToolCall {
        DirectAgentToolCall(id: id, name: name, argumentsObject: [:], argumentsJSON: "{}")
    }

    static let toolResult = DirectAgentToolResult(output: "done", summary: "done")

    /// Lets whatever can run now run, through every actor a prompt goes
    /// through: work that must not have started had its chance.
    func settle() async {
        for _ in 0..<50 {
            _ = await bridge.isShutDown
            _ = await bridge.host.isShutDown
            await bridge.writer.failNoRequestForTesting()
            await Task.yield()
        }
    }

    // MARK: - Reading

    /// Waits until the trace has `line`.
    func wait(for line: String, from index: Int = 0) async {
        await transport.wait { trace(from: index).contains(line) }
    }

    /// What the client received, one line per message, from the message at
    /// `index` on:
    ///
    /// - `inserted <id>`, `ok <id>`, `error <id> <code>`: a response;
    /// - `user <text>`, `text <text>`, `tool <id> <status>`: an update;
    /// - `running`, `requires_action`, `idle <reason>`, with the background
    ///   list, when there is one, as ` [<id>, …]`: a state;
    /// - `ask <id>`: a permission request; `withdraw <id>`: its cancellation.
    func trace(from index: Int = 0) -> [String] {
        transport.decodedMessages.dropFirst(index).compactMap(Self.line(of:))
    }

    /// The trace without what the turns show besides.
    func lifecycle(from index: Int = 0) -> [String] {
        trace(from: index).filter { line in
            !["text ", "tool "].contains { line.hasPrefix($0) }
        }
    }

    private static func line(of message: [String: Any]) -> String? {
        let id = message["id"].map { "\($0)" } ?? ""
        if let error = message["error"] as? [String: Any] {
            return "error \(id) \(error["code"] ?? "")"
        }
        if let result = message["result"] as? [String: Any] {
            guard id != "1", id != "initialize" else { return nil }
            return result["messageId"] == nil ? "ok \(id)" : "inserted \(id)"
        }
        let params = message["params"] as? [String: Any]
        switch message["method"] as? String {
        case "session/request_permission": return "ask \(id)"
        case "$/cancel_request": return "withdraw \(params?["requestId"] ?? "")"
        case "session/update": return (params?["update"] as? [String: Any]).flatMap(line(ofUpdate:))
        default: return nil
        }
    }

    private static func line(ofUpdate update: [String: Any]) -> String? {
        switch update["sessionUpdate"] as? String {
        case "user_message":
            return "user \((update["content"] as? [[String: Any]])?.first?["text"] ?? "")"
        case "agent_message_chunk":
            return "text \((update["content"] as? [String: Any])?["text"] ?? "")"
        case "tool_call_update":
            return "tool \(update["toolCallId"] ?? "") \(update["status"] ?? "")"
        case "state_update":
            let state = [update["state"], update["stopReason"]].compactMap { $0 as? String }.joined(separator: " ")
            let background = backgroundIDs(of: update)
            return background.isEmpty ? state : "\(state) [\(background.joined(separator: ", "))]"
        default:
            return nil
        }
    }

    private static func backgroundIDs(of update: [String: Any]) -> [String] {
        (update["background"] as? [[String: Any]] ?? []).compactMap { $0["toolCallId"] as? String }
    }

    /// The id the prompt `id` was answered with.
    func messageID(ofPrompt id: Int) -> String? {
        (transport.response(id: id)?["result"] as? [String: Any])?["messageId"] as? String
    }

    func updates(_ kind: String) -> [[String: Any]] {
        transport.sessionUpdates().filter { $0["sessionUpdate"] as? String == kind }
    }

    // MARK: - The rules

    /// Checks the rules every trace keeps, whatever happened: a request has one
    /// answer, an inserted message is reported once and with the id of its
    /// answer, foreground intervals never overlap, a call does not change once
    /// it is final, no call of a turn outlives it, and the background list names
    /// only calls that are known and not final.
    func expectProtocolRules(endsIdle: Bool) {
        var answered = Set<String>()
        var insertedIDs: [String] = []
        var reportedIDs: [String] = []
        var statuses: [String: String] = [:]
        var isActive = false
        func isFinal(_ status: String?) -> Bool {
            ["completed", "failed", "cancelled"].contains(status)
        }
        for message in transport.decodedMessages {
            if message["method"] == nil, let id = message["id"] {
                #expect(answered.insert("\(id)").inserted, "\(id) is answered once")
                if let messageID = (message["result"] as? [String: Any])?["messageId"] as? String {
                    insertedIDs.append(messageID)
                }
            }
            guard let update = (message["params"] as? [String: Any])?["update"] as? [String: Any] else { continue }
            switch update["sessionUpdate"] as? String {
            case "user_message":
                #expect(!isActive, "a message is inserted between two turns")
                reportedIDs.append(update["messageId"] as? String ?? "")
            case "tool_call_update":
                let id = update["toolCallId"] as? String ?? ""
                #expect(!isFinal(statuses[id]), "\(id) does not change after its final state")
                statuses[id] = update["status"] as? String ?? statuses[id]
            case "state_update":
                #expect(update["background"] != nil, "every state reports the background")
                for id in Self.backgroundIDs(of: update) {
                    #expect(["pending", "in_progress"].contains(statuses[id]), "\(id) is known and not final")
                }
                isActive = update["state"] as? String != "idle"
                let openIDs = statuses.filter { !$0.key.hasPrefix("acp:") && !isFinal($0.value) }.keys.sorted()
                #expect(isActive || openIDs.isEmpty, "a turn ends the calls it started")
            default:
                break
            }
        }
        #expect(!isActive || !endsIdle, "the session ends idle")
        #expect(Set(reportedIDs).count == reportedIDs.count)
        #expect(Set(reportedIDs) == Set(insertedIDs))
    }
}

private extension ACPWriter {
    /// A turn of the writer's actor that does nothing.
    func failNoRequestForTesting() {}
}

/// SplitMix64: the same seed gives the same sequence.
struct ACPV2TestRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
