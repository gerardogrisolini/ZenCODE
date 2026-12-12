//
//  AgentCoreSessionRunnerTurnLifecycleTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The memory work around a prompt turn of `AgentCoreSessionRunner`: the
//  recall that starts with the turn, the automatic consolidation that runs
//  after the response has returned, and the recall-maintenance flush of the
//  headless runs. Every test uses its own support directory (task-local
//  override), its own memory registry and a scripted backend with gates, so
//  the suites run in parallel with everything else.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

// MARK: - Early recall

@Suite
struct SessionRunnerEarlyRecallTests {
    @Test("The recall starts with the turn, while the backend and the session are still being prepared")
    func recallStartsBeforeThePreparationFinishes() async throws {
        let fixture = try TurnLifecycleFixture()
        defer { fixture.remove() }
        let embedder = RecordingEmbedder(log: fixture.log, gate: nil)
        try await fixture.run(embedder: embedder) {
            try await fixture.seedGraph(content: "The flush durability boundary keeps recall maintenance in memory")
            // A warm store: the recall is bounded by its semantic deadline,
            // not by a cold open.
            _ = try await fixture.registry.store(graphURL: fixture.graphURL)
            let runner = fixture.makeRunner()
            let configuration = fixture.configuration()
            try await runner.createSession(configuration: configuration)
            // Resolves the runtime backend, so the next turn's preparation
            // reaches the scripted backend (and its gate).
            _ = try await runner.preloadModel(configuration: configuration, onEvent: { _ in })
            await fixture.backend.holdToolProviderUpdates()

            let turn = Task {
                try await runner.sendPrompt(
                    configuration: configuration,
                    prompt: "Explain the flush durability boundary of the recall maintenance",
                    attachments: [],
                    onEvent: { _ in }
                )
            }
            // The preparation is held before `ensureSession`, and the recall
            // has already asked for its embedding.
            try await eventually("the preparation to be held and the recall to start") {
                fixture.log.contains("tool-providers-held") && fixture.log.contains("embed")
            }
            #expect(!fixture.log.contains("main-prompt-1"))

            await fixture.backend.toolProvidersGate.open()
            let response = try await turn.value
            #expect(response.text == "Done.")
            // The block reached the request as it always did.
            let block = try #require(await fixture.backend.memoryBlocks().first ?? nil)
            #expect(block.contains("flush durability boundary"))
            await runner.shutdown()
        }
    }

    @Test("A turn that fails before it uses the recall cancels it, and no maintenance is recorded")
    func aTurnFailingBeforeTheRecallCancelsIt() async throws {
        let fixture = try TurnLifecycleFixture()
        defer { fixture.remove() }
        let embedderGate = TestGate()
        let embedder = RecordingEmbedder(log: fixture.log, gate: embedderGate)
        try await fixture.run(embedder: embedder) {
            try await fixture.seedGraph(content: "The flush durability boundary keeps recall maintenance in memory")
            // A warm store with an embedder: the recall waits for the held
            // embedding up to its semantic bound, seconds away.
            _ = try await fixture.registry.store(graphURL: fixture.graphURL)
            let runner = fixture.makeRunner()
            let configuration = fixture.configuration()
            try await runner.createSession(configuration: configuration)
            _ = try await runner.preloadModel(configuration: configuration, onEvent: { _ in })
            await fixture.backend.holdToolProviderUpdates()

            let turn = Task {
                try await runner.sendPrompt(
                    configuration: configuration,
                    prompt: "Explain the flush durability boundary of the recall maintenance",
                    attachments: [],
                    onEvent: { _ in }
                )
            }
            try await eventually("the preparation to be held while the recall waits for its embedding") {
                fixture.log.contains("tool-providers-held") && fixture.log.contains("embed")
            }
            // A backend reset fences the turn: it fails at its next
            // generation check, before it awaits the recall.
            await runner.shutdownBackendKeepingExternalTools()
            await fixture.backend.toolProvidersGate.open()
            await #expect(throws: (any Error).self) {
                _ = try await turn.value
            }

            // The failed turn cancelled the recall: opening the gate now
            // cannot complete it. A recall left running would get its
            // embedding, finish, and record its maintenance.
            await embedderGate.open()
            try await eventually("the recall to settle") {
                fixture.log.contains("embed-cancelled") || fixture.log.contains("embed-returned")
            }
            #expect(fixture.log.contains("embed-cancelled"))
            #expect(!fixture.log.contains("embed-returned"))
            try await fixture.expectNoRecordedMaintenance()
            #expect(!fixture.log.contains("main-prompt-1"))
            await runner.shutdown()
        }
    }

    @Test("A turn cancelled during the recall returns without waiting for it, sends no block, and records no maintenance")
    func aTurnCancelledDuringTheRecallDoesNotWaitForIt() async throws {
        let fixture = try TurnLifecycleFixture()
        defer { fixture.remove() }
        let embedderGate = TestGate()
        let embedder = RecordingEmbedder(log: fixture.log, gate: embedderGate)
        // The semantic bound at its maximum, the longest a recall can wait. A
        // turn that does not cancel its recall gets, at that bound, the
        // lexical block the recall prepared beside the held embedding; a
        // cancelled recall resolves to no block at once. The difference is
        // read from what the model request received, not from a clock.
        let environment = [
            MemoryAutomationSettings.environmentSemanticRecallTimeoutKey:
                String(MemoryAutomationSettings.maximumSemanticRecallTimeoutMilliseconds)
        ]
        try await fixture.run(embedder: embedder, environment: environment) {
            try await fixture.seedGraph(content: "The flush durability boundary keeps recall maintenance in memory")
            // A warm store with an embedder: the recall keeps waiting for the
            // embedding up to its semantic bound, seconds away.
            _ = try await fixture.registry.store(graphURL: fixture.graphURL)
            let runner = fixture.makeRunner()
            let configuration = fixture.configuration()
            try await runner.createSession(configuration: configuration)

            let log = fixture.log
            let turn = Task {
                do {
                    _ = try await runner.sendPrompt(
                        configuration: configuration,
                        prompt: "Explain the flush durability boundary of the recall maintenance",
                        attachments: [],
                        onEvent: { _ in }
                    )
                    log.append("turn-returned")
                } catch is CancellationError {
                    log.append("turn-cancelled")
                } catch {
                    log.append("turn-failed")
                }
            }
            try await eventually("the recall to wait for its embedding") {
                log.contains("embed")
            }
            turn.cancel()
            try await eventually("the cancelled turn to return") {
                log.contains("turn-returned") || log.contains("turn-cancelled") || log.contains("turn-failed")
            }
            #expect(log.contains("turn-cancelled"))
            // The recall was cancelled while its embedding was still held.
            await embedderGate.open()
            try await eventually("the recall to settle") {
                log.contains("embed-cancelled") || log.contains("embed-returned")
            }
            #expect(log.contains("embed-cancelled"))
            #expect(!log.contains("embed-returned"))
            #expect(await fixture.backend.memoryBlocks().allSatisfy { $0 == nil })
            try await fixture.expectNoRecordedMaintenance()
            await runner.shutdown()
        }
    }
}

// MARK: - Background consolidation

@Suite
struct SessionRunnerBackgroundConsolidationTests {
    /// A decision cue plus an observed project file: the ledger offers
    /// evidence, so the turn starts a consolidation (see `MemoryLearningLedger`).
    static let decisionPrompt = "We made a decision: the parser stays in Sources/Parser.swift for this release."

    /// A proposal the consolidation of `decisionPrompt` accepts: it cites the
    /// decision of the prompt and the file the scripted backend reads.
    static let decisionProposal = """
    {"kind":"decision","content":"The parser stays in Sources/Parser.swift for this release","references":["user-decision","read-1"],"causeReferences":[],"prevention":null,"existingID":null}
    """

    @Test("The response returns, and the turn ends, before the consolidation has finished")
    func theResponseDoesNotWaitForTheConsolidation() async throws {
        let fixture = try TurnLifecycleFixture()
        defer { fixture.remove() }
        try await fixture.run(embedder: nil) {
            let runner = fixture.makeRunner()
            let configuration = fixture.configuration()
            try await runner.createSession(configuration: configuration)
            await fixture.backend.holdProposals()

            let response = try await runner.sendPrompt(
                configuration: configuration,
                prompt: Self.decisionPrompt,
                attachments: [],
                onEvent: fixture.recordTurnEnd
            )
            #expect(response.text == "Done.")
            try await eventually("the consolidation to send its proposal") {
                fixture.log.contains("proposal-start")
            }
            // Still held: the turn did not wait for it.
            #expect(!fixture.log.contains("proposal-end"))
            #expect(!fixture.log.contains("proposal-cancelled"))
            let entries = fixture.log.entries()
            let turnEnded = try #require(entries.firstIndex(of: "turn-ended"))
            let proposalStarted = try #require(entries.firstIndex(of: "proposal-start"))
            #expect(turnEnded < proposalStarted)

            await fixture.backend.proposalGate.open()
            await runner.waitForMemoryConsolidation(sessionID: configuration.sessionID)
            #expect(fixture.log.contains("proposal-end"))
            #expect(await runner.backgroundMemoryWork.consolidations.isEmpty)
            await runner.shutdown()
        }
    }

    @Test("The next turn of the same session waits for the pending consolidation")
    func theNextTurnWaitsForThePendingConsolidation() async throws {
        let fixture = try TurnLifecycleFixture()
        defer { fixture.remove() }
        try await fixture.run(embedder: nil) {
            let runner = fixture.makeRunner()
            let configuration = fixture.configuration()
            try await runner.createSession(configuration: configuration)
            await fixture.backend.holdProposals()

            _ = try await runner.sendPrompt(
                configuration: configuration,
                prompt: Self.decisionPrompt,
                attachments: [],
                onEvent: { _ in }
            )
            try await eventually("the consolidation to send its proposal") {
                fixture.log.contains("proposal-start")
            }
            let next = Task {
                try await runner.sendPrompt(
                    configuration: configuration,
                    prompt: "Thanks, that is all.",
                    attachments: [],
                    onEvent: { _ in }
                )
            }
            // Room for a turn that did not wait to reach the model.
            try await Task.sleep(for: .milliseconds(150))
            #expect(!fixture.log.contains("main-prompt-2"))
            await fixture.backend.proposalGate.open()
            _ = try await next.value

            let entries = fixture.log.entries()
            let proposalEnded = try #require(entries.firstIndex(of: "proposal-end"))
            let secondPrompt = try #require(entries.firstIndex(of: "main-prompt-2"))
            #expect(proposalEnded < secondPrompt)
            await runner.shutdown()
        }
    }

    @Test("Cancelling the next turn while it waits for the pending consolidation returns at once, cancels the consolidation, and starts no recall")
    func cancellingTheNextTurnDuringTheWaitCancelsTheConsolidation() async throws {
        let fixture = try TurnLifecycleFixture()
        defer { fixture.remove() }
        let embedder = RecordingEmbedder(log: fixture.log, gate: nil)
        try await fixture.run(embedder: embedder) {
            try await fixture.seedGraph(content: "The parser stays in Sources/Parser.swift for this release")
            // A warm store with an embedder: a recall that started would ask
            // for its embedding at once.
            _ = try await fixture.registry.store(graphURL: fixture.graphURL)
            let runner = fixture.makeRunner()
            let configuration = fixture.configuration()
            try await runner.createSession(configuration: configuration)
            // A valid proposal, so the consolidation reaches the authorization
            // of its write. A custom interactive authorizer holds it there: the
            // authorization has no deadline of its own (the proposal request
            // has one of 8 s), so only the cancellation can end the wait.
            await fixture.backend.answerProposals(with: Self.decisionProposal)
            let log = fixture.log
            let authorizerGate = TestGate()
            let authorize: AgentToolAuthorizationHandler = { request in
                log.append("authorize:\(request.toolName)")
                do {
                    try await authorizerGate.wait()
                } catch {
                    log.append("authorize-cancelled")
                    return false
                }
                log.append("authorize-answered")
                return true
            }

            _ = try await runner.sendPrompt(
                configuration: configuration,
                prompt: Self.decisionPrompt,
                attachments: [],
                authorizeTool: authorize,
                onEvent: { _ in }
            )
            try await eventually("the consolidation to ask for its authorization") {
                log.contains("authorize:memory.write")
            }
            let embeddingsBefore = log.entries().filter { $0 == "embed" }.count

            let next = Task {
                do {
                    _ = try await runner.sendPrompt(
                        configuration: configuration,
                        prompt: "Thanks, that is all.",
                        attachments: [],
                        onEvent: { _ in }
                    )
                    log.append("next-returned")
                } catch is CancellationError {
                    log.append("next-cancelled")
                } catch {
                    log.append("next-failed")
                }
            }
            // Room for a turn that did not reach the wait for the consolidation.
            try await Task.sleep(for: .milliseconds(150))
            #expect(!log.contains("next-returned"))
            #expect(!log.contains("main-prompt-2"))

            // The authorizer stays held: the turn can only return because the
            // cancellation reached the consolidation it waits for. Without
            // that it would wait for an answer nobody gives, and the polling
            // times out.
            next.cancel()
            do {
                try await eventually("the cancelled turn to return while the consolidation is held") {
                    log.contains("next-returned") || log.contains("next-cancelled") || log.contains("next-failed")
                }
            } catch {
                await authorizerGate.open()
                throw error
            }
            #expect(log.contains("next-cancelled"))
            // The consolidation was cancelled in its authorization, wrote
            // nothing, and left the registry.
            try await eventually("the consolidation to be cancelled") {
                log.contains("authorize-cancelled")
            }
            #expect(!log.contains("authorize-answered"))
            try await eventually("the consolidation to leave the registry") {
                await runner.backgroundMemoryWork.consolidations.isEmpty
            }
            let store = try await fixture.registry.store(graphURL: fixture.graphURL)
            #expect(try await store.entries(includeArchived: true, offset: 0, limit: 10, filter: .none).count == 1)
            // The cancelled turn started no recall and never reached the model.
            // The settle time only gives a recall that did start the chance to
            // show: a correct run never depends on it.
            try await Task.sleep(for: .milliseconds(100))
            #expect(log.entries().filter { $0 == "embed" }.count == embeddingsBefore)
            #expect(!log.contains("main-prompt-2"))
            #expect(await fixture.backend.memoryBlocks().count == 1)

            // The session is not left blocked: the following turn runs.
            let response = try await runner.sendPrompt(
                configuration: configuration,
                prompt: "Thanks, that is all.",
                attachments: [],
                onEvent: { _ in }
            )
            #expect(response.text == "Done.")
            #expect(log.contains("main-prompt-2"))
            await runner.shutdown()
        }
    }

    @Test("Closing the session cancels the pending consolidation, and nothing is written")
    func closingTheSessionCancelsTheConsolidation() async throws {
        let fixture = try TurnLifecycleFixture()
        defer { fixture.remove() }
        try await fixture.run(embedder: nil) {
            let runner = fixture.makeRunner()
            let configuration = fixture.configuration()
            try await runner.createSession(configuration: configuration)
            await fixture.backend.holdProposals()

            _ = try await runner.sendPrompt(
                configuration: configuration,
                prompt: Self.decisionPrompt,
                attachments: [],
                onEvent: { _ in }
            )
            try await eventually("the consolidation to send its proposal") {
                fixture.log.contains("proposal-start")
            }
            await runner.closeSession(id: configuration.sessionID)
            #expect(await runner.backgroundMemoryWork.consolidations.isEmpty)
            // The proposal stops while its gate is still closed.
            try await eventually("the proposal to be cancelled") {
                fixture.log.contains("proposal-cancelled")
            }
            #expect(!fixture.log.contains("proposal-end"))
            let store = try await fixture.registry.store(graphURL: fixture.graphURL)
            #expect(try await store.entries(includeArchived: true, offset: 0, limit: 10, filter: .none).isEmpty)
            await fixture.backend.proposalGate.open()
            await runner.shutdown()
        }
    }

    @Test("The runner shutdown waits for the pending consolidation before it stops the backend")
    func theShutdownWaitsForTheConsolidation() async throws {
        let fixture = try TurnLifecycleFixture()
        defer { fixture.remove() }
        try await fixture.run(embedder: nil) {
            let runner = fixture.makeRunner()
            let configuration = fixture.configuration()
            try await runner.createSession(configuration: configuration)
            await fixture.backend.holdProposals()

            _ = try await runner.sendPrompt(
                configuration: configuration,
                prompt: Self.decisionPrompt,
                attachments: [],
                onEvent: { _ in }
            )
            try await eventually("the consolidation to send its proposal") {
                fixture.log.contains("proposal-start")
            }
            let shutdown = Task { await runner.shutdown() }
            // Room for a shutdown that did not wait to stop the backend.
            try await Task.sleep(for: .milliseconds(150))
            #expect(!fixture.log.contains("backend-shutdown"))
            await fixture.backend.proposalGate.open()
            await shutdown.value

            let entries = fixture.log.entries()
            let proposalEnded = try #require(entries.firstIndex(of: "proposal-end"))
            let backendShutdown = try #require(entries.firstIndex(of: "backend-shutdown"))
            #expect(proposalEnded < backendShutdown)
            #expect(!fixture.log.contains("proposal-cancelled"))
        }
    }
}

// MARK: - Headless recall-maintenance flush

@Suite
struct HeadlessRecallMaintenanceFlushTests {
    static let prompt = "Explain the flush durability boundary of the recall maintenance"

    @Test("A headless run writes the recall maintenance while the model is awaited; close and shutdown rewrite nothing and the JSONL order is unchanged")
    func headlessRunFlushesTheRecallMaintenanceDuringTheTurn() async throws {
        let fixture = try TurnLifecycleFixture()
        defer { fixture.remove() }
        try await fixture.run(embedder: DeterministicHashEmbeddingProvider()) {
            try await fixture.seedGraph(content: "The flush durability boundary keeps recall maintenance in memory")
            _ = try await fixture.registry.store(graphURL: fixture.graphURL)
            let runner = fixture.makeRunner()
            await fixture.backend.holdModel()
            let records = TestLog()
            let log = fixture.log
            let agentConfiguration = try AgentConfiguration(
                hostedModelID: "turn-lifecycle-model",
                availableModels: [
                    AgentSettingsModelManifest(
                        id: "turn-lifecycle-model",
                        kind: .remoteAPI,
                        modelID: "local/turn-lifecycle-model"
                    ),
                ],
                jsonl: true,
                workingDirectory: fixture.workspace.workspaceURL
            )
            let run = Task {
                try await ZenCODEHeadlessRunner.runTurn(
                    configuration: agentConfiguration,
                    prompt: Self.prompt,
                    sessionRunner: runner,
                    sessionConfiguration: fixture.configuration(),
                    jsonlSink: { data in
                        let type = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["type"] as? String
                        records.append(type ?? "?")
                        log.append("jsonl:\(type ?? "?")")
                    }
                )
            }
            // The model is still held, and the maintenance of the recall is
            // already on disk: the background flush wrote it.
            try await eventually("the recall maintenance to be written during the turn") {
                try await fixture.persistedRetrievalCount() > 0
            }
            #expect(fixture.log.contains("model-held"))
            #expect(!fixture.log.contains("model-released"))
            let written = try fixture.graphFileIdentity()

            await fixture.backend.modelGate.open()
            try await run.value

            // Close and shutdown found nothing left to rewrite.
            #expect(try fixture.graphFileIdentity() == written)
            #expect(records.entries() == ["run.started", "message.completed", "run.completed"])
            // The teardown still precedes the success records.
            let entries = fixture.log.entries()
            let backendShutdown = try #require(entries.firstIndex(of: "backend-shutdown"))
            let completed = try #require(entries.firstIndex(of: "jsonl:message.completed"))
            #expect(backendShutdown < completed)
        }
    }

    @Test("Outside headless runs the recall maintenance is still written at close, not during the turn")
    func otherSurfacesKeepTheCloseFlush() async throws {
        let fixture = try TurnLifecycleFixture()
        defer { fixture.remove() }
        try await fixture.run(embedder: DeterministicHashEmbeddingProvider()) {
            try await fixture.seedGraph(content: "The flush durability boundary keeps recall maintenance in memory")
            _ = try await fixture.registry.store(graphURL: fixture.graphURL)
            let runner = fixture.makeRunner()
            let configuration = fixture.configuration()
            try await runner.createSession(configuration: configuration)
            await fixture.backend.holdModel()

            let turn = Task {
                try await runner.sendPrompt(
                    configuration: configuration,
                    prompt: Self.prompt,
                    attachments: [],
                    onEvent: { _ in }
                )
            }
            // The recall has completed: the turn reached the model.
            try await eventually("the turn to reach the model") {
                fixture.log.contains("model-held")
            }
            #expect(!(await runner.flushesRecallMaintenanceAfterRecall))
            #expect(await runner.backgroundMemoryWork.recallFlushes.isEmpty)
            #expect(try await fixture.persistedRetrievalCount() == 0)

            await fixture.backend.modelGate.open()
            _ = try await turn.value
            #expect(try await fixture.persistedRetrievalCount() == 0)
            try await runner.closeSessionThrowing(id: configuration.sessionID)
            #expect(try await fixture.persistedRetrievalCount() > 0)
            await runner.shutdown()
        }
    }
}

// MARK: - Fixture

/// One isolated workspace, memory registry, scripted backend, and event log.
private struct TurnLifecycleFixture {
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

private struct GraphFileIdentity: Equatable {
    let inode: UInt64?
    let bytes: Data
}

/// A thread-safe ordered log of what the fakes observed.
private final class TestLog: Sendable {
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
private actor TestGate {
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
private func eventually(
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
private struct RecordingEmbedder: EmbeddingProvider {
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
private actor TurnLifecycleBackend: AgentRuntimeBackend {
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

    func createSessionIfNeeded(
        id: String,
        cwd: String,
        systemPrompt: String?,
        history: [AgentRuntimeMessage],
        cacheKey: String?,
        allowedToolNames: Set<String>?,
        thinkingSelection: AgentThinkingSelection?,
        preserveThinking: Bool
    ) {
        createSession(
            id: id,
            cwd: cwd,
            systemPrompt: systemPrompt,
            history: history,
            cacheKey: cacheKey,
            allowedToolNames: allowedToolNames,
            thinkingSelection: thinkingSelection,
            preserveThinking: preserveThinking
        )
    }

    func updateSessionOptions(
        id _: String,
        systemPrompt _: String?,
        allowedToolNames _: Set<String>?,
        thinkingSelection _: AgentThinkingSelection?,
        preserveThinking _: Bool
    ) {}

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

    func activeToolDescriptors() async -> [DirectToolDescriptor] {
        []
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
