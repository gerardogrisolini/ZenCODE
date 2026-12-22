//
//  AgentCreateBatchTests.swift
//  ZenCODE
//
//  Characterization of one `agent.create` batch: the backends it opens and the
//  order in which it prepares them, and what its rollback leaves behind when a
//  later step fails.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODERuntime

struct AgentCreateBatchTests {
    private static let developer = AgentProfile(
        id: "developer",
        name: "Developer",
        role: .developer,
        tools: ["sub-agents"]
    )

    // MARK: - Creation

    @Test func createsTwoTasklessAgentsAndOpensTheirSessions() async throws {
        try await Self.withWorkspace { workspace in
            let probe = BatchBackendProbe()
            let runtime = Self.makeRuntime(probe)
            let languageRequests = Mutex<[String]>([])
            await runtime.updateResponseLanguageSectionProvider { rootSessionID in
                languageRequests.withLock { $0.append(rootSessionID) }
                return "## Response language\nAnswer in Italian."
            }
            await runtime.installPromptSkillToolProvider(AgentToolProvider(tools: []) { _ in "" })

            let response = try await runtime.createAgents(
                arguments: Self.batch([Self.item("alpha"), Self.item("beta")]),
                workingDirectory: workspace,
                parentAllowedToolNames: ["agent.create"],
                rootSessionID: "root",
                delegatingSessionID: "delegating"
            )

            let ids = probe.backends.map(\.agentID)
            try #require(ids.count == 2)
            #expect(response == """
                Created 2 delegated sub-agents.
                Sub-agents:
                - \(ids[0]) name=alpha status=idle pending=false profile=Developer
                - \(ids[1]) name=beta status=idle pending=false profile=Developer
                """)
            let records = await runtime.snapshots(for: ids)
            #expect(records.map(\.name) == ["alpha", "beta"])
            #expect(records.map(\.rootSessionID) == ["root", "root"])
            #expect(Set(records.map(\.overviewBatchID)).count == 1)
            #expect(records.map(\.isInCurrentOverviewWave) == [true, true])

            #expect(probe.journal == [1, 2].flatMap { number in
                ["borrowed+", "events", "language", "session", "providers"].map { "\(number):\($0)" }
            })
            for backend in probe.backends {
                let session = try #require(await backend.session)
                #expect(session.id == "\(backend.agentID)_session")
                #expect(session.cwd == workspace.path)
                #expect(session.systemPrompt?.contains("Answer in Italian.") == true)
                #expect(await backend.providerSessionID == session.id)
            }
            #expect(probe.contexts.map(\.sharedChatSenderID) == ids)
            #expect(probe.contexts.map(\.sharedChatRoomID) == ["root", "root"])
            #expect(probe.contexts.map(\.delegatingSessionID) == ["delegating", "delegating"])
            #expect(probe.contexts.map(\.isDelegatedCoordinator) == [false, false])
            #expect(languageRequests.withLock { $0 } == ["root"])
            let participants = await runtime.sharedChat.participants(roomID: "root")
            #expect(Set(participants.filter { $0.kind == .agent }.map(\.id)) == Set(ids))
            #expect(participants.contains { $0.kind == .coordinator })
            await runtime.shutdown()
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aPromptIsQueuedForTheNewAgent() async throws {
        try await Self.withWorkspace { workspace in
            let probe = BatchBackendProbe()
            let runtime = Self.makeRuntime(probe)

            let response = try await runtime.createAgents(
                arguments: Self.batch([Self.item("alpha", ["prompt": .string("Do the work.")])]),
                workingDirectory: workspace,
                parentAllowedToolNames: nil
            )

            #expect(response.hasPrefix("Created 1 delegated sub-agent.\n"))
            #expect(response.contains("status=queued pending=true"))
            var prompts = probe.prompts.makeAsyncIterator()
            #expect(await prompts.next()?.contains("Do the work.") == true)
            await runtime.shutdown()
        }
    }

    // MARK: - Rollback

    @Test func aFailureAtTheSecondAgentRemovesTheFirstAndShutsItDown() async throws {
        try await Self.withWorkspace { workspace in
            let probe = BatchBackendProbe(failingRequests: [2])
            let runtime = Self.makeRuntime(probe)
            probe.observeShutdown { _ in await Self.leftovers(of: runtime) }

            await #expect(throws: BatchBackendUnavailable(request: 2)) {
                _ = try await runtime.createAgents(
                    arguments: Self.batch([Self.item("alpha"), Self.item("beta")]),
                    workingDirectory: workspace,
                    parentAllowedToolNames: nil
                )
            }

            #expect(await runtime.snapshots().isEmpty)
            #expect(probe.journal == [
                "1:borrowed+", "1:events", "1:language", "1:session",
                "1:borrowed-", "1:shutdown records=0 chat=0",
            ])
            await runtime.shutdown()
        }
    }

    @Test func aRefusedChatRegistrationRemovesItsRecordToo() async throws {
        try await Self.withWorkspace { workspace in
            let probe = BatchBackendProbe()
            let runtime = Self.makeRuntime(probe)
            probe.observeShutdown { _ in await Self.leftovers(of: runtime) }
            _ = try await runtime.sharedChat.registerCoordinator(roomID: "default")
            let fillers = AgentSharedChat.maximumParticipantsPerRoom - 1
            for index in 0..<fillers {
                _ = try await runtime.sharedChat.registerAgent(
                    id: "filler-\(index)",
                    name: "filler",
                    roomID: "default"
                )
            }

            await #expect(throws: AgentSharedChat.Error.self) {
                _ = try await runtime.createAgents(
                    arguments: Self.batch([Self.item("alpha")]),
                    workingDirectory: workspace,
                    parentAllowedToolNames: nil
                )
            }

            #expect(await runtime.snapshots().isEmpty)
            #expect(probe.journal.last == "1:shutdown records=0 chat=\(fillers)")
            await runtime.shutdown()
        }
    }

    @Test func aFailureBeforeTheRecordShutsDownTheStartedBackend() async throws {
        try await Self.withWorkspace { workspace in
            let orchestrator = SessionTaskOrchestrator()
            // A session with task-graph state of its own cannot be registered
            // as delegated, so the step after the orchestrator install fails.
            let probe = BatchBackendProbe { sessionID, orchestrator in
                _ = try? await orchestrator.createTasks(
                    sessionID: sessionID,
                    tasks: [TaskDefinition(id: "own", title: "Own")]
                )
            }
            let runtime = Self.makeRuntime(probe)
            await runtime.installTaskOrchestrator(orchestrator)

            await #expect(throws: SessionTaskOrchestratorError.self) {
                _ = try await runtime.createAgents(
                    arguments: Self.batch([Self.item("alpha")]),
                    workingDirectory: workspace,
                    parentAllowedToolNames: nil
                )
            }

            #expect(await runtime.snapshots().isEmpty)
            #expect(probe.journal == [
                "1:borrowed+", "1:events", "1:language", "1:orchestrator",
                "1:borrowed-", "1:shutdown",
            ])
            await runtime.shutdown()
        }
    }

    // MARK: - Tasks

    @Test func claimsTheTaskAndScopesTheSessionOfATaskBoundAgent() async throws {
        try await Self.withWorkspace { workspace in
            let orchestrator = SessionTaskOrchestrator()
            _ = try await orchestrator.createTasks(
                sessionID: "default",
                tasks: [TaskDefinition(id: "a", title: "A", complexity: 8)]
            )
            let profile = AgentProfile(
                id: "developer",
                name: "Developer",
                role: .developer,
                tools: ["sub-agents"],
                modelBindings: [AgentModelBinding(id: "low", modelID: "claude:haiku", capability: 3)]
            )
            let probe = BatchBackendProbe()
            let runtime = Self.makeRuntime(probe, profile: profile, models: [
                AgentSettingsModelManifest(
                    id: "claude:haiku",
                    kind: .remoteAPI,
                    modelID: "haiku",
                    provider: AgentRemoteProvider(id: "claude", modelID: "haiku")
                ),
            ])
            await runtime.installTaskOrchestrator(orchestrator)

            let response = try await runtime.createAgents(
                arguments: Self.batch([Self.item("alpha", [
                    "taskID": .string("a"),
                    "model": .string("binding:low"),
                ])]),
                workingDirectory: workspace,
                parentAllowedToolNames: nil
            )

            let agentID = try #require(probe.backends.first?.agentID)
            let record = try #require(await runtime.snapshots(for: [agentID]).first)
            let task = try await orchestrator.task(sessionID: "default", taskID: "a").task
            #expect(task.status == .inProgress)
            #expect(task.activeAttempt?.agentID == agentID)
            #expect(record.taskAttemptID == task.activeAttemptID)
            #expect(await orchestrator.executionScope(for: "\(agentID)_session")?.attemptID
                == task.activeAttemptID)
            #expect(response.contains(" task=a attempt=1 "))
            #expect(response.contains(
                "\nWarning: task \"a\" has complexity 8 but agent \"alpha\" uses profile \"Developer\""
            ))
            #expect(probe.journal == ["1:borrowed+", "1:events", "1:orchestrator", "1:session"])
            await runtime.shutdown()
        }
    }

    @Test func aFailedTaskBoundBatchInterruptsItsAttempts() async throws {
        try await Self.withWorkspace { workspace in
            let orchestrator = SessionTaskOrchestrator()
            _ = try await orchestrator.createTasks(
                sessionID: "default",
                tasks: [TaskDefinition(id: "a", title: "A"), TaskDefinition(id: "b", title: "B")]
            )
            let probe = BatchBackendProbe(failingRequests: [2])
            let runtime = Self.makeRuntime(probe)
            await runtime.installTaskOrchestrator(orchestrator)
            probe.observeShutdown { sessionID in
                let scoped = await orchestrator.executionScope(for: sessionID) != nil
                return await Self.leftovers(of: runtime) + " scoped=\(scoped)"
            }

            await #expect(throws: BatchBackendUnavailable(request: 2)) {
                _ = try await runtime.createAgents(
                    arguments: Self.batch([
                        Self.item("alpha", ["taskID": .string("a")]),
                        Self.item("beta", ["taskID": .string("b")]),
                    ]),
                    workingDirectory: workspace,
                    parentAllowedToolNames: nil
                )
            }

            for taskID in ["a", "b"] {
                let task = try await orchestrator.task(sessionID: "default", taskID: taskID).task
                #expect(task.activeAttemptID == nil)
                #expect(task.attempts.map(\.status) == [.interrupted])
                #expect(task.attempts.first?.error
                    == "sub-agent batch creation failed: backend 2 unavailable")
            }
            #expect(probe.journal.last == "1:shutdown records=0 chat=0 scoped=false")
            await runtime.shutdown()
        }
    }

    // MARK: - Reservations

    @Test func aFailedTasklessBatchReleasesItsReservations() async throws {
        try await Self.withWorkspace { workspace in
            let orchestrator = SessionTaskOrchestrator()
            let probe = BatchBackendProbe(failingRequests: [2])
            let runtime = Self.makeRuntime(probe)
            await runtime.installTaskOrchestrator(orchestrator)
            probe.observeShutdown { sessionID in
                // A session still registered as delegated cannot create tasks.
                let graph = try? await orchestrator.createTasks(
                    sessionID: sessionID,
                    tasks: [TaskDefinition(id: "probe", title: "Probe")]
                )
                return "delegated=\(graph == nil)"
            }
            // Without the task tools the two reservations are not exclusive.
            await #expect(throws: BatchBackendUnavailable(request: 2)) {
                _ = try await runtime.createAgents(
                    arguments: Self.batch([Self.item("alpha"), Self.item("beta")]),
                    workingDirectory: workspace,
                    parentAllowedToolNames: ["agent.create"]
                )
            }
            #expect(probe.journal.last == "1:shutdown delegated=true")
            let firstSessionID = "\(try #require(probe.backends.first?.agentID))_session"
            _ = try await orchestrator.createGraph(
                sessionID: firstSessionID,
                id: "released",
                source: .manual,
                tasks: [TaskDefinition(id: "a", title: "A")]
            )

            // An exclusive reservation needs every earlier one released.
            let response = try await runtime.createAgents(
                arguments: Self.batch([Self.item("gamma")]),
                workingDirectory: workspace,
                parentAllowedToolNames: nil
            )
            #expect(response.hasPrefix("Created 1 delegated sub-agent.\n"))
            // And it is observable while its agent is open.
            await #expect(throws: DirectSubAgentRuntimeError.self) {
                _ = try await runtime.createAgents(
                    arguments: Self.batch([Self.item("delta")]),
                    workingDirectory: workspace,
                    parentAllowedToolNames: nil
                )
            }
            await runtime.shutdown()
        }
    }

    // MARK: - Delegated coordinator

    @Test(.timeLimit(.minutes(1)))
    func theDelegatedCoordinatorIsRolledBackThenCreatedAndDelegates() async throws {
        try await Self.withWorkspace { workspace in
            let orchestrator = SessionTaskOrchestrator()
            let probe = BatchBackendProbe(failingRequests: [1, 3])
            let runtime = Self.makeRuntime(probe, parentRole: .generic)
            await runtime.installTaskOrchestrator(orchestrator)
            let arguments = Self.batch([[
                "name": .string("project"),
                "coordinator": .bool(true),
                "profileRole": .string("developer"),
                "prompt": .string("Do the work."),
            ]])
            func createCoordinator() async throws -> String {
                try await runtime.createAgents(
                    arguments: arguments,
                    workingDirectory: workspace,
                    parentAllowedToolNames: nil
                )
            }

            // The reservation is made before the backend exists.
            await #expect(throws: BatchBackendUnavailable(request: 1)) { _ = try await createCoordinator() }
            #expect(await orchestrator.delegatedCoordinatorSessionID(forRootSessionID: "default") == nil)

            let response = try await createCoordinator()
            let coordinatorID = try #require(probe.backends.first?.agentID)
            #expect(await orchestrator.delegatedCoordinatorSessionID(forRootSessionID: "default")
                == "\(coordinatorID)_session")
            #expect(response.contains(" coordinator=true"))
            // The role-resolution note follows the snapshots.
            #expect(response.components(separatedBy: "\n").count == 4)
            var prompts = probe.prompts.makeAsyncIterator()
            #expect(await prompts.next()?.contains("Do the work.") == true)

            // A forwarded batch that fails leaves no reservation behind, so the
            // same batch succeeds when sent again.
            let coordinator = try #require(await runtime.agents[coordinatorID])
            let worker = Self.batch([Self.item("worker")])
            await #expect(throws: BatchBackendUnavailable(request: 3)) {
                _ = try await runtime.createAgents(arguments: worker, actingCoordinator: coordinator)
            }
            #expect(await runtime.snapshots().map(\.id) == [coordinatorID])
            _ = try await runtime.createAgents(arguments: worker, actingCoordinator: coordinator)
            let workerID = try #require(probe.backends.last?.agentID)
            #expect(await runtime.snapshots(for: [workerID]).first?.parentAgentID == coordinatorID)
            await runtime.shutdown()
        }
    }

    // MARK: - Support

    private static func item(
        _ name: String,
        _ fields: [String: JSONValue] = [:]
    ) -> [String: JSONValue] {
        fields.merging(["name": .string(name), "profile": .string("Developer")]) { field, _ in field }
    }

    private static func batch(_ items: [[String: JSONValue]]) -> [String: JSONValue] {
        ["agents": .array(items.map { .object($0) })]
    }

    private static func makeRuntime(
        _ probe: BatchBackendProbe,
        profile: AgentProfile = developer,
        models: [AgentSettingsModelManifest] = [],
        parentRole: AgentProfileRole = .developer
    ) -> DirectSubAgentRuntime {
        DirectSubAgentRuntime(
            contextualBackendFactory: { try probe.makeBackend($0) },
            profileResolver: { _ in profile },
            modelCatalogProvider: { .available(models: models) },
            profileCatalogProvider: { [profile] },
            coordinatesLiveManifestReads: false,
            parentProfileID: parentRole.rawValue,
            parentProfileRole: parentRole
        )
    }

    /// What is left of the agents when a backend is being shut down.
    private static func leftovers(of runtime: DirectSubAgentRuntime) async -> String {
        let records = await runtime.snapshots().count
        let participants = await runtime.sharedChat.participants(roomID: "default")
        return "records=\(records) chat=\(participants.filter { $0.kind == .agent }.count)"
    }

    /// Runs `body` in a UUID-named workspace, with a support directory of its
    /// own, both removed afterwards.
    private static func withWorkspace(
        _ body: (URL) async throws -> Void
    ) async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("AgentCreateBatchTests-\(UUID().uuidString)", isDirectory: true)
        let support = base.appendingPathComponent("Support", isDirectory: true)
        let workspace = base.appendingPathComponent("Workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try await AppStorageDirectory.withSupportDirectoryURL(support) {
            try await body(workspace)
        }
    }
}

private struct BatchBackendUnavailable: LocalizedError, Equatable {
    let request: Int

    var errorDescription: String? { "backend \(request) unavailable" }
}

/// The backend factory of a test: it numbers its requests, fails the chosen
/// ones, and records what the runtime asks of each backend it makes.
private final class BatchBackendProbe: Sendable {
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

private actor BatchRecordingBackend: InertAgentBackend {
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

    func updateToolProviders(_: [AgentToolProvider], sessionID: String?) {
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
