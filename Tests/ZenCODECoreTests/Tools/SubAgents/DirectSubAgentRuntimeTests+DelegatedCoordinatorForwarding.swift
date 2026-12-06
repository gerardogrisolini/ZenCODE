//
//  DirectSubAgentRuntimeTests+DelegatedCoordinatorForwarding.swift
//  ZenCODE
//
//  The forwarding of `agent.create`, `agent.wait`, and `agent.close` to the
//  delegated coordinator through the borrowed surface: it delegates by role
//  only, in its own directory, under its grant, and through its own session;
//  it waits for and closes only its own sub-agents; its `tasks.cancel` closes
//  the sub-agent of the cancelled task; every other agent is still refused
//  those tools; and the supervised root is refused `agent.create` while
//  keeping the rest of its surface.
//
//  Then the `agent.create` that the delegated coordinator forwards to the root
//  runtime, beyond its contract: a coordinator that stops around the
//  reservation of its taskless sub-agents leaves no reservation under any
//  key, and one that stops after the first sub-agent of a batch is recorded
//  leaves nothing of the batch; its sub-agents expose and inherit features
//  through the session whose exposures it reads, the root's when it inherits
//  them and its own otherwise, and it is told of them once; the coordinator
//  of an organizer works in a known project and delegates only inside it;
//  and a symbolic link inside its directory that leads outside is refused.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

extension DirectSubAgentRuntimeTests {
    /// A restricted root grant that lets the root's own profile create the
    /// delegated coordinator, which then inherits it: it has the sub-agents
    /// tools and no task workflow tool, so a taskless batch may hold several
    /// items.
    private static let restrictedRootGrant: Set<String> = [
        "local.read", "agent.create", "agent.list", "agent.get", "agent.message", "agent.wait", "agent.close",
    ]

    /// The system Developer profile, the root's own in the fixtures that
    /// make the delegated coordinator inherit the root's grant.
    private static func developerProfile() throws -> AgentProfile {
        try #require(delegatedCoordinatorProfiles.first { $0.role == .developer })
    }

    /// When the delegated coordinator stops during a forwarded `agent.create`.
    enum ForwardedCreationStop: Sendable {
        /// While the batch is prepared, after the entry check and before the
        /// taskless reservations, with its registration already ended.
        case beforeTheReservation
        /// Closed after the taskless reservations, which also ends its
        /// registration, before any sub-agent is recorded.
        case afterTheReservation
    }

    private static let coordinatorOnlyForTheRootMessage =
        "agent.create coordinator is available only to the root coordinator"
    private static let delegatedCoordinatorProfileMessage =
        "agent.create profile is not available to a delegated coordinator: pass profileRole and complexity"
    private static let delegatedCoordinatorModelMessage =
        "agent.create model is not available to a delegated coordinator: the runtime selects the binding"

    /// The refusal of `toolName` for `target`, which `coordinator` did not create.
    private static func notOwnSubAgentMessage(
        _ toolName: String,
        target: DirectSubAgentRuntime.AgentSnapshot,
        coordinator: DirectSubAgentRuntime.AgentSnapshot
    ) -> String {
        "\(toolName) target '\(target.name)' (\(target.id)) is not a sub-agent of delegated "
            + "coordinator '\(coordinator.name)' (\(coordinator.id)): a delegated coordinator "
            + "targets only the sub-agents it created"
    }

    // MARK: - Forwarded tools

    // MARK: agent.create

    @Test
    func aDelegatedCoordinatorCreatesSubAgentsByRoleWithAndWithoutATaskThroughItsExecutor() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedCoordinatorFixture(workingDirectory: workingDirectory)
            let coordinator = try await createDelegatedCoordinator(in: fixture)
            let coordinatorSessionID = "\(coordinator.id)_session"
            let coordinatorReservations = try #require(
                await fixture.orchestrator.tasklessDelegationReservations["root"]
            )
            let executor = try await makeDelegatedCoordinatorExecutor(in: fixture)

            // Without a task: the sub-agent is registered as delegated, with
            // the real root, and holds a taskless reservation of the root.
            let created = try await executor.run("agent.create", [
                "agents": [["name": "scout", "profileRole": "planner", "complexity": 3]],
            ])
            let scout = try #require(await fixture.runtime.snapshots().first { $0.name == "scout" })
            #expect(created.contains("parent=\(coordinator.id)"))
            #expect(scout.parentAgentID == coordinator.id)
            #expect(scout.rootSessionID == "root")
            #expect(scout.taskID == nil)
            #expect(scout.profileRole == .planner)
            #expect(!scout.isDelegatedCoordinator)
            let scoutSessionID = "\(scout.id)_session"
            let scoutRegistration = try #require(await fixture.orchestrator.delegatedSessions[scoutSessionID])
            #expect(scoutRegistration.rootSessionID == "root")
            #expect(scoutRegistration.coordinatorReservationID == nil)
            #expect(await fixture.orchestrator.executionScope(for: scoutSessionID) == nil)
            let scoutReservation = try #require(
                await fixture.runtime.agents[scout.id]?.tasklessDelegationReservationID
            )
            #expect(
                await fixture.orchestrator.tasklessDelegationReservations["root"]
                    == coordinatorReservations.union([scoutReservation])
            )
            let scoutContext = try #require(
                fixture.recorder.contexts.first { $0.sharedChatSenderID == scout.id }
            )
            #expect(scoutContext.delegatingSessionID == coordinatorSessionID)
            #expect(scoutContext.sharedChatRoomID == "root")
            #expect(!scoutContext.isDelegatedCoordinator)
            let scoutSession = try #require(
                await fixture.backend.createdSessions().first { $0.id == scoutSessionID }
            )
            #expect(scoutSession.cwd == workingDirectory.path)

            // The coordinator closes it, so that its task graph may become active.
            _ = try await executor.run("agent.close", ["id": scout.id])
            #expect(await fixture.orchestrator.delegatedSessions[scoutSessionID] == nil)
            #expect(await fixture.orchestrator.tasklessDelegationReservations["root"] == coordinatorReservations)

            // With a task of the graph the coordinator created: the graph and
            // the execution scope belong to the root.
            _ = try await executor.run("tasks.create", [
                "graphID": "graph",
                "tasks": [["id": "report", "title": "Report findings", "complexity": 3]],
            ])
            _ = try await executor.run("agent.create", [
                "agents": [["name": "reporter", "profileRole": "developer", "taskID": "report"]],
            ])
            let reporter = try #require(await fixture.runtime.snapshots().first { $0.name == "reporter" })
            #expect(reporter.parentAgentID == coordinator.id)
            #expect(reporter.rootSessionID == "root")
            #expect(reporter.taskID == "report")
            let reporterSessionID = "\(reporter.id)_session"
            let scope = try #require(await fixture.orchestrator.executionScope(for: reporterSessionID))
            #expect(scope.rootSessionID == "root")
            #expect(scope.graphID == "graph")
            #expect(scope.taskID == "report")
            #expect(scope.attemptID == reporter.taskAttemptID)
            #expect(await fixture.orchestrator.delegatedSessions[reporterSessionID] == nil)
            #expect(try await fixture.orchestrator.graphSnapshots(sessionID: "root").map(\.id) == ["graph"])
            let report = try await fixture.orchestrator.task(sessionID: coordinatorSessionID, taskID: "report").task
            #expect(report.activeAttempt?.agentID == reporter.id)
            #expect(
                fixture.recorder.contexts.first { $0.sharedChatSenderID == reporter.id }?.delegatingSessionID
                    == coordinatorSessionID
            )

            await executor.shutdown()
            await fixture.runtime.shutdown()
        }
    }

    @Test
    func aDelegatedCoordinatorIsRefusedProfileModelAndCoordinatorItems() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedCoordinatorFixture(workingDirectory: workingDirectory)
            let coordinator = try await createDelegatedCoordinator(in: fixture)
            let reservations = await fixture.orchestrator.tasklessDelegationReservations
            let registrations = await fixture.orchestrator.delegatedSessions.keys.sorted()

            let role: [String: Any] = ["name": "worker", "profileRole": "developer", "complexity": 3]
            let cases: [(items: [[String: Any]], message: String)] = [
                ([["name": "worker", "profile": "Developer"]], Self.delegatedCoordinatorProfileMessage),
                // The profile is refused before the model.
                ([["name": "worker", "profile": "Developer", "model": "any"]], Self.delegatedCoordinatorProfileMessage),
                ([role.merging(["model": "any"]) { $1 }], Self.delegatedCoordinatorModelMessage),
                // One refused item refuses its whole batch.
                ([role, ["name": "other", "profile": "Planner"]], Self.delegatedCoordinatorProfileMessage),
                // A delegated coordinator is never the root coordinator.
                ([role.merging(["coordinator": true]) { $1 }], Self.coordinatorOnlyForTheRootMessage),
            ]
            for (items, message) in cases {
                let refusal = await forwardedCreationRefusal(
                    ["agents": items],
                    as: coordinator.id,
                    in: fixture
                )
                #expect(refusal == message)
            }

            #expect(fixture.recorder.contexts.count == 1)
            #expect(await fixture.backend.createdSessions().count == 1)
            #expect(await fixture.runtime.snapshots().map(\.id) == [coordinator.id])
            #expect(await fixture.orchestrator.tasklessDelegationReservations == reservations)
            #expect(await fixture.orchestrator.delegatedSessions.keys.sorted() == registrations)

            await fixture.runtime.shutdown()
        }
    }

    @Test
    func aDelegatedCoordinatorDelegatesOnlyInsideItsOwnWorkingDirectory() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let teamDirectory = workingDirectory.appendingPathComponent("team", isDirectory: true)
            try FileManager.default.createDirectory(
                at: teamDirectory.appendingPathComponent("module", isDirectory: true),
                withIntermediateDirectories: true
            )
            let fixture = await makeDelegatedCoordinatorFixture(workingDirectory: workingDirectory)
            let coordinator = try await createDelegatedCoordinator(
                in: fixture,
                ["workingDirectory": .string("team")]
            )
            let coordinatorDirectory = try #require(
                await fixture.runtime.activeDelegatedCoordinator(rootSessionID: "root")?.workingDirectory
            )
            #expect(coordinatorDirectory.standardizedFileURL == teamDirectory.standardizedFileURL)

            // The root's own directory is outside the coordinator's.
            for outside in [workingDirectory.path, ".."] {
                let refusal = await forwardedCreationRefusal(
                    ["agents": [[
                        "name": "worker", "profileRole": "developer", "complexity": 3,
                        "workingDirectory": outside,
                    ]]],
                    as: coordinator.id,
                    in: fixture
                )
                #expect(refusal?.hasPrefix(
                    "agent.create workingDirectory must be an existing directory inside "
                        + coordinatorDirectory.standardizedFileURL.path
                ) == true)
            }
            #expect(await fixture.runtime.snapshots().map(\.id) == [coordinator.id])

            // A relative directory resolves from the coordinator's, and an
            // item without one works in the coordinator's directory.
            _ = try await executeBorrowedTool(
                "agent.create",
                ["agents": [[
                    "name": "worker", "profileRole": "developer", "complexity": 3,
                    "workingDirectory": "module",
                ]]],
                as: coordinator.id,
                in: fixture
            )
            let worker = try #require(await fixture.runtime.snapshots().first { $0.name == "worker" })
            let session = try #require(
                await fixture.backend.createdSessions().first { $0.id == "\(worker.id)_session" }
            )
            #expect(
                URL(fileURLWithPath: session.cwd).standardizedFileURL
                    == teamDirectory.appendingPathComponent("module", isDirectory: true).standardizedFileURL
            )

            await fixture.runtime.shutdown()
        }
    }

    @Test(arguments: [false, true])
    func aDelegatedCoordinatorThatStopsDuringTheCreationLeavesNoSubAgent(taskBound: Bool) async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedCoordinatorFixture(
                workingDirectory: workingDirectory,
                factoryHook: { runtime, context in
                    // While the sub-agent's backend is made, the coordinator fails.
                    guard !context.isDelegatedCoordinator else { return }
                    runtime.assumeIsolated { runtime in
                        guard let coordinator = runtime.activeDelegatedCoordinator(rootSessionID: "root") else {
                            return
                        }
                        runtime.mutateAgent(coordinator.id) { $0.status = .failed }
                    }
                }
            )
            let coordinator = try await createDelegatedCoordinator(in: fixture)
            let coordinatorSessionID = "\(coordinator.id)_session"
            var item: [String: Any] = ["name": "worker", "profileRole": "developer", "complexity": 3]
            if taskBound {
                _ = try await fixture.orchestrator.createTasks(
                    sessionID: coordinatorSessionID,
                    graphID: "graph",
                    tasks: [TaskDefinition(id: "a", title: "A", complexity: 3)]
                )
                item = ["name": "worker", "profileRole": "developer", "taskID": "a"]
            }
            let reservations = await fixture.orchestrator.tasklessDelegationReservations
            let registrations = await fixture.orchestrator.delegatedSessions.keys.sorted()

            await #expect(throws: DirectSubAgentRuntime.inactiveDelegatedCoordinatorDenial(id: coordinator.id)) {
                _ = try await executeBorrowedTool("agent.create", ["agents": [item]], as: coordinator.id, in: fixture)
            }

            // The sub-agent's backend and session existed: the rollback shut
            // the backend down and left no record, registration, scope,
            // reservation, chat participant, or active attempt.
            #expect(fixture.recorder.contexts.count == 2)
            let workerID = try #require(fixture.recorder.contexts.last?.sharedChatSenderID)
            #expect(await fixture.backend.createdSessions().count == 2)
            #expect(await fixture.backend.shutdownCount() == 1)
            #expect(await fixture.runtime.snapshots().map(\.id) == [coordinator.id])
            #expect(await fixture.orchestrator.tasklessDelegationReservations == reservations)
            #expect(await fixture.orchestrator.delegatedSessions.keys.sorted() == registrations)
            #expect(await fixture.orchestrator.executionScope(for: "\(workerID)_session") == nil)
            #expect(
                !(await fixture.runtime.sharedChatParticipants(rootSessionID: "root")).contains { $0.id == workerID }
            )
            if taskBound {
                let task = try await fixture.orchestrator.task(sessionID: coordinatorSessionID, taskID: "a").task
                #expect(task.attempts.count == 1)
                #expect(task.attempts.last?.status == .interrupted)
                #expect(task.activeAttempt?.status.isActive != true)
            }

            await fixture.runtime.shutdown()
        }
    }

    // MARK: agent.wait

    @Test
    func aForwardedWaitConsidersOnlyTheCoordinatorsSubAgentsAndItsOwnMailbox() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let backend = CapturingSubAgentRuntimeBackend(blocksPrompts: true)
            let fixture = await makeDelegatedCoordinatorFixture(
                workingDirectory: workingDirectory,
                backend: backend
            )
            // The coordinator's turn is running, as when it calls agent.wait.
            let coordinator = try await createDelegatedCoordinator(in: fixture, ["prompt": .string("Coordinate")])
            await backend.waitUntilSentPromptCount(1)
            #expect(await fixture.runtime.snapshots().first?.pending == true)

            // Without sub-agents there is nothing to wait for: not even itself.
            let nothing = try await executeBorrowedTool(
                "agent.wait", ["timeoutSeconds": 30], as: coordinator.id, in: fixture
            )
            #expect(nothing == "No active delegated sub-agents.")

            // An idle sub-agent: the wait, under an alias, returns at once and
            // without the running coordinator.
            _ = try await executeBorrowedTool(
                "agent.create",
                ["agents": [["name": "worker", "profileRole": "planner", "complexity": 3]]],
                as: coordinator.id,
                in: fixture
            )
            let worker = try #require(await fixture.runtime.snapshots().first { $0.name == "worker" })
            let idle = try await executeBorrowedTool(
                "agent_join", ["timeoutSeconds": 30], as: coordinator.id, in: fixture
            )
            #expect(idle.hasPrefix("Sub-agents:\n"))
            #expect(idle.contains("- \(worker.id) "))
            #expect(!idle.contains("- \(coordinator.id) "))

            // Naming itself is refused, as agent.close refuses it.
            do {
                _ = try await executeBorrowedTool(
                    "agent.wait", ["id": coordinator.id, "timeoutSeconds": 1], as: coordinator.id, in: fixture
                )
                Issue.record("The delegated coordinator waited for itself")
            } catch DirectSubAgentRuntimeError.invalidArgument(let message) {
                #expect(message == Self.notOwnSubAgentMessage("agent.wait", target: coordinator, coordinator: coordinator))
            }

            // The worker starts a turn, and the root messages the coordinator:
            // the wait returns early because the coordinator's own mailbox holds
            // a message, which it only probes.
            _ = try await executeBorrowedTool(
                "agent.message", ["id": worker.id, "message": "Start"], as: coordinator.id, in: fixture
            )
            await backend.waitUntilSentPromptCount(2)
            _ = try await fixture.runtime.execute(
                rootSessionID: "root",
                toolCall: directToolCall(
                    name: "agent.message",
                    arguments: ["id": coordinator.id, "message": "Status?"]
                ),
                workingDirectory: workingDirectory,
                allowedToolNames: nil
            )
            let early = try await executeBorrowedTool(
                "agent.wait", ["id": worker.id, "timeoutSeconds": 30], as: coordinator.id, in: fixture
            )
            #expect(early.hasPrefix(DirectSubAgentRuntime.liveChatMessagesWaitingNotice + "\n"))
            #expect(early.contains("- \(worker.id) "))
            #expect(!early.contains("- \(coordinator.id) "))
            #expect(await fixture.runtime.sharedChat.hasPendingMessages(roomID: "root", participantID: coordinator.id))
            #expect(!(await fixture.runtime.sharedChat.hasPendingMessages(
                roomID: "root",
                participantID: AgentSharedChat.coordinatorID(for: "root")
            )))

            await fixture.runtime.shutdown()
        }
    }

    // MARK: agent.close and tasks.cancel

    @Test
    func aForwardedCloseTargetsOnlyTheCoordinatorsSubAgentsAndTasksCancelClosesTheAssignedOne() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let backend = CapturingSubAgentRuntimeBackend(blocksPrompts: true)
            let fixture = await makeDelegatedCoordinatorFixture(
                workingDirectory: workingDirectory,
                backend: backend
            )
            // A closed agent the root created before delegating.
            _ = try await fixture.runtime.createAgents(
                arguments: ["name": .string("root-worker"), "profile": .string("Developer")],
                workingDirectory: workingDirectory,
                parentAllowedToolNames: nil,
                rootSessionID: "root"
            )
            let rootWorker = try #require(await fixture.runtime.snapshots().first)
            _ = try await fixture.runtime.closeAgent(arguments: ["id": .string(rootWorker.id)])
            let coordinator = try await createDelegatedCoordinator(in: fixture)
            let coordinatorSessionID = "\(coordinator.id)_session"
            let executor = try await makeDelegatedCoordinatorExecutor(in: fixture)
            _ = try await executor.run("tasks.create", [
                "graphID": "graph",
                "tasks": [
                    ["id": "a", "title": "A", "complexity": 3],
                    ["id": "b", "title": "B", "complexity": 3],
                ],
            ])
            _ = try await executor.run("agent.create", ["agents": [
                ["name": "worker-a", "profileRole": "developer", "taskID": "a", "prompt": "Do A"],
                ["name": "worker-b", "profileRole": "developer", "taskID": "b", "prompt": "Do B"],
            ]])
            await backend.waitUntilSentPromptCount(2)
            let workerA = try #require(await fixture.runtime.snapshots().first { $0.name == "worker-a" })
            let workerB = try #require(await fixture.runtime.snapshots().first { $0.name == "worker-b" })

            // An agent it did not create, itself included, is refused by name.
            for target in [rootWorker, coordinator] {
                do {
                    _ = try await executor.run("agent.close", ["id": target.id])
                    Issue.record("The delegated coordinator closed \(target.name)")
                } catch DirectSubAgentRuntimeError.invalidArgument(let message) {
                    #expect(message == Self.notOwnSubAgentMessage("agent.close", target: target, coordinator: coordinator))
                }
            }
            // Without an identifier, two open sub-agents make the target ambiguous.
            do {
                _ = try await executor.run("agent_stop")
                Issue.record("An ambiguous agent.close closed a sub-agent")
            } catch DirectSubAgentRuntimeError.missingArgument(let argument) {
                #expect(argument == "id")
            }
            #expect(await fixture.runtime.activeDelegatedCoordinator(rootSessionID: "root")?.id == coordinator.id)
            #expect(await fixture.runtime.snapshots().filter { $0.status == .closed }.map(\.id) == [rootWorker.id])

            // Only a task ID: its pending sub-agent assigned to that task.
            let closedA = try await executor.run("agent.close", ["taskID": "a"])
            #expect(closedA.hasPrefix("Closed delegated sub-agent.\n"))
            #expect(closedA.contains("- \(workerA.id) "))
            #expect(await fixture.runtime.snapshots().first { $0.id == workerA.id }?.status == .closed)
            let taskA = try await fixture.orchestrator.task(sessionID: coordinatorSessionID, taskID: "a").task
            #expect(taskA.attempts.last?.status == .cancelled)
            // A task without one: nothing to close, and no error.
            let nothing = try await executor.run("agent.close", ["task_id": "b-missing"])
            #expect(nothing == "No pending or standby sub-agent of yours is assigned to task 'b-missing': nothing to close.")

            // tasks.cancel closes the sub-agent of the cancelled task, which
            // lives in the root runtime, not in the coordinator's own.
            _ = try await executor.run("tasks.cancel", ["id": "b"])
            #expect(await fixture.runtime.snapshots().first { $0.id == workerB.id }?.status == .closed)
            #expect(await fixture.runtime.activeDelegatedCoordinator(rootSessionID: "root")?.id == coordinator.id)

            await executor.shutdown()
            await fixture.runtime.shutdown()
        }
    }

    // MARK: Who is served

    @Test
    func onlyTheActiveDelegatedCoordinatorIsServedCreateWaitAndClose() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedCoordinatorFixture(workingDirectory: workingDirectory)
            let refusedNames = [
                "agent.create", "agent_spawn", "agent.wait", "agent_join", "agent.close", "agent_stop",
            ]
            // An ordinary agent of a root session without a delegated coordinator.
            _ = try await fixture.runtime.createAgents(
                arguments: ["name": .string("worker"), "profile": .string("Developer")],
                workingDirectory: workingDirectory,
                parentAllowedToolNames: nil,
                rootSessionID: "other-root"
            )
            let worker = try #require(await fixture.runtime.snapshots().first)
            for name in refusedNames {
                await expectBorrowedUnknownTool(name, as: worker.id, rootSessionID: "other-root", in: fixture)
            }

            // A sub-agent of the delegated coordinator is ordinary too, and the
            // coordinator is served only for its own root session.
            let coordinator = try await createDelegatedCoordinator(in: fixture)
            _ = try await executeBorrowedTool(
                "agent.create",
                ["agents": [["name": "scout", "profileRole": "planner", "complexity": 3]]],
                as: coordinator.id,
                in: fixture
            )
            let scout = try #require(await fixture.runtime.snapshots().first { $0.name == "scout" })
            for name in refusedNames {
                await expectBorrowedUnknownTool(name, as: scout.id, rootSessionID: "root", in: fixture)
            }
            await expectBorrowedUnknownTool("agent.create", as: coordinator.id, rootSessionID: "other-root", in: fixture)
            #expect(await fixture.runtime.snapshots().count == 3)

            // Once closed, the coordinator is not served any more.
            _ = try await fixture.runtime.closeAgent(arguments: ["id": .string(coordinator.id)])
            for name in ["agent.create", "agent.wait", "agent.close"] {
                await expectBorrowedUnknownTool(name, as: coordinator.id, rootSessionID: "root", in: fixture)
            }

            await fixture.runtime.shutdown()
        }
    }

    @Test
    func theSupervisedRootIsRefusedAgentCreateButKeepsListGetWaitAndClose() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedCoordinatorFixture(workingDirectory: workingDirectory)
            let coordinator = try await createDelegatedCoordinator(in: fixture)
            _ = try await executeBorrowedTool(
                "agent.create",
                ["agents": [["name": "scout", "profileRole": "planner", "complexity": 3]]],
                as: coordinator.id,
                in: fixture
            )
            let scout = try #require(await fixture.runtime.snapshots().first { $0.name == "scout" })
            let contextCount = fixture.recorder.contexts.count
            let reservations = await fixture.orchestrator.tasklessDelegationReservations

            func runAsRoot(_ name: String, _ arguments: [String: Any] = [:]) async throws -> String {
                try await fixture.runtime.execute(
                    rootSessionID: "root",
                    toolCall: directToolCall(name: name, arguments: arguments),
                    workingDirectory: workingDirectory,
                    allowedToolNames: nil
                )
            }

            // Refused before anything else: even arguments that would not parse.
            for arguments: [String: Any] in [
                ["agents": [["name": "worker", "profile": "Developer"]]],
                ["agents": [["name": "second", "profile": "Developer", "coordinator": true]]],
                [:],
            ] {
                await #expect(throws: Self.supervisedRootAgentCreateDenial(coordinator)) {
                    _ = try await runAsRoot("agent.create", arguments)
                }
            }
            #expect(fixture.recorder.contexts.count == contextCount)
            #expect(await fixture.orchestrator.tasklessDelegationReservations == reservations)

            // The whole registry, the coordinator's sub-agents included.
            let list = try await runAsRoot("agent.list")
            #expect(list.contains("- \(coordinator.id) "))
            #expect(list.contains("- \(scout.id) "))
            let get = try await runAsRoot("agent.get", ["id": scout.id])
            #expect(get.contains("- \(scout.id) "))
            #expect(get.contains("parent=\(coordinator.id)"))
            let wait = try await runAsRoot("agent.wait", ["timeoutSeconds": 30])
            #expect(wait.hasPrefix("Sub-agents:\n"))
            #expect(wait.contains("- \(coordinator.id) "))
            #expect(wait.contains("- \(scout.id) "))
            let close = try await runAsRoot("agent.close", ["id": scout.id])
            #expect(close.hasPrefix("Closed delegated sub-agent.\n"))
            #expect(await fixture.runtime.snapshots().first { $0.id == scout.id }?.status == .closed)
            #expect(await fixture.runtime.activeDelegatedCoordinator(rootSessionID: "root")?.id == coordinator.id)

            await fixture.runtime.shutdown()
        }
    }

    // MARK: - Reservations

    @Test(arguments: [ForwardedCreationStop.beforeTheReservation, .afterTheReservation])
    func aDelegatedCoordinatorThatStopsAroundTheReservationLeavesNoReservationUnderAnyKey(
        stop: ForwardedCreationStop
    ) async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let developer = try Self.developerProfile()
            let armed = Mutex(false)
            let fixture = await makeDelegatedCoordinatorFixture(
                workingDirectory: workingDirectory,
                coordinatorBackend: CapturingSubAgentRuntimeBackend(),
                profileCatalogHook: { runtime in
                    guard stop == .beforeTheReservation, armed.withLock({ $0 }) else { return }
                    runtime.assumeIsolated { runtime in
                        guard let coordinator = runtime.activeDelegatedCoordinator(rootSessionID: "root") else {
                            return
                        }
                        runtime.mutateAgent(coordinator.id) { $0.status = .failed }
                    }
                },
                parentProfileID: developer.id,
                parentProfileName: developer.name
            )
            let coordinator = try await createDelegatedCoordinator(
                in: fixture,
                parentAllowedToolNames: Self.restrictedRootGrant,
                delegatingSessionID: "root"
            )
            switch stop {
            case .beforeTheReservation:
                // Its registration has ended: a reservation made through its
                // session would go to that session, not to the root.
                await fixture.orchestrator.unregisterDelegatedSession(
                    executionSessionID: "\(coordinator.id)_session"
                )
                armed.withLock { $0 = true }
            case .afterTheReservation:
                // The reservations went to the root; the coordinator is then
                // closed, which ends its registration before the rollback.
                let runtime = fixture.runtime
                let coordinatorID = coordinator.id
                await runtime.updateResponseLanguageSectionProvider { _ in
                    _ = await runtime.closeAgent(id: coordinatorID)
                    return nil
                }
            }

            await #expect(throws: DirectSubAgentRuntime.inactiveDelegatedCoordinatorDenial(id: coordinator.id)) {
                _ = try await executeBorrowedTool(
                    "agent.create",
                    ["agents": [
                        ["name": "first", "profileRole": "developer", "complexity": 3],
                        ["name": "second", "profileRole": "developer", "complexity": 3],
                    ]],
                    as: coordinator.id,
                    in: fixture
                )
            }

            #expect(await fixture.orchestrator.tasklessDelegationReservations.isEmpty)
            #expect(await fixture.orchestrator.delegatedSessions.isEmpty)
            #expect(await fixture.runtime.snapshots().map(\.id) == [coordinator.id])
            await fixture.runtime.shutdown()
        }
    }

    @Test(arguments: [false, true])
    func aForwardedBatchWhoseCoordinatorStopsAfterItsFirstSubAgentIsRolledBackWhole(
        taskBound: Bool
    ) async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let developer = try Self.developerProfile()
            let subAgentContextCount = Mutex(0)
            let firstSubAgentWasRecorded = Mutex(false)
            let fixture = await makeDelegatedCoordinatorFixture(
                workingDirectory: workingDirectory,
                coordinatorBackend: CapturingSubAgentRuntimeBackend(),
                factoryHook: { runtime, context in
                    guard !context.isDelegatedCoordinator,
                          subAgentContextCount.withLock({ count in
                              count += 1
                              return count
                          }) == 2 else {
                        return
                    }
                    // While the second sub-agent's backend is made, after the
                    // first one was recorded, the coordinator fails.
                    runtime.assumeIsolated { runtime in
                        guard let coordinator = runtime.activeDelegatedCoordinator(rootSessionID: "root") else {
                            return
                        }
                        let recorded = runtime.agents.values.contains { $0.parentAgentID == coordinator.id }
                        firstSubAgentWasRecorded.withLock { $0 = recorded }
                        runtime.mutateAgent(coordinator.id) { $0.status = .failed }
                    }
                },
                parentProfileID: developer.id,
                parentProfileName: developer.name
            )
            let coordinator = try await createDelegatedCoordinator(
                in: fixture,
                parentAllowedToolNames: Self.restrictedRootGrant,
                delegatingSessionID: "root"
            )
            let coordinatorSessionID = "\(coordinator.id)_session"
            var items: [[String: Any]] = [
                ["name": "first", "profileRole": "developer", "complexity": 3],
                ["name": "second", "profileRole": "developer", "complexity": 3],
            ]
            if taskBound {
                _ = try await fixture.orchestrator.createTasks(
                    sessionID: coordinatorSessionID,
                    graphID: "graph",
                    tasks: [
                        TaskDefinition(id: "a", title: "A", complexity: 3),
                        TaskDefinition(id: "b", title: "B", complexity: 3),
                    ]
                )
                items = [
                    ["name": "first", "profileRole": "developer", "taskID": "a"],
                    ["name": "second", "profileRole": "developer", "taskID": "b"],
                ]
            }
            let reservations = await fixture.orchestrator.tasklessDelegationReservations
            let registrations = await fixture.orchestrator.delegatedSessions.keys.sorted()

            await #expect(throws: DirectSubAgentRuntime.inactiveDelegatedCoordinatorDenial(id: coordinator.id)) {
                _ = try await executeBorrowedTool("agent.create", ["agents": items], as: coordinator.id, in: fixture)
            }

            // Both sub-agents' backends and sessions existed and the first
            // one was recorded: the rollback shut both backends down and left
            // no record, registration, scope, reservation, chat participant,
            // or active attempt.
            #expect(firstSubAgentWasRecorded.withLock { $0 })
            let subAgentIDs = fixture.recorder.contexts
                .filter { !$0.isDelegatedCoordinator }
                .compactMap(\.sharedChatSenderID)
            #expect(subAgentIDs.count == 2)
            #expect(await fixture.backend.createdSessions().count == 2)
            #expect(await fixture.backend.shutdownCount() == 2)
            #expect(await fixture.runtime.snapshots().map(\.id) == [coordinator.id])
            #expect(await fixture.orchestrator.tasklessDelegationReservations == reservations)
            #expect(await fixture.orchestrator.delegatedSessions.keys.sorted() == registrations)
            let participants = await fixture.runtime.sharedChatParticipants(rootSessionID: "root")
            for subAgentID in subAgentIDs {
                #expect(await fixture.runtime.agents[subAgentID] == nil)
                #expect(await fixture.orchestrator.executionScope(for: "\(subAgentID)_session") == nil)
                #expect(!participants.contains { $0.id == subAgentID })
            }
            if taskBound {
                for taskID in ["a", "b"] {
                    let task = try await fixture.orchestrator.task(sessionID: coordinatorSessionID, taskID: taskID).task
                    #expect(task.attempts.count == 1)
                    #expect(task.attempts.last?.status == .interrupted)
                    #expect(task.activeAttempt?.status.isActive != true)
                }
            }

            await fixture.runtime.shutdown()
        }
    }

    // MARK: - Feature exposures

    @Test(arguments: [true, false])
    func theSubAgentsOfADelegatedCoordinatorUseTheSessionWhoseFeatureExposuresItReads(
        inherits: Bool
    ) async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let features = try DirectToolExecutorFeatureExposureTests.FeatureFixture()
            defer { features.remove() }
            let developer = try Self.developerProfile()
            let fixture = await makeDelegatedCoordinatorFixture(
                workingDirectory: workingDirectory,
                parentProfileID: developer.id,
                parentProfileName: developer.name
            )
            // With the root's profile under the root's restricted grant, the
            // delegated coordinator reads the root's exposures; with an
            // unrestricted root grant, its own.
            let coordinator = try await createDelegatedCoordinator(
                in: fixture,
                parentAllowedToolNames: inherits ? Self.restrictedRootGrant : nil,
                delegatingSessionID: "root"
            )
            let coordinatorSessionID = "\(coordinator.id)_session"
            let exposureSessionID = inherits ? "root" : coordinatorSessionID
            let coordinatorContext = try #require(fixture.recorder.contexts.first { $0.isDelegatedCoordinator })
            #expect(coordinatorContext.delegatingSessionID == "root")
            #expect(coordinatorContext.inheritsFeatureExposures == inherits)
            #expect(
                await fixture.runtime.activeDelegatedCoordinator(rootSessionID: "root")?.featureExposureSessionID
                    == exposureSessionID
            )
            let executor = try await makeDelegatedCoordinatorExecutor(
                in: fixture,
                swiftFeatureRuntime: features.runtime,
                toolExecutionContext: subAgentToolExecutionContext(coordinatorContext)
            )
            #expect(await executor.executor.featureExposureSessionID(for: coordinatorSessionID) == exposureSessionID)

            // Its Builder and, under its restricted grant, a sub-agent with
            // its own profile.
            var items: [[String: Any]] = [["name": "builder", "profileRole": "builder", "complexity": 3]]
            if inherits {
                items.append(["name": "peer", "profileRole": "developer", "complexity": 3])
            }
            _ = try await executor.run("agent.create", ["agents": items])
            let builderContext = try #require(fixture.recorder.contexts.first { $0.requestedName == "builder" })
            #expect(builderContext.delegatingSessionID == exposureSessionID)
            #expect(!builderContext.inheritsFeatureExposures)

            // The Builder exposes the feature it builds to that session.
            let builderExecutor = DirectToolExecutor(
                swiftFeatureRuntime: features.runtime,
                toolExecutionContext: subAgentToolExecutionContext(builderContext),
                subAgentContextualBackendFactory: { _ in throw DirectSubAgentBackendFactoryError.unavailable }
            )
            let builderExposureSessionID = try #require(await builderExecutor.featureExposureDelegatingSessionID)
            #expect(builderExposureSessionID == exposureSessionID)
            await features.runtime.exposeForTesting(
                DirectToolExecutorFeatureExposureTests.FeatureFixture.featureID,
                sessionID: builderExposureSessionID
            )

            // The delegated coordinator lists the feature, and its next
            // `agent.*` result announces it once.
            #expect(await DirectToolExecutorFeatureExposureTests.toolNames(
                executor.executor,
                executor.allowedToolNames,
                sessionID: coordinatorSessionID
            ).contains("built.run"))
            let announcementPrefix = DirectToolExecutorFeatureExposureTests.announcementPrefix
            let first = try await executor.run("agent.list")
            let second = try await executor.run("agent.list")
            #expect(first.components(separatedBy: announcementPrefix).count == 2)
            #expect(!second.contains(announcementPrefix))

            if inherits {
                // A sub-agent with its profile under its restricted grant
                // inherits from the same session, and lists the feature too.
                let peerContext = try #require(fixture.recorder.contexts.first { $0.requestedName == "peer" })
                #expect(peerContext.delegatingSessionID == "root")
                #expect(peerContext.inheritsFeatureExposures)
                let peer = try #require(await fixture.runtime.snapshots().first { $0.name == "peer" })
                let peerSessionID = "\(peer.id)_session"
                #expect(await fixture.runtime.agents[peer.id]?.featureExposureSessionID == "root")
                let peerExecutor = DirectToolExecutor(
                    swiftFeatureRuntime: features.runtime,
                    toolExecutionContext: subAgentToolExecutionContext(peerContext),
                    subAgentContextualBackendFactory: { _ in throw DirectSubAgentBackendFactoryError.unavailable }
                )
                #expect(await peerExecutor.featureExposureSessionID(for: peerSessionID) == "root")
                let peerGrant = await fixture.runtime.agents[peer.id]?.allowedToolNames
                #expect(await DirectToolExecutorFeatureExposureTests.toolNames(
                    peerExecutor,
                    peerGrant,
                    sessionID: peerSessionID
                ).contains("built.run"))
                await peerExecutor.shutdown()
            } else {
                // The exposure belongs to the delegated coordinator's session:
                // the root does not see it.
                let rootExecutor = DirectToolExecutor(
                    swiftFeatureRuntime: features.runtime,
                    subAgentContextualBackendFactory: { _ in throw DirectSubAgentBackendFactoryError.unavailable }
                )
                #expect(!(await DirectToolExecutorFeatureExposureTests.toolNames(
                    rootExecutor,
                    Self.restrictedRootGrant,
                    sessionID: "root"
                )).contains("built.run"))
                await rootExecutor.shutdown()
            }

            await builderExecutor.shutdown()
            await executor.shutdown()
            await fixture.runtime.shutdown()
        }
    }

    // MARK: - Working directory

    @Test
    func theDelegatedCoordinatorOfAnOrganizerDelegatesOnlyInsideItsKnownProject() async throws {
        try await KnownProjectsTestEnvironment.run { environment in
            let launch = try environment.folder("launch")
            let alpha = try environment.folder("projects/alpha")
            let beta = try environment.folder("projects/beta")
            for folder in [alpha, beta] {
                try KnownProjectRegistry.register(workingDirectory: folder, role: .developer)
            }
            let fixture = await makeDelegatedCoordinatorFixture(
                workingDirectory: launch,
                parentProfileRole: .organizer
            )

            // The organizer creates it in a known project, by name.
            let coordinator = try await createDelegatedCoordinator(
                in: fixture,
                ["workingDirectory": .string("alpha")]
            )
            let coordinatorDirectory = try #require(
                await fixture.runtime.activeDelegatedCoordinator(rootSessionID: "root")?.workingDirectory
            )
            #expect(coordinatorDirectory.standardizedFileURL.path == alpha.standardizedFileURL.path)

            // Another known project, by name or by path, is outside its
            // directory: the rule of known projects is the organizer's only.
            for otherProject in ["beta", beta.standardizedFileURL.path] {
                let refusal = await forwardedCreationRefusal(
                    ["agents": [[
                        "name": "worker", "profileRole": "developer", "complexity": 3,
                        "workingDirectory": otherProject,
                    ]]],
                    as: coordinator.id,
                    in: fixture
                )
                #expect(refusal?.hasPrefix(
                    "agent.create workingDirectory must be an existing directory inside "
                        + coordinatorDirectory.standardizedFileURL.path
                ) == true)
            }
            #expect(await fixture.runtime.snapshots().map(\.id) == [coordinator.id])

            // An item without a directory, whatever its role, works in the
            // coordinator's.
            _ = try await executeBorrowedTool(
                "agent.create",
                ["agents": [["name": "worker", "profileRole": "developer", "complexity": 3]]],
                as: coordinator.id,
                in: fixture
            )
            let worker = try #require(await fixture.runtime.snapshots().first { $0.name == "worker" })
            #expect(worker.parentAgentID == coordinator.id)
            let session = try #require(
                await fixture.backend.createdSessions().first { $0.id == "\(worker.id)_session" }
            )
            #expect(
                URL(fileURLWithPath: session.cwd).standardizedFileURL.path
                    == alpha.standardizedFileURL.path
            )

            await fixture.runtime.shutdown()
        }
    }

    @Test
    func aSymbolicLinkInsideTheDelegatedCoordinatorsDirectoryThatLeadsOutsideIsRefused() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let teamDirectory = workingDirectory.appendingPathComponent("team", isDirectory: true)
            let outsideDirectory = workingDirectory.appendingPathComponent("outside", isDirectory: true)
            for directory in [teamDirectory, outsideDirectory] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            let link = teamDirectory.appendingPathComponent("escape", isDirectory: true)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outsideDirectory)
            let fixture = await makeDelegatedCoordinatorFixture(workingDirectory: workingDirectory)
            let coordinator = try await createDelegatedCoordinator(
                in: fixture,
                ["workingDirectory": .string("team")]
            )
            let coordinatorDirectory = try #require(
                await fixture.runtime.activeDelegatedCoordinator(rootSessionID: "root")?.workingDirectory
            )
            let reservations = await fixture.orchestrator.tasklessDelegationReservations
            let registrations = await fixture.orchestrator.delegatedSessions.keys.sorted()

            // By its name, a path through it, or its absolute path.
            for value in ["escape", "escape/.", link.path] {
                let refusal = await forwardedCreationRefusal(
                    ["agents": [[
                        "name": "worker", "profileRole": "developer", "complexity": 3,
                        "workingDirectory": value,
                    ]]],
                    as: coordinator.id,
                    in: fixture
                )
                #expect(refusal?.hasPrefix(
                    "agent.create workingDirectory must be an existing directory inside "
                        + coordinatorDirectory.standardizedFileURL.path
                ) == true)
            }

            // Refused before any reservation or backend.
            #expect(fixture.recorder.contexts.count == 1)
            #expect(await fixture.runtime.snapshots().map(\.id) == [coordinator.id])
            #expect(await fixture.orchestrator.tasklessDelegationReservations == reservations)
            #expect(await fixture.orchestrator.delegatedSessions.keys.sorted() == registrations)
            await fixture.runtime.shutdown()
        }
    }
}

// MARK: - Helpers

/// The `invalidArgument` message an `agent.create` with `arguments` forwarded
/// by the agent `senderID` fails with, recording an issue when it succeeds or
/// fails otherwise.
private func forwardedCreationRefusal(
    _ arguments: [String: Any],
    as senderID: String,
    in fixture: DelegatedCoordinatorFixture,
    sourceLocation: SourceLocation = #_sourceLocation
) async -> String? {
    do {
        _ = try await executeBorrowedTool("agent.create", arguments, as: senderID, in: fixture)
        Issue.record("The forwarded agent.create was accepted", sourceLocation: sourceLocation)
    } catch DirectSubAgentRuntimeError.invalidArgument(let message) {
        return message
    } catch {
        Issue.record(
            "The forwarded agent.create failed with \(error) instead of invalidArgument",
            sourceLocation: sourceLocation
        )
    }
    return nil
}

/// Records an issue unless running `name` through the borrowed surface as the
/// agent `senderID` of `rootSessionID` throws `unknownTool` for that name.
private func expectBorrowedUnknownTool(
    _ name: String,
    as senderID: String,
    rootSessionID: String,
    in fixture: DelegatedCoordinatorFixture,
    sourceLocation: SourceLocation = #_sourceLocation
) async {
    do {
        _ = try await executeBorrowedTool(
            name,
            ["agents": [["name": "nested", "profileRole": "planner", "complexity": 3]]],
            as: senderID,
            in: fixture,
            rootSessionID: rootSessionID
        )
        Issue.record("\(name) was served to \(senderID)", sourceLocation: sourceLocation)
    } catch DirectSubAgentRuntimeError.unknownTool(let toolName) {
        #expect(toolName == name, sourceLocation: sourceLocation)
    } catch {
        Issue.record(
            "\(name) failed with \(error) instead of unknownTool",
            sourceLocation: sourceLocation
        )
    }
}
