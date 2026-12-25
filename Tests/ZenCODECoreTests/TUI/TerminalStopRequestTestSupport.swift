//
//  TerminalStopRequestTestSupport.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 25/12/26.
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

/// A backend whose prompts last until the test ends them, with sub-agents that
/// work until they are interrupted. Its log is the order of what happened.
actor StopRequestBackend: InertAgentBackend {
    let log: TestLog
    /// The session of each prompt, as it starts.
    nonisolated let started: AsyncStream<String>
    private let didStart: AsyncStream<String>.Continuation
    private var running: AsyncStream<Void>.Continuation?
    private var working: [DirectSubAgentRuntime.AgentSnapshot] = []
    /// Runs inside the interruption, before it returns.
    private var whileInterrupting: (@Sendable () async -> Void)?

    init(log: TestLog) {
        self.log = log
        (started, didStart) = AsyncStream.makeStream()
    }

    func setSubAgents(_ snapshots: [DirectSubAgentRuntime.AgentSnapshot]) {
        working = snapshots
    }

    func setWhileInterrupting(_ body: @escaping @Sendable () async -> Void) {
        whileInterrupting = body
    }

    /// Lets the prompt that runs answer.
    func finishPrompt() {
        running?.finish()
    }

    func sendPrompt(
        sessionID: String,
        prompt _: String,
        attachments _: [AgentRuntimeAttachment],
        onEvent _: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> DirectAgentResponse {
        let (end, running) = AsyncStream.makeStream(of: Void.self)
        self.running = running
        didStart.yield(sessionID)
        // Ends when the test finishes the prompt or the turn is cancelled.
        for await _ in end {}
        guard !Task.isCancelled else {
            log.append("turn-cancelled")
            throw CancellationError()
        }
        log.append("turn-completed")
        return DirectAgentResponse(text: "Done.", stopReason: "end_turn", modelID: "test-model")
    }

    // `async`, as the requirement: called on the actor, a synchronous method
    // would lose to the default of the protocol.
    func subAgentSnapshots() async -> [DirectSubAgentRuntime.AgentSnapshot] {
        working
    }

    func interruptSubAgents(rootSessionID: String) async -> Int {
        let count = working.count { $0.rootSessionID == rootSessionID }
        working.removeAll { $0.rootSessionID == rootSessionID }
        await whileInterrupting?()
        log.append("sub-agents-interrupted")
        return count
    }

    func interruptBackgroundJobs() async -> Int {
        log.append("jobs-interrupted")
        return 0
    }
}

/// The operator in front of one kind of card: sees each prompt and types the
/// keys the test chooses.
final class CardOperator: Sendable {
    /// The prompts shown, in order.
    let cards: AsyncStream<String>
    private let didShow: AsyncStream<String>.Continuation
    private let keys: AsyncStream<String?>
    private let typed: AsyncStream<String?>.Continuation
    private let shownCount = Mutex(0)

    init() {
        (cards, didShow) = AsyncStream.makeStream()
        (keys, typed) = AsyncStream.makeStream()
    }

    var cardCount: Int { shownCount.withLock { $0 } }

    /// `nil` is the end of the input (`Ctrl+D`).
    func type(_ key: String?) {
        typed.yield(key)
    }

    /// The reader of the card; a cancelled read ends without a key.
    var reader: ConsentKeyReader {
        { prompt in
            self.shownCount.withLock { $0 += 1 }
            self.didShow.yield(prompt)
            for await key in self.keys { return key }
            return nil
        }
    }
}

/// The `Esc` presses of the line-by-line loop, without a terminal.
final class ScriptedEscapes: Sendable {
    private struct State {
        var pressed = 0
        var waits = 0
    }

    private let state = Mutex(State())

    /// How many times the monitor started listening.
    var waits: Int { state.withLock { $0.waits } }

    func press() {
        state.withLock { $0.pressed += 1 }
    }

    var source: TerminalEscapeStopMonitor.EscapeSource {
        { token in
            self.state.withLock { $0.waits += 1 }
            while !token.isCancelled(), !Task.isCancelled {
                let isPressed = self.state.withLock { state in
                    guard state.pressed > 0 else { return false }
                    state.pressed -= 1
                    return true
                }
                if isPressed { return true }
                await Task.yield()
            }
            return false
        }
    }
}

/// A terminal chat over a ``StopRequestBackend``, with scripted cards, a
/// terminal ownership of its own, and its panel loop, whose events the test
/// feeds one at a time. It draws no panel and reads no terminal.
@ChatSessionActor
final class StopRequestSession {
    let log = TestLog()
    let backend: StopRequestBackend
    let chat: TerminalChat
    let queue = TerminalChatEventQueue()
    let loop: TerminalInteractivePanelLoop
    let ownership = TerminalConsentInputOwnership()
    let stopCard = CardOperator()
    let consentCard = CardOperator()

    private init(workspace: URL) async throws {
        let backend = StopRequestBackend(log: log)
        self.backend = backend
        let configuration = try AgentConfiguration(
            hostedModelID: "test-model",
            availableModels: [
                AgentSettingsModelManifest(id: "test-model", kind: .remoteAPI, modelID: "local/test-model"),
            ],
            workingDirectory: workspace
        )
        let authorizer = LocalExecPermissionAuthorizer(inputOwnership: ownership)
        await authorizer.setConsentReader(consentCard.reader)
        chat = TerminalChat(
            configuration: configuration,
            stdinIsTerminal: false,
            sessionRunner: AgentCoreSessionRunner(
                backendFactory: { _, _ in backend },
                taskGraphStore: nil,
                sessionTurnLease: AgentSessionTurnLease(),
                memoryGraphStoreRegistry: MemoryGraphStoreRegistry()
            ),
            permissionAuthorizer: authorizer
        )
        chat.stopConfirmationReader = stopCard.reader
        chat.loopEventQueue = queue
        loop = await TerminalInteractivePanelLoop(chat: chat, eventQueue: queue)
    }

    /// Runs `body` on a session of its own, in a support directory and a
    /// workspace of its own.
    nonisolated static func run(
        _ body: @escaping @Sendable @ChatSessionActor (StopRequestSession) async throws -> Void
    ) async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        try await workspace.withIsolatedSupport { @Sendable @ChatSessionActor in
            let session = try await StopRequestSession(workspace: workspace.workspaceURL)
            do {
                try await body(session)
            } catch {
                await session.close()
                throw error
            }
            await session.close()
        }
    }

    private func close() async {
        queue.finish()
        loop.generationTask?.cancel()
        await loop.generationTask?.value
        loop.sharedChatObservation.task.cancel()
        await chat.stopTaskGraphObserver()
        await chat.sessionHost.shutdown()
        await chat.sessionRunner.shutdown()
    }

    /// Makes `count` sub-agents of the session work.
    func startSubAgents(_ count: Int = 1) async {
        await backend.setSubAgents((0..<count).map {
            Self.snapshot("agent-\($0)", rootSessionID: chat.sessionID, status: .running)
        })
    }

    /// Starts a prompt as the panel does and returns once its turn runs.
    func startTurn(_ prompt: String = "work") async {
        await loop.startDirectPrompt(prompt, origin: .local)
        await turnStarted()
    }

    func turnStarted() async {
        for await _ in backend.started { return }
    }

    func pressEscape() async {
        _ = await loop.handle(.input(.cancelRequested))
    }

    /// Handles the events of the loop up to the end of the turn that runs.
    func finishTurnEvents() async {
        for await event in queue.events {
            _ = await loop.handle(event)
            if case .generationCompleted = event { return }
        }
    }

    func entries(of kind: String) -> Int {
        log.entries().count { $0 == kind }
    }

    nonisolated static func snapshot(
        _ id: String,
        rootSessionID: String,
        status: DirectSubAgentRuntime.Status,
        isDelegatedCoordinator: Bool = false
    ) -> DirectSubAgentRuntime.AgentSnapshot {
        DirectSubAgentRuntime.AgentSnapshot(
            id: id,
            rootSessionID: rootSessionID,
            name: id,
            isDelegatedCoordinator: isDelegatedCoordinator,
            status: status,
            pending: status.isPending,
            latestOutput: nil,
            latestError: nil,
            createdAt: Date(timeIntervalSince1970: 0),
            updatedAt: Date(timeIntervalSince1970: 0)
        )
    }
}

extension CardOperator {
    /// The next prompt shown.
    func nextCard() async -> String? {
        for await card in cards { return card }
        return nil
    }
}

/// Lets the other tasks run until `condition` holds; the time limit of the
/// suite ends a wait that never does.
@ChatSessionActor
func yieldUntil(_ condition: () -> Bool) async {
    while !condition(), !Task.isCancelled {
        await Task.yield()
    }
}
