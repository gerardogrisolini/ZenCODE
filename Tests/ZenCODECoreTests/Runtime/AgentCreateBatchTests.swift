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
                ["borrowed+", "events", "session", "providers"].map { "\(number):\($0)" }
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
            #expect(languageRequests.withLock { $0 } == ["root"])
            let participants = await runtime.sharedChat.participants(roomID: "root")
            #expect(Set(participants.filter { $0.kind == .agent }.map(\.id)) == Set(ids))
            #expect(participants.contains { $0.kind == .coordinator })
            await runtime.shutdown()
        }
    }

    @Test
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

    // MARK: - Prompt skills

    @Test func eachAgentListsOnlyTheSkillsItsProfileDeclares() async throws {
        try await Self.withWorkspace { workspace in
            try Self.installSkill("declared-skill")
            try Self.installSkill("other-skill")
            // System profiles, so both are visible to a project without a
            // saved agent selection.
            let declaring = AgentProfile(
                id: "developer",
                name: "Developer",
                role: .developer,
                tools: ["sub-agents"],
                skills: [AgentProfileSkill(name: "declared-skill")]
            )
            let bare = AgentProfile(id: "reviewer", name: "Reviewer", role: .reviewer)
            let probe = BatchBackendProbe()
            let runtime = Self.makeRuntime(probe, profile: declaring, otherProfiles: [bare])

            _ = try await runtime.createAgents(
                arguments: Self.batch([
                    Self.item("alpha"),
                    Self.item("beta", ["profile": .string("Reviewer")]),
                ]),
                workingDirectory: workspace,
                parentAllowedToolNames: nil
            )

            try #require(probe.backends.count == 2)
            #expect(try await Self.skillList(of: probe.backends[0])
                == #"{"skills":[{"description":"Test skill declared-skill.","name":"declared-skill"}]}"#)
            #expect(try await Self.skillList(of: probe.backends[1]) == #"{"skills":[]}"#)
            await runtime.shutdown()
        }
    }

    @Test func warnsAboutTheDeclaredSkillsThatAreNotInstalled() async throws {
        try await Self.withWorkspace { workspace in
            try Self.installSkill("declared-skill")
            let profile = AgentProfile(
                id: "developer",
                name: "Developer",
                role: .developer,
                tools: ["sub-agents"],
                skills: [
                    AgentProfileSkill(name: "declared-skill"),
                    AgentProfileSkill(name: "ghost-skill"),
                ]
            )
            let probe = BatchBackendProbe()
            let runtime = Self.makeRuntime(probe, profile: profile)

            let response = try await runtime.createAgents(
                arguments: Self.batch([Self.item("alpha")]),
                workingDirectory: workspace,
                parentAllowedToolNames: nil
            )

            #expect(response.hasSuffix(
                "\nWarning: agent \"alpha\" uses profile \"Developer\", "
                    + "which declares skills that are not installed: ghost-skill."
            ))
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
                "1:borrowed+", "1:events", "1:session", "1:providers",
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
                "1:borrowed+", "1:events", "1:orchestrator",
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
            #expect(probe.journal == [
                "1:borrowed+", "1:events", "1:orchestrator", "1:session", "1:providers",
            ])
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

    // MARK: - Binding verdicts

    @Test func closingASubAgentStoresItsVerdictAmongTheUsageStatistics() async throws {
        try await Self.withWorkspace { workspace in
            let recorder = UsageStatisticsRecorder(
                directory: { workspace.appendingPathComponent("Usage", isDirectory: true) },
                isEnabled: true
            )
            let profile = AgentProfile(
                id: "developer", name: "Developer", role: .developer, tools: ["sub-agents"],
                modelBindings: [AgentModelBinding(id: "low", modelID: "claude:haiku", capability: 3)]
            )
            let model = AgentSettingsModelManifest(
                id: "claude:haiku", kind: .remoteAPI, modelID: "haiku",
                provider: AgentRemoteProvider(id: "claude", modelID: "haiku")
            )
            let probe = BatchBackendProbe()
            let runtime = Self.makeRuntime(probe, profile: profile, models: [model])
            _ = try await runtime.createAgents(
                arguments: Self.batch([
                    Self.item("alpha", ["model": .string("binding:low"), "prompt": .string("Do the work.")])
                ]),
                workingDirectory: workspace,
                parentAllowedToolNames: nil,
                rootSessionID: "root"
            )
            let agentID = try #require(probe.backends.first?.agentID)
            let target: [String: JSONValue] = ["id": .string(agentID)]
            _ = await runtime.waitForAgents(arguments: target, rootSessionID: "root")

            let store = recorder.store()
            try await UsageStatisticsRecorder.$current.withValue(recorder) {
                let report = try await runtime.closeAgent(arguments: target, rootSessionID: "root")
                #expect(report.contains("latest_output:"))
                #expect(try store.loadVerdicts().isEmpty)
                let closed = try #require(await runtime.snapshots(for: [agentID]).first)
                // An agent already closed can still be judged, without closing it again.
                let judged = try await runtime.closeAgent(
                    arguments: target.merging(["accepted": .bool(false), "complexity": .number(7)]) { id, _ in id },
                    rootSessionID: "root"
                )
                #expect(!judged.contains("latest_output"))
                #expect(await runtime.snapshots(for: [agentID]).first?.updatedAt == closed.updatedAt)
            }
            await runtime.shutdown()

            let verdicts = try store.loadVerdicts()
            let day = try #require(verdicts.first?.day)
            #expect(verdicts == [BindingVerdict(
                accepted: false, complexity: 7, day: day, model: "claude:haiku", profile: "Developer"
            )])

            // The usage deltas share the month file: neither reader sees the other's lines.
            try store.append([
                UsageStatisticsKey(day: day, providerID: "provider", modelID: "claude:haiku"):
                    UsageStatisticsEntry(providerName: "Provider", totals: UsageStatisticsTotals(requests: 1))
            ])
            #expect(try store.loadEntries().values.map(\.totals.requests) == [1])
            #expect(try store.loadVerdicts() == verdicts)
        }
    }

    @Test
    func bindingAdviceFollowsTheVerdictsAroundTheCapability() {
        func verdicts(_ count: Int, complexity: Int, accepted: Bool = true) -> [BindingVerdict] {
            Array(repeating: BindingVerdict(
                accepted: accepted, complexity: complexity, day: "2026-12-20",
                model: "model-a", profile: "Developer"
            ), count: count)
        }
        func advice(_ judged: [BindingVerdict]) -> String {
            BindingStatistics.advice(capability: 6, verdicts: judged)
        }

        #expect(advice(verdicts(3, complexity: 4) + verdicts(2, complexity: 4, accepted: false)) == "lower to 5")
        #expect(advice(verdicts(5, complexity: 6)) == "raise to 7")
        #expect(advice(verdicts(5, complexity: 4)) == "keep")
        #expect(advice(verdicts(4, complexity: 6)) == "not enough data (4/5)")
        // Raised to 7, rejected there and back to 6: those rejections block the next raise.
        #expect(advice(verdicts(12, complexity: 6) + verdicts(2, complexity: 7, accepted: false)) == "keep")
    }

    @Test
    func aBindingTakesTheVerdictsOfTheModelItRefersToNow() {
        let models = ["haiku", "sonnet"].map { name in
            AgentSettingsModelManifest(
                id: "claude:\(name)", kind: .remoteAPI, modelID: name,
                provider: AgentRemoteProvider(id: "claude", modelID: name)
            )
        }
        // The binding kept the ID of its previous model and names the new one by an alias.
        let profile = AgentProfile(
            id: "developer", name: "Developer", role: .developer,
            modelBindings: [AgentModelBinding(id: "claude:haiku", modelID: "Sonnet", capability: 3)]
        )
        func verdicts(_ count: Int, model: String, accepted: Bool) -> [BindingVerdict] {
            Array(repeating: BindingVerdict(
                accepted: accepted, complexity: 3, day: "2026-12-20",
                model: model, profile: "Developer"
            ), count: count)
        }

        let markdown = BindingStatistics.markdown(
            profiles: [profile],
            models: models,
            verdicts: verdicts(5, model: "claude:haiku", accepted: false)
                + verdicts(2, model: "claude:sonnet", accepted: true),
            isRecordingEnabled: true
        )

        #expect(markdown.contains("| Developer | Sonnet | 3 | 2 | 0 |"))
    }

    @Test func closingAnAgentWhoseGraphIsNoLongerCurrentCancelsItsAttempt() async throws {
        try await Self.withWorkspace { workspace in
            let orchestrator = SessionTaskOrchestrator()
            let graph = try await orchestrator.createTasks(
                sessionID: "default",
                tasks: [TaskDefinition(id: "a", title: "A")]
            )
            let probe = BatchBackendProbe()
            let runtime = Self.makeRuntime(probe)
            await runtime.installTaskOrchestrator(orchestrator)
            _ = try await runtime.createAgents(
                arguments: Self.batch([Self.item("alpha", ["taskID": .string("a")])]),
                workingDirectory: workspace,
                parentAllowedToolNames: nil
            )
            let agentID = try #require(probe.backends.first?.agentID)
            // Another graph becomes current while the agent's attempt is active.
            _ = try await orchestrator.createGraph(
                sessionID: "default",
                id: "next",
                source: .manual,
                tasks: [TaskDefinition(id: "b", title: "B")],
                archivePreviousCurrent: false
            )

            _ = try await runtime.closeAgent(arguments: ["id": .string(agentID)], rootSessionID: "default")

            let task = try await orchestrator.task(sessionID: "default", taskID: "a", graphID: graph.id).task
            #expect(task.attempts.map(\.status) == [.cancelled])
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

    /// Installs a prompt skill in the catalog of the isolated support
    /// directory of ``withWorkspace(_:)``.
    private static func installSkill(_ name: String) throws {
        let directory = PromptSkillCatalog.appCatalogSearchRoots()[0]
            .appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try """
        ---
        name: \(name)
        description: Test skill \(name).
        ---

        Guidance of \(name).
        """.write(
            to: directory.appendingPathComponent("SKILL.md"),
            atomically: true,
            encoding: .utf8
        )
    }

    /// What `skills.list` answers through the provider registered on `backend`.
    private static func skillList(of backend: BatchRecordingBackend) async throws -> String {
        let provider = try #require(await backend.toolProviders.first)
        return try await provider.executor(
            AgentToolCall(id: "list", name: "skills.list", argumentsJSON: "{}")
        )
    }

    /// `profile` answers every reference but the names of `otherProfiles`.
    private static func makeRuntime(
        _ probe: BatchBackendProbe,
        profile: AgentProfile = developer,
        otherProfiles: [AgentProfile] = [],
        models: [AgentSettingsModelManifest] = []
    ) -> DirectSubAgentRuntime {
        DirectSubAgentRuntime(
            contextualBackendFactory: { try probe.makeBackend($0) },
            profileResolver: { payload in
                otherProfiles.first { $0.name == payload.profileReference } ?? profile
            },
            modelCatalogProvider: { .available(models: models) },
            coordinatesLiveManifestReads: false,
            parentProfileID: developer.id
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

struct BatchBackendUnavailable: LocalizedError, Equatable {
    let request: Int

    var errorDescription: String? { "backend \(request) unavailable" }
}
