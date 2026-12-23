//
//  AgentCreateBatchTestSupport.swift
//  ZenCODE
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODERuntime

/// The backend factory of a test: it numbers its requests, fails the chosen
/// ones, and records what the runtime asks of each backend it makes.
final class BatchBackendProbe: Sendable {
    private struct State {
        var requests = 0
        var backends: [BatchRecordingBackend] = []
        var contexts: [DirectSubAgentRuntime.BackendContext] = []
        var journal: [String] = []
        var shutdownObserver: (@Sendable (_ sessionID: String) async -> String)?
    }

    private let state = Mutex(State())
    private let failingRequests: Set<Int>
    let onOrchestratorInstall:
        (@Sendable (_ sessionID: String, SessionTaskOrchestrator) async -> Void)?
    let prompts: AsyncStream<String>
    let promptSink: AsyncStream<String>.Continuation

    init(
        failingRequests: Set<Int> = [],
        onOrchestratorInstall: (@Sendable (String, SessionTaskOrchestrator) async -> Void)? = nil
    ) {
        self.failingRequests = failingRequests
        self.onOrchestratorInstall = onOrchestratorInstall
        (prompts, promptSink) = AsyncStream.makeStream()
    }

    var backends: [BatchRecordingBackend] { state.withLock { $0.backends } }
    var contexts: [DirectSubAgentRuntime.BackendContext] { state.withLock { $0.contexts } }
    var journal: [String] { state.withLock { $0.journal } }
    var shutdownObserver: (@Sendable (String) async -> String)? {
        state.withLock { $0.shutdownObserver }
    }

    func observeShutdown(_ observer: @escaping @Sendable (_ sessionID: String) async -> String) {
        state.withLock { $0.shutdownObserver = observer }
    }

    func record(_ entry: String) {
        state.withLock { $0.journal.append(entry) }
    }

    func makeBackend(
        _ context: DirectSubAgentRuntime.BackendContext
    ) throws -> any AgentRuntimeBackend {
        try state.withLock { state in
            state.requests += 1
            guard !failingRequests.contains(state.requests) else {
                throw BatchBackendUnavailable(request: state.requests)
            }
            let backend = BatchRecordingBackend(
                number: state.backends.count + 1,
                agentID: context.sharedChatSenderID ?? "",
                probe: self
            )
            state.backends.append(backend)
            state.contexts.append(context)
            return backend
        }
    }
}

actor BatchRecordingBackend: InertAgentBackend {
    struct Session {
        let id: String
        let cwd: String
        let systemPrompt: String?
    }

    nonisolated let agentID: String
    private let number: Int
    private let probe: BatchBackendProbe
    private(set) var session: Session?
    private(set) var providerSessionID: String?
    private(set) var toolProviders: [AgentToolProvider] = []

    init(number: Int, agentID: String, probe: BatchBackendProbe) {
        self.number = number
        self.agentID = agentID
        self.probe = probe
    }

    private func record(_ call: String) {
        probe.record("\(number):\(call)")
    }

    func createSession(
        id: String,
        cwd: String,
        systemPrompt: String?,
        history _: [AgentRuntimeMessage],
        cacheKey _: String?,
        allowedToolNames _: Set<String>?,
        thinkingSelection _: AgentThinkingSelection?,
        preserveThinking _: Bool
    ) {
        session = Session(id: id, cwd: cwd, systemPrompt: systemPrompt)
        record("session")
    }

    func updateBorrowedSubAgentToolExecutor(_ executor: AgentBorrowedToolExecutor?) {
        record(executor == nil ? "borrowed-" : "borrowed+")
    }

    func updateSubAgentToolEventHandler(_: DirectSubAgentToolEventHandler?) {
        record("events")
    }

    func updateSubAgentResponseLanguageSectionProvider(
        _: DirectSubAgentResponseLanguageSectionProvider?
    ) {
        record("language")
    }

    func installTaskOrchestrator(_ orchestrator: SessionTaskOrchestrator) async {
        record("orchestrator")
        await probe.onOrchestratorInstall?("\(agentID)_session", orchestrator)
    }

    func updateToolProviders(_ providers: [AgentToolProvider], sessionID: String?) {
        toolProviders = providers
        providerSessionID = sessionID
        record("providers")
    }

    func shutdown() async {
        guard let observer = probe.shutdownObserver else {
            record("shutdown")
            return
        }
        let observed = await observer("\(agentID)_session")
        record("shutdown \(observed)")
    }

    func sendPrompt(
        sessionID _: String,
        prompt: String,
        attachments _: [AgentRuntimeAttachment],
        onEvent _: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> DirectAgentResponse {
        probe.promptSink.yield(prompt)
        return DirectAgentResponse(text: "Done.", stopReason: "end_turn", modelID: "test-model")
    }
}
