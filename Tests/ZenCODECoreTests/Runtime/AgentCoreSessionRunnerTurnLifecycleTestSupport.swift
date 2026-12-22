//
//  AgentCoreSessionRunnerTurnLifecycleTestSupport.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

// MARK: - Fixture

/// One isolated workspace, memory registry, scripted backend, and event log.
struct TurnLifecycleFixture {
    let workspace: MemoryTestWorkspace
    let registry = MemoryGraphStoreRegistry()
    let log = TestLog()
    let backend: TurnLifecycleBackend
    let sessionID = "turn-lifecycle-\(UUID().uuidString.lowercased())"

    init() throws {
        workspace = try MemoryTestWorkspace()
        backend = TurnLifecycleBackend(log: log)
    }

    func remove() {
        workspace.remove()
    }

    /// Runs `body` with the support directory scoped to this workspace and
    /// `embedder` as the embedding provider of every store it opens.
    /// `environment`, when given, stands in for the process environment as far
    /// as the recall settings are concerned.
    func run(
        embedder: (any EmbeddingProvider)?,
        environment: [String: String]? = nil,
        _ body: @Sendable () async throws -> Void
    ) async throws {
        try await workspace.withIsolatedSupport {
            try await MemoryEmbedding.withProvider(embedder) {
                if let environment {
                    try await MemoryAutomationSettings.withEnvironment(environment) {
                        try await body()
                    }
                } else {
                    try await body()
                }
            }
        }
    }

    /// The graph the sessions of this fixture address. Valid inside `run`.
    var graphURL: URL {
        MemoryGraphLocation.graphURL(for: .workspace(workspace.workspaceURL.standardizedFileURL))
    }

    func makeRunner() -> AgentCoreSessionRunner {
        let backend = backend
        return AgentCoreSessionRunner(
            backendFactory: { _, _ in backend },
            taskGraphStore: nil,
            sessionTurnLease: AgentSessionTurnLease(),
            memoryGraphStoreRegistry: registry
        )
    }

    func configuration() -> AgentCoreSessionConfiguration {
        AgentCoreSessionConfiguration(
            sessionID: sessionID,
            modelID: "turn-lifecycle-model",
            workingDirectory: workspace.workspaceURL,
            systemPrompt: "Turn lifecycle tests",
            cacheKey: nil,
            history: [],
            allowedToolNames: nil
        )
    }

    var recordTurnEnd: @Sendable (DirectAgentEvent) async -> Void {
        let log = log
        return { event in
            if case .turnEnded = event {
                log.append("turn-ended")
            }
        }
    }

    /// Writes a one-entry graph. Valid inside `run`.
    func seedGraph(content: String) async throws {
        let url = graphURL
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var graph = MemoryGraph()
        graph.addMemory(EngineMemoryEntry(id: "seed", category: .fact, content: content))
        try await JSONMemoryPersistence(url: url).save(graph)
    }

    /// The retrieval count persisted in the graph file.
    func persistedRetrievalCount() async throws -> UInt64 {
        try await JSONMemoryPersistence(url: graphURL).reloadReadOnly().metadata.retrievalCount
    }

    /// The identity of the graph file: every save publishes a new file
    /// through `rename`, so a rewrite changes its inode.
    func graphFileIdentity() throws -> GraphFileIdentity {
        let attributes = try FileManager.default.attributesOfItem(atPath: graphURL.path)
        return GraphFileIdentity(
            inode: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value,
            bytes: try Data(contentsOf: graphURL)
        )
    }

    /// Gives a cancelled retrieval the time to finish, flushes this fixture's
    /// registry, and expects no maintenance in the graph file.
    func expectNoRecordedMaintenance() async throws {
        try await Task.sleep(for: .milliseconds(200))
        try await registry.flushAll()
        #expect(try await persistedRetrievalCount() == 0)
    }
}

struct GraphFileIdentity: Equatable {
    let inode: UInt64?
    let bytes: Data
}

/// A thread-safe ordered log of what the fakes observed.
final class TestLog: Sendable {
    private let storage = Mutex<[String]>([])

    func append(_ entry: String) {
        storage.withLock { $0.append(entry) }
    }

    func contains(_ entry: String) -> Bool {
        storage.withLock { $0.contains(entry) }
    }

    func entries() -> [String] {
        storage.withLock { $0 }
    }
}

/// A gate a fake waits on until the test opens it. The wait polls and checks
/// for cancellation first, so a waiter cancelled before the gate opens always
/// ends with `CancellationError`, at once.
actor TestGate {
    private(set) var isOpen = false

    func open() {
        isOpen = true
    }

    func wait() async throws {
        while true {
            try Task.checkCancellation()
            if isOpen {
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// Polls `condition` until it holds, for at most 30 seconds.
func eventually(
    _ description: String,
    _ condition: () async throws -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(30))
    while clock.now < deadline {
        if try await condition() {
            return
        }
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("Timed out waiting for \(description)")
    throw CancellationError()
}

/// The deterministic test embedder, which logs every request and can hold it
/// behind a gate.
struct RecordingEmbedder: EmbeddingProvider {
    let log: TestLog
    let gate: TestGate?
    private let base = DeterministicHashEmbeddingProvider()

    init(log: TestLog, gate: TestGate?) {
        self.log = log
        self.gate = gate
    }

    var modelID: String { base.modelID }

    func embed(_ text: String) async throws -> [Float] {
        log.append("embed")
        if let gate {
            do {
                try await gate.wait()
            } catch {
                log.append("embed-cancelled")
                throw error
            }
            log.append("embed-returned")
        }
        return try await base.embed(text)
    }
}

/// The scripted runtime backend: it answers every prompt with "Done.", logs
/// what it sees, and can hold the tool-provider update, the model, and the
/// memory proposals behind gates.
actor TurnLifecycleBackend: InertAgentBackend {
    let log: TestLog
    let toolProvidersGate = TestGate()
    let modelGate = TestGate()
    let proposalGate = TestGate()
    private var holdsToolProviders = false
    private var holdsModel = false
    private var holdsProposals = false
    private var proposalResponse = "null"
    private var mainPrompts = 0
    private var recordedMemoryBlocks: [String?] = []

    init(log: TestLog) {
        self.log = log
    }

    func holdToolProviderUpdates() { holdsToolProviders = true }
    func holdModel() { holdsModel = true }
    func holdProposals() { holdsProposals = true }
    /// Makes the memory proposals answer `text` instead of `null`.
    func answerProposals(with text: String) { proposalResponse = text }
    func memoryBlocks() -> [String?] { recordedMemoryBlocks }

    private static func isProposal(_ sessionID: String) -> Bool {
        sessionID.hasPrefix("memory-proposal-")
    }

    func createSession(
        id: String,
        cwd _: String,
        systemPrompt _: String?,
        history _: [AgentRuntimeMessage],
        cacheKey _: String?,
        allowedToolNames _: Set<String>?,
        thinkingSelection _: AgentThinkingSelection?,
        preserveThinking _: Bool
    ) {
        log.append(Self.isProposal(id) ? "proposal-created" : "session-created")
    }

    func updateToolProviders(_ providers: [AgentToolProvider], sessionID: String?) async {
        guard holdsToolProviders else { return }
        log.append("tool-providers-held")
        try? await toolProvidersGate.wait()
    }

    func closeSession(id: String) async {
        if Self.isProposal(id) {
            log.append("proposal-closed")
        }
    }

    func shutdown() async {
        log.append("backend-shutdown")
    }

    func preloadModel(
        onEvent _: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> String {
        "turn-lifecycle-model"
    }

    func sendPrompt(
        sessionID: String,
        prompt: String,
        attachments _: [AgentRuntimeAttachment],
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> DirectAgentResponse {
        if Self.isProposal(sessionID) {
            log.append("proposal-start")
            if holdsProposals {
                do {
                    try await proposalGate.wait()
                } catch {
                    log.append("proposal-cancelled")
                    throw error
                }
            }
            log.append("proposal-end")
            // By default no proposal: the consolidation ends without writing.
            return DirectAgentResponse(text: proposalResponse, stopReason: "end_turn", modelID: "turn-lifecycle-model")
        }

        mainPrompts += 1
        recordedMemoryBlocks.append(MemoryTurnContext.currentTurnMemoryBlock)
        log.append("main-prompt-\(mainPrompts)")
        try Task.checkCancellation()
        if prompt.contains("decision") {
            // An observed project file: with the decision cue of the prompt
            // it is evidence the ledger offers to the consolidation.
            let call = DirectAgentToolCall(
                id: "read-\(mainPrompts)",
                name: "local.read",
                argumentsObject: ["path": "Sources/Parser.swift"],
                argumentsJSON: "{}"
            )
            await onEvent(.toolCallStarted(call))
            await onEvent(.toolCallCompleted(call, DirectAgentToolResult(output: "struct Parser {}", summary: "Read")))
        }
        if holdsModel {
            log.append("model-held")
            try await modelGate.wait()
            log.append("model-released")
        }
        await onEvent(.content("Done."))
        return DirectAgentResponse(text: "Done.", stopReason: "end_turn", modelID: "turn-lifecycle-model")
    }
}
