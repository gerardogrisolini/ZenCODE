//
//  ACPRacingAgents.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

/// The agents of a race: each of their turns does something else, and the client
/// answers what they ask, in its own time.
final class RacingAgents: Sendable {
    private struct State {
        var agents: [(id: String, name: String)] = []
        var openTurns = 0
        var random: ACPV2TestRandom
        var nextTask = 0
    }

    private let session: ACPV2PromptTestSession
    private let hasTasks: Bool
    private let state: Mutex<State>
    private let asked = Mutex<(readCount: Int, requestIDs: [String: Int])>((0, [:]))

    init(session: ACPV2PromptTestSession, seed: UInt64, hasTasks: Bool) {
        self.session = session
        self.hasTasks = hasTasks
        state = Mutex(State(random: ACPV2TestRandom(seed: seed &+ 1_000)))
    }

    var ids: [String] { state.withLock { $0.agents.map(\.id) } }
    var names: [String] { state.withLock { $0.agents.map(\.name) } }

    private func roll(_ range: Range<Int>) -> Int {
        state.withLock { state in Int.random(in: range, using: &state.random) }
    }

    /// Creates the next agent, on a task of its own if the race has them.
    func createNext(isNested: Bool) async throws {
        let index = state.withLock { state in
            defer { state.nextTask += 1 }
            return state.nextTask
        }
        guard index < 8 else { return }
        try await create("Agent\(index)", taskID: hasTasks ? "t\(index)" : nil, isNested: isNested)
    }

    func create(_ name: String, taskID: String? = nil, isCoordinator: Bool = false, isNested: Bool = false) async throws {
        let runtime = try session.played.runtime
        var item: [String: JSONValue] = ["name": .string(name), "prompt": .string("Do \(name).")]
        if isCoordinator {
            item["coordinator"] = .bool(true)
            item["profileRole"] = .string("developer")
        } else {
            item["profile"] = .string("Developer")
            item["taskID"] = taskID.map(JSONValue.string)
        }
        let arguments: [String: JSONValue] = ["agents": .array([.object(item)])]
        if isNested {
            guard let lead = await runtime.agents.values.first(where: \.isDelegatedCoordinator) else { return }
            _ = try await runtime.createAgents(arguments: arguments, actingCoordinator: lead)
        } else {
            _ = try await runtime.createAgents(
                arguments: arguments, workingDirectory: session.played.workspace, parentAllowedToolNames: nil,
                rootSessionID: session.sessionID
            )
        }
        for agent in await runtime.agents.values where agent.name == name {
            state.withLock { $0.agents.append((agent.id, name.lowercased())) }
        }
    }

    /// Plays every turn of the session's own agent: most of them wait for the
    /// agents first, for one by its name or for all of them.
    func playRootTurns() async {
        await session.playEveryRootTurn { turn, count in
            let choice = roll(0..<4)
            guard choice > 0 else { return }
            let name = choice == 1 && !names.isEmpty ? names[roll(0..<names.count)] : nil
            await (try? session.startWait("wait_\(count)", for: name, in: turn))?.value
        }
    }

    /// Gives work to one of the agents and waits, for a while at most, until a turn
    /// of the session waits for some: a cancellation covers them then.
    func untilATurnWaits() async {
        let ids = ids
        guard !ids.isEmpty else { return }
        try? await session.played.runtime.queuePrompt("Work", for: ids[roll(0..<ids.count)])
        for _ in 0..<5_000 {
            let activity = await session.bridge.rootActivityForTesting(sessionID: session.sessionID)
            if activity?.isCancelled == false, activity?.awaitedAgentIDs.isEmpty == false { return }
            await Task.yield()
        }
    }

    /// Plays the turns of every agent as they come, all at once.
    func play() async {
        await withTaskGroup(of: Void.self) { group in
            while let turn = try? await session.played.nextAgentTurn() {
                state.withLock { $0.openTurns += 1 }
                group.addTask { [self] in
                    await play(turn)
                    state.withLock { $0.openTurns -= 1 }
                }
            }
        }
    }

    /// A turn tells everything before it ends, cancelled or not. One that was
    /// cancelled can go on for a while, longer than the turn that waited for it,
    /// and even answer.
    private func play(_ turn: PlayedTurn) async {
        guard let agentID = turn.agentID else { return }
        turn.windDownByHand()
        for step in 0..<roll(1..<8) {
            if turn.wasCancelled, roll(0..<8) == 0 {
                for _ in 0..<roll(0..<20_000) { await Task.yield() }
            }
            if turn.wasCancelled, roll(0..<2) == 0 {
                turn.fail(CancellationError())
                return
            }
            for _ in 0..<roll(0..<10) { await Task.yield() }
            switch roll(0..<8) {
            case 0: await turn.emit(.thought("T\(step)"))
            case 1..<4: await turn.emit(.content("C\(step) "))
            case 4: await turn.run(ACPV2PromptTestSession.toolCall("call_\(roll(0..<3))"), result: ACPV2PromptTestSession.toolResult)
            case 5: await turn.emit(.toolCallStarted(ACPV2PromptTestSession.toolCall("open_\(step)")))
            case 6 where session.version == .v1: await read(turn)
            default: await ask(turn, agentID: agentID)
            }
        }
        if roll(0..<4) == 0 {
            turn.fail(AgentSharedChat.Error.unavailable)
        } else {
            turn.finish("Answer")
        }
    }

    /// Asks a permission, which the client answers, unless the agent goes first.
    private func ask(_ turn: PlayedTurn, agentID: String) async {
        let id = "ask_\(roll(0..<1_000_000))"
        let call = ACPV2PromptTestSession.toolCall(id)
        await turn.emit(.toolCallStarted(call))
        let decision = await session.askPermission(
            id, in: turn, delegatedIdentity: .init(agentID: agentID, rootSessionID: session.sessionID)
        )
        // The agent can be closed before it asks, or while it waits.
        let answer = Task { [session] in
            await session.transport.wait { requestID(about: id) != nil }
            guard let requestID = requestID(about: id), !Task.isCancelled else { return }
            for _ in 0..<roll(0..<60) { await Task.yield() }
            try? await session.answerPermission(requestID, roll(0..<2) == 0 ? "allow_once" : "reject_once")
        }
        _ = await decision.value
        answer.cancel()
        await answer.value
        await turn.emit(.toolCallCompleted(call, ACPV2PromptTestSession.toolResult))
    }

    /// Reads a file of the client, which answers in its own time, or not at all.
    private func read(_ turn: PlayedTurn) async {
        let (bridge, sessionID) = (session.bridge, session.sessionID)
        let epoch = await bridge.sessionEpochForTesting(sessionID: sessionID)
        guard let files = await bridge.clientTextFileSystem(sessionID: sessionID, epoch: epoch) else { return }
        let file = session.played.workspace.appendingPathComponent("file_\(roll(0..<1_000_000))")
        let contents = turn.runTool { await turn.inTurn { try? await files.read?(file) } }
        let answer = Task { [session] in
            await session.transport.wait { requestID(about: file.path) != nil }
            guard let requestID = requestID(about: file.path), !Task.isCancelled else { return }
            for _ in 0..<roll(0..<60) { await Task.yield() }
            _ = await (try? session.bridge.deliver([
                "jsonrpc": .string("2.0"), "id": .number(Double(requestID)), "result": .object(["content": .string("")]),
            ]))?.value
        }
        _ = await contents.value
        answer.cancel()
        await answer.value
    }

    /// The id of the request the client got for the call, or for the file.
    /// Each message is read once, whoever looks for one.
    private func requestID(about name: String) -> Int? {
        let wire = session.transport.rawMessages
        return asked.withLock { asked in
            for data in wire.dropFirst(asked.readCount) {
                let message = (try? JSONDecoder().decode(JSONValue.self, from: data))?.objectValue ?? [:]
                guard let id = message["id"]?.numberValue.map(Int.init), message["method"] != nil else { continue }
                let params = message["params"]?.objectValue
                let call = params?["subject"]?.objectValue ?? params?["toolCall"]?.objectValue
                if let name = (call?["toolCallId"] ?? params?["path"])?.stringValue {
                    asked.requestIDs[name] = id
                }
            }
            asked.readCount = max(asked.readCount, wire.count)
            return asked.requestIDs[name]
        }
    }

    /// Waits until no agent has work left.
    func rest() async {
        while !Task.isCancelled {
            let runtime = try? session.played.runtime
            let isWorking = await runtime?.agents.values.contains { $0.hasWorkInFlight } ?? false
            if !isWorking, state.withLock({ $0.openTurns == 0 }) { return }
            await Task.yield()
        }
    }
}
