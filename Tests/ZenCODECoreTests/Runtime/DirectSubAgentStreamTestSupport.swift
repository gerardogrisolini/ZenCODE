//
//  DirectSubAgentStreamTestSupport.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  A sub-agent runtime whose agents' turns the test plays, and the record of
//  what its stream event handler was told.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODERuntime

/// A value set once, by whoever comes first. Waiting for it is not cancellable.
final class StreamTestValue<Value: Sendable>: Sendable {
    private struct State {
        var result: Result<Value, any Error>?
        var waiters: [CheckedContinuation<Value, any Error>] = []
    }

    private let state = Mutex(State())

    var isSet: Bool { state.withLock { $0.result != nil } }

    func set(_ result: Result<Value, any Error>) {
        let waiters = state.withLock { state in
            guard state.result == nil else { return [CheckedContinuation<Value, any Error>]() }
            state.result = result
            defer { state.waiters = [] }
            return state.waiters
        }
        waiters.forEach { $0.resume(with: result) }
    }

    func get() async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            let result = state.withLock { state in
                if state.result == nil { state.waiters.append(continuation) }
                return state.result
            }
            if let result { continuation.resume(with: result) }
        }
    }
}

extension StreamTestValue where Value == Void {
    func open() { set(.success(())) }
    func pass() async { try? await get() }
}

/// One `sendPrompt` of an agent, played by the test.
final class StreamTestTurn: Sendable {
    let agentID: String
    let prompt: String
    /// What `sendPrompt` saw of its task.
    let contextAgentID: String?
    let startedCancelled: Bool
    /// Opens when the task of the turn is cancelled.
    let cancelled = StreamTestValue<Void>()
    private let onEvent: @Sendable (DirectAgentEvent) async -> Void
    private let response = StreamTestValue<String>()
    private let cancellationError = Mutex<(any Error)?>(CancellationError())

    init(agentID: String, prompt: String, onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void) {
        self.agentID = agentID
        self.prompt = prompt
        self.onEvent = onEvent
        contextAgentID = DelegatedAgentContext.agentID
        startedCancelled = Task.isCancelled
    }

    /// Returns once the runtime and its handlers handled the event.
    func emit(_ event: DirectAgentEvent) async { await onEvent(event) }

    func finish(_ text: String = "Done.") { response.set(.success(text)) }
    func fail(_ error: any Error) { response.set(.failure(error)) }

    /// What a cancelled turn throws at once; `nil` keeps it open until
    /// ``finish(_:)`` or ``fail(_:)``.
    func onCancellation(throw error: (any Error)?) {
        cancellationError.withLock { $0 = error }
    }

    fileprivate func play() async throws -> DirectAgentResponse {
        let text = try await withTaskCancellationHandler {
            try await response.get()
        } onCancel: {
            cancelled.open()
            if let error = cancellationError.withLock(\.self) {
                response.set(.failure(error))
            }
        }
        return DirectAgentResponse(text: text, stopReason: "end_turn", modelID: "test-model")
    }
}

/// Every turn the agents of a runtime started, in order.
final class StreamTestTurns: Sendable {
    private let stream: AsyncStream<StreamTestTurn>
    private let sink: AsyncStream<StreamTestTurn>.Continuation
    private let played = Mutex<[StreamTestTurn]>([])

    init() { (stream, sink) = AsyncStream.makeStream() }

    var all: [StreamTestTurn] { played.withLock(\.self) }

    func next() async throws -> StreamTestTurn {
        for await turn in stream { return turn }
        throw CancellationError()
    }

    fileprivate func play(_ turn: StreamTestTurn) async throws -> DirectAgentResponse {
        played.withLock { $0.append(turn) }
        sink.yield(turn)
        return try await turn.play()
    }
}

actor StreamTestBackend: InertAgentBackend {
    private let agentID: String
    private let turns: StreamTestTurns
    private(set) var shutdowns = 0

    init(agentID: String, turns: StreamTestTurns) {
        self.agentID = agentID
        self.turns = turns
    }

    func shutdown() async { shutdowns += 1 }

    func sendPrompt(
        sessionID _: String,
        prompt: String,
        attachments _: [AgentRuntimeAttachment],
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> DirectAgentResponse {
        try await turns.play(StreamTestTurn(agentID: agentID, prompt: prompt, onEvent: onEvent))
    }
}

/// What the handlers of a runtime were told, in order.
final class StreamTestLog: Sendable {
    enum Entry: Equatable, Sendable {
        case turn(UInt64, DirectSubAgentStreamEvent.Kind)
        case toolStarted(String)
        case toolCompleted(String)
    }

    /// What the handler does with an event before it returns.
    typealias Step = @Sendable (DirectSubAgentStreamEvent) async -> Void

    private let stream: AsyncStream<Entry>
    private let sink: AsyncStream<Entry>.Continuation
    private let entries = Mutex<[Entry]>([])
    private let step = Mutex<Step?>(nil)

    init() { (stream, sink) = AsyncStream.makeStream() }

    var all: [Entry] { entries.withLock(\.self) }

    func append(_ entry: Entry) {
        entries.withLock { $0.append(entry) }
        sink.yield(entry)
    }

    /// Runs `step` in the handler for every event told from now on, once the
    /// event is in the log.
    func onEvent(_ step: Step?) { self.step.withLock { $0 = step } }

    /// Holds the handler at the first event that satisfies `condition`, until
    /// `release` opens; `reached` opens when it comes.
    func hold(
        at condition: @escaping @Sendable (DirectSubAgentStreamEvent) -> Bool,
        reached: StreamTestValue<Void>,
        until release: StreamTestValue<Void>
    ) {
        onEvent { event in
            guard condition(event), !reached.isSet else { return }
            reached.open()
            await release.pass()
        }
    }

    var streamHandler: DirectSubAgentStreamEventHandler {
        { [self] event in
            append(.turn(event.executionRevision, event.kind))
            await step.withLock(\.self)?(event)
        }
    }

    var toolHandler: DirectSubAgentToolEventHandler {
        { [self] event in
            switch event.lifecycle {
            case .started: append(.toolStarted(event.toolCall.id))
            case .completed: append(.toolCompleted(event.toolCall.id))
            }
        }
    }

    /// The entries up to the next end of a turn, that one included.
    func untilTurnEnd() async throws -> [Entry] {
        var entries: [Entry] = []
        for await entry in stream {
            entries.append(entry)
            if case .turn(_, .turnEnded) = entry { return entries }
        }
        throw CancellationError()
    }
}

/// A runtime with one kind of agent, its turns, and its log.
struct StreamTestAgents {
    static let root = "root"
    static let developer = AgentProfile(
        id: "developer", name: "Developer", role: .developer, tools: ["sub-agents"]
    )

    let runtime: DirectSubAgentRuntime
    let turns = StreamTestTurns()
    let log = StreamTestLog()
    let orchestrator = SessionTaskOrchestrator()
    let workspace: URL

    /// Runs `body` with a runtime whose stream events go to `log`, in an
    /// isolated support directory. `parentRole` is the root session's.
    static func run(
        parentRole: AgentProfileRole = .developer,
        installsHandler: Bool = true,
        _ body: (StreamTestAgents) async throws -> Void
    ) async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("sub-agent-stream-\(UUID().uuidString)", isDirectory: true)
        let workspace = base.appendingPathComponent("Workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try await AppStorageDirectory.withSupportDirectoryURL(base) {
            let agents = StreamTestAgents(parentRole: parentRole, workspace: workspace)
            await agents.runtime.installTaskOrchestrator(agents.orchestrator)
            await agents.runtime.updateSubAgentToolEventHandler(agents.log.toolHandler)
            if installsHandler {
                await agents.runtime.updateSubAgentStreamEventHandler(agents.log.streamHandler)
            }
            let result: Result<Void, any Error>
            do {
                result = .success(try await body(agents))
            } catch {
                result = .failure(error)
            }
            // No turn that a failed test left open keeps its loop.
            agents.turns.all.forEach { $0.fail(CancellationError()) }
            await agents.runtime.shutdown()
            try result.get()
        }
    }

    private init(parentRole: AgentProfileRole, workspace: URL) {
        self.workspace = workspace
        runtime = DirectSubAgentRuntime(
            contextualBackendFactory: { [turns] context in
                StreamTestBackend(agentID: context.sharedChatSenderID ?? "", turns: turns)
            },
            profileResolver: { _ in Self.developer },
            modelCatalogProvider: { .available(models: []) },
            profileCatalogProvider: { [Self.developer] },
            coordinatesLiveManifestReads: false,
            parentProfileID: parentRole.rawValue,
            parentProfileRole: parentRole
        )
    }

    /// Creates an agent and returns its ID.
    @discardableResult
    func create(_ fields: [String: JSONValue] = [:]) async throws -> String {
        try await Self.create(fields, on: runtime, workspace: workspace)
    }

    static func create(
        _ fields: [String: JSONValue],
        on runtime: DirectSubAgentRuntime,
        rootSessionID: String = root,
        workspace: URL
    ) async throws -> String {
        let known = Set(await runtime.snapshots().map(\.id))
        var item = fields
        item["name"] = item["name"] ?? .string("worker")
        if item["profileRole"] == nil { item["profile"] = .string("Developer") }
        _ = try await runtime.createAgents(
            arguments: ["agents": .array([.object(item)])],
            workingDirectory: workspace,
            parentAllowedToolNames: nil,
            rootSessionID: rootSessionID
        )
        return try #require(await runtime.snapshots().map(\.id).first { !known.contains($0) })
    }

    /// Creates an agent with the prompt "Do the work.", and returns its turn.
    func start(_ fields: [String: JSONValue] = [:]) async throws -> StreamTestTurn {
        try await create(fields.merging(["prompt": .string("Do the work.")]) { field, _ in field })
        return try await turns.next()
    }

    func snapshot(_ agentID: String) async throws -> DirectSubAgentRuntime.AgentSnapshot {
        try #require(await runtime.snapshots(for: [agentID]).first)
    }

    func backend(_ agentID: String) async throws -> StreamTestBackend {
        try #require(await runtime.agents[agentID]?.backend as? StreamTestBackend)
    }

    /// Waits until the snapshot of the agent satisfies `condition`.
    func waitForSnapshot(
        _ agentID: String,
        _ condition: (DirectSubAgentRuntime.AgentSnapshot) -> Bool
    ) async throws {
        for await snapshots in await runtime.snapshotEvents(rootSessionID: Self.root)
        where snapshots.contains(where: { $0.id == agentID && condition($0) }) {
            return
        }
        throw CancellationError()
    }

    /// Activates a task graph, which the reservation of an agent without a
    /// task refuses while it works.
    func activateGraph() async throws {
        _ = try await orchestrator.createTasks(
            sessionID: Self.root,
            tasks: [TaskDefinition(id: "a", title: "A"), TaskDefinition(id: "b", title: "B")]
        )
    }
}
