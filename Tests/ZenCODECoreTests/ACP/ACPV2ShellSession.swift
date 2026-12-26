//
//  ACPV2ShellSession.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  An ACP v2 session whose agents run real shell commands in the background,
//  and its client, which folds the wire into terminals.
//

#if os(macOS) || os(Linux)
import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

extension ZenCODEACPBridge {
    /// Stops the processes of the live incarnation of `sessionID`, as its close
    /// does.
    func stopBackgroundProcessesForTesting(sessionID: String) async {
        guard let epoch = sessions[sessionID]?.epoch else { return }
        await stopBackgroundProcesses(sessionID: sessionID, epoch: epoch)
    }
}

/// An ACP v2 session whose agents run real shell commands.
struct ACPV2ShellSession {
    /// A terminal as a client keeps it.
    struct Terminal {
        var command: String?
        var workingDirectory: String?
        var output = Data()
        var exitStatus: [String: Any]?
    }

    let session: ACPV2PromptTestSession
    let registry: DirectExecJobRegistry
    let root: DirectToolExecutor

    var workspace: URL { session.played.workspace }

    init(session: ACPV2PromptTestSession) async {
        self.session = session
        registry = await session.bridge.sessionRunner.execJobRegistry
        root = Self.executor(registry: registry, workspace: session.played.workspace)
    }

    /// Runs `body` with an open session, then checks that the whole wire keeps
    /// the rules of the protocol, and leaves no process behind.
    static func run(_ body: (ACPV2ShellSession) async throws -> Void) async throws {
        try await ACPV2PromptTestSession.run { session in
            try await run(body, in: session)
        }
    }

    /// ``run(_:)`` for a session whose history is replayed: the rules of the
    /// turns do not hold for a wire that tells them twice.
    static func runWithReplays(_ body: (ACPV2ShellSession) async throws -> Void) async throws {
        try await ACPSubAgentTestSession.run(version: .v2) { played in
            try await withTaskCancellationHandler {
                try await run(body, in: ACPV2PromptTestSession(played: played))
            } onCancel: {
                Task { await played.abandon() }
            }
        }
    }

    private static func run(
        _ body: (ACPV2ShellSession) async throws -> Void,
        in session: ACPV2PromptTestSession
    ) async throws {
        let shell = await ACPV2ShellSession(session: session)
        let result: Result<Void, any Error>
        do {
            result = .success(try await body(shell))
        } catch {
            result = .failure(error)
        }
        for sessionID in [session.sessionID, "other"] {
            await shell.registry.stopJobs(ofRootSession: sessionID, reason: "test ended")
        }
        try result.get()
        await shell.expectTerminalRules()
    }

    // MARK: - The agent side

    private static func executor(
        registry: DirectExecJobRegistry,
        workspace: URL,
        agentID: String? = nil,
        rootSessionID: String? = nil
    ) -> DirectToolExecutor {
        DirectToolExecutor(
            authorizationHandler: { _ in true },
            preferredWorkspaceRootURL: workspace,
            sharedChatSenderID: agentID,
            sharedChatRootSessionID: rootSessionID,
            toolCallHistory: nil,
            execJobRegistry: registry,
            subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
        )
    }

    func executor(agentID: String) -> DirectToolExecutor {
        Self.executor(registry: registry, workspace: workspace, agentID: agentID, rootSessionID: session.sessionID)
    }

    func call(_ command: String, id: String = "call") -> DirectAgentToolCall {
        DirectAgentToolCall(
            id: id,
            name: "local.exec",
            argumentsObject: ["command": command, "background": true],
            argumentsJSON: "{}"
        )
    }

    /// Runs `call` as `local.exec` does. Not through `execute`: a background
    /// command run there makes the evidence of every later file change of this
    /// process uncertain, and other tests need it.
    func run(
        _ call: DirectAgentToolCall,
        sessionID: String? = nil,
        on executor: DirectToolExecutor? = nil
    ) async throws -> DirectAgentToolResult {
        let output = try await (executor ?? root).localExecOutput(
            sessionID: sessionID ?? session.sessionID,
            toolCall: call,
            workingDirectory: workspace
        )
        return DirectAgentToolResult(
            output: output.output, summary: "started", execJobRecordID: output.execJobRecordID
        )
    }

    /// Runs `command` in the background as a tool call of the session's agent.
    func start(_ command: String, id: String = "call", in turn: PlayedTurn) async throws -> DirectAgentToolResult {
        let call = call(command, id: id)
        await turn.emit(.toolCallStarted(call))
        let result = try await run(call)
        await turn.emit(.toolCallCompleted(call, result))
        return result
    }

    /// Runs until the test creates the file `<name>`.
    func waiting(for name: String) -> String {
        "while [ ! -e \(name) ]; do sleep 0.02; done"
    }

    func create(_ name: String) throws {
        try Data().write(to: workspace.appendingPathComponent(name))
    }

    func terminalID(of result: DirectAgentToolResult) -> String? {
        result.execJobRecordID.map(ACPSessionTerminals.terminalID(ofJob:))
    }

    // MARK: - The client side

    /// Cancels a terminal of the session, or of `sessionID`, and returns the code
    /// of the error it is answered with; `nil` for an empty result.
    func cancel(_ terminalID: String, id: Int, in sessionID: String? = nil) async throws -> Int? {
        try await session.deliver("terminal/cancel", id: .number(Double(id)), params: [
            "sessionId": .string(sessionID ?? session.sessionID), "terminalId": .string(terminalID),
        ]).value
        let response = try #require(session.transport.response(id: id))
        #expect((response["result"] as? [String: Any])?.isEmpty ?? true)
        return session.transport.errorCode(id: id)
    }

    func terminals() -> [String: Terminal] {
        var terminals: [String: Terminal] = [:]
        for update in session.transport.sessionUpdates() {
            guard let id = update["terminalId"] as? String else { continue }
            var terminal = terminals[id] ?? Terminal()
            terminal.command = update["command"] as? String ?? terminal.command
            terminal.workingDirectory = update["cwd"] as? String ?? terminal.workingDirectory
            terminal.exitStatus = update["exitStatus"] as? [String: Any] ?? terminal.exitStatus
            if let output = update["output"] as? [String: Any] {
                terminal.output = Self.data(output["data"])
            }
            if let chunk = update["data"] {
                terminal.output += Self.data(chunk)
            }
            terminals[id] = terminal
        }
        return terminals
    }

    static func outputSize(of update: [String: Any]) -> Int? {
        (update["data"] ?? (update["output"] as? [String: Any])?["data"]).map { data($0).count }
    }

    private static func data(_ value: Any?) -> Data {
        (value as? String).flatMap { Data(base64Encoded: $0) } ?? Data("not base64".utf8)
    }

    /// The states of the session, or of its child `childID`, each with its
    /// background list, as `idle end_turn [<id>, …]`.
    func states(of childID: String? = nil) -> [String] {
        session.updates("state_update", of: childID).map { update in
            let state = [update["state"], update["stopReason"]].compactMap { $0 as? String }.joined(separator: " ")
            let ids = Self.backgroundIDs(of: update)
            return ids.isEmpty ? state : "\(state) [\(ids.joined(separator: ", "))]"
        }
    }

    private static func backgroundIDs(of update: [String: Any]) -> [String] {
        (update["background"] as? [[String: Any]] ?? []).compactMap { item in
            (item["terminalId"] ?? item["toolCallId"] ?? item["sessionId"]) as? String
        }
    }

    func waitForState(_ state: String) async {
        await session.transport.wait { states().last == state }
    }

    func wait(for condition: ([String: Terminal]) -> Bool) async {
        await session.transport.wait { condition(terminals()) }
    }

    /// Checks what every trace keeps: a terminal is reported before the list
    /// that names it, stays in the list until its end is reported, is in it
    /// once, can be cancelled until then, and has nothing to say after its end.
    func expectTerminalRules() async {
        var live: [String] = []
        var ended = Set<String>()
        for update in session.transport.sessionUpdates() {
            if let id = update["terminalId"] as? String {
                #expect(!ended.contains(id), "\(id) ended")
                if update["sessionUpdate"] as? String == "terminal_update" {
                    let capabilities = update["capabilities"] as? [String: Any]
                    #expect(capabilities != nil)
                    #expect((capabilities?["cancel"] is [String: Any]) == (update["exitStatus"] == nil))
                }
                if update["exitStatus"] != nil {
                    ended.insert(id)
                } else if !live.contains(id) {
                    live.append(id)
                }
            } else if update["sessionUpdate"] as? String == "state_update" {
                let listed = Self.backgroundIDs(of: update).filter { $0.hasPrefix("acp:terminal:") }
                #expect(Set(listed).count == listed.count)
                #expect(listed.allSatisfy { live.contains($0) && !ended.contains($0) })
            }
        }
        // A shutdown closes the transport: it ends nothing on the wire.
        guard await !session.bridge.isShutDown else { return }
        #expect(Self.backgroundIDs(of: session.updates("state_update").last ?? [:]).isEmpty)
    }
}
#endif
