//
//  DirectSubAgentRuntimeTests+DelegatedCoordinatorEnd.swift
//  ZenCODE
//
//  The end of the delegated coordinator's role: however it stops (closed by
//  the root, failed, cancelled, interrupted with its root session, or shut
//  down with the runtime), its sub-agents are closed before its backend shuts
//  down, and only then is its session unregistered, so the root coordinates its
//  task graph and creates sub-agents again. An idle coordinator keeps its
//  role, a failed one cannot be reactivated, a new coordinator may follow a
//  closed one, and ending the coordination is idempotent.
//
//  Then the same end with its sub-agents at work: one running a turn, one
//  holding a queued prompt, one in standby after its completed attempt. Each
//  backend shuts down once, the coordinator's last, while its session is still
//  registered, leaving no registration, reservation, or scope behind.
//
//  The end happens once even when exits race: a coordinator stuck in a
//  forwarded `agent.wait` closed by the root, and a failure and an
//  `agent.close` in either order (the close that arrives second waits for the
//  end and reports it).
//
//  Then the forwarded `agent.close`: without arguments it closes the only open
//  sub-agent, and by task ID it reports to the coordinator a task attempt that
//  cannot be cancelled.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

extension DirectSubAgentRuntimeTests {
    // MARK: - End of the role

    /// How the delegated coordinator of an end-of-role scenario stops.
    enum DelegatedCoordinationExit: String, CaseIterable, Sendable {
        /// The root closes it with `agent.close`.
        case close
        /// Its backend fails its prompt.
        case failure
        /// Its work loop is cancelled while its prompt runs.
        case cancellation
        /// Its root session is interrupted.
        case interruption
        /// The runtime shuts down.
        case shutdown

        /// Whether the agents the root created itself stay open: only the
        /// end of the root session or of the runtime closes them too.
        var keepsRootAgents: Bool {
            switch self {
            case .close, .failure, .cancellation: true
            case .interruption, .shutdown: false
            }
        }

        /// How the attempt of the coordinator's sub-agent bound to a task
        /// ends: cancelled with it, or interrupted with the root session.
        var subAgentAttemptStatus: TaskAttemptStatus {
            keepsRootAgents ? .cancelled : .interrupted
        }
    }

    @Test(arguments: DelegatedCoordinationExit.allCases)
    func theEndOfTheRoleClosesTheCoordinatorsSubAgentsAndReturnsCoordinationToTheRoot(
        exit: DelegatedCoordinationExit
    ) async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let coordinatorShutdowns = DelegatedCoordinatorRegistrationObserver()
            let subAgentShutdowns = DelegatedCoordinatorRegistrationObserver()
            let coordinatorBackend = CapturingSubAgentRuntimeBackend(
                blocksPrompts: exit == .cancellation,
                failsPrompts: exit == .failure,
                onShutdown: { await coordinatorShutdowns.record() }
            )
            let fixture = await makeDelegatedCoordinatorFixture(
                workingDirectory: workingDirectory,
                backend: CapturingSubAgentRuntimeBackend(onShutdown: { await subAgentShutdowns.record() }),
                coordinatorBackend: coordinatorBackend
            )
            await coordinatorShutdowns.watch(fixture.orchestrator)
            await subAgentShutdowns.watch(fixture.orchestrator)
            let scenario = try await makeDelegatedCoordinationScenario(in: fixture)
            let coordinatorID = scenario.coordinator.id
            let coordinatorSessionID = scenario.coordinatorSessionID

            var closeOutput: String?
            switch exit {
            case .close:
                closeOutput = try await fixture.runtime.execute(
                    rootSessionID: "root",
                    toolCall: directToolCall(name: "agent.close", arguments: ["id": coordinatorID]),
                    workingDirectory: workingDirectory,
                    allowedToolNames: nil
                )
            case .failure:
                let loop = try #require(
                    try await fixture.runtime.queuePromptCapturingWorkLoop("Coordinate", for: coordinatorID)
                )
                await loop.value
            case .cancellation:
                try await fixture.runtime.queuePrompt("Coordinate", for: coordinatorID)
                await coordinatorBackend.waitUntilSentPromptCount(1)
                let loop = try #require(await fixture.runtime.agents[coordinatorID]?.runTask)
                loop.cancel()
                await loop.value
            case .interruption:
                await fixture.runtime.interruptAgents(rootSessionID: "root")
            case .shutdown:
                await fixture.runtime.shutdown()
            }

            // Every backend shut down while the coordinator's session was
            // still registered: its sub-agents' (and, with the root session or
            // the runtime, the root's agent's), then its own.
            #expect(await coordinatorShutdowns.observations == [coordinatorSessionID])
            #expect(
                await subAgentShutdowns.observations
                    == Array(repeating: Optional(coordinatorSessionID), count: exit.keepsRootAgents ? 2 : 3)
            )

            // The coordinator stopped and closed its sub-agents; the agent the
            // root created before delegating is left alone.
            let statuses = Dictionary(
                uniqueKeysWithValues: await fixture.runtime.snapshots().map { ($0.id, $0.status) }
            )
            if exit == .shutdown {
                #expect(statuses.isEmpty)
            } else {
                let coordinatorStatus: DirectSubAgentRuntime.Status = exit == .failure ? .failed : .closed
                let rootWorkerStatus: DirectSubAgentRuntime.Status = exit.keepsRootAgents ? .idle : .closed
                #expect(statuses[coordinatorID] == coordinatorStatus)
                #expect(statuses[scenario.scout.id] == .closed)
                #expect(statuses[scenario.worker.id] == .closed)
                #expect(statuses[scenario.rootWorker.id] == rootWorkerStatus)
            }
            #expect(await fixture.runtime.activeDelegatedCoordinator(rootSessionID: "root") == nil)
            #expect(await fixture.orchestrator.delegatedCoordinatorSessionID(forRootSessionID: "root") == nil)
            let rootWorkerSessionID = "\(scenario.rootWorker.id)_session"
            #expect(
                await fixture.orchestrator.delegatedSessions.keys.sorted()
                    == (exit.keepsRootAgents ? [rootWorkerSessionID] : [])
            )
            #expect(await fixture.orchestrator.tasklessDelegationReservations.isEmpty)
            #expect(await fixture.orchestrator.executionScope(for: "\(scenario.worker.id)_session") == nil)

            // The task graph stays with the root session, with the attempt of
            // the closed sub-agent ended.
            #expect(try await fixture.orchestrator.graphSnapshots(sessionID: "root").map(\.id) == ["graph"])
            let task = try await fixture.orchestrator.task(sessionID: "root", taskID: "a").task
            #expect(task.attempts.count == 1)
            #expect(task.attempts.last?.status == exit.subAgentAttemptStatus)
            #expect(task.activeAttempt?.status.isActive != true)

            if let closeOutput {
                #expect(closeOutput.hasPrefix("Closed delegated sub-agent.\nSub-agents:\n- \(coordinatorID) "))
                #expect(closeOutput.contains(
                    "\nDelegated coordination ended: the root session coordinates its task graph again."
                ))
                #expect(closeOutput.contains("\nAlso closed the 2 sub-agent(s) it created.\nSub-agents:\n"))
                #expect(closeOutput.contains("- \(scenario.scout.id) name=scout status=closed"))
                #expect(closeOutput.contains("- \(scenario.worker.id) name=worker status=closed"))
                #expect(!closeOutput.contains("- \(scenario.rootWorker.id) "))
            }

            try await expectRootCoordinatesItsTaskGraphAgain(in: fixture)

            await fixture.runtime.shutdown()
        }
    }

    @Test
    func aFailedDelegatedCoordinatorCannotBeReactivatedByAMessage() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let coordinatorBackend = CapturingSubAgentRuntimeBackend(failsPrompts: true)
            let fixture = await makeDelegatedCoordinatorFixture(
                workingDirectory: workingDirectory,
                coordinatorBackend: coordinatorBackend
            )
            let coordinator = try await createDelegatedCoordinator(in: fixture)
            let loop = try #require(
                try await fixture.runtime.queuePromptCapturingWorkLoop("Coordinate", for: coordinator.id)
            )
            await loop.value

            // The failure is terminal: backend shut down, chat left, role ended.
            let failed = try #require(await fixture.runtime.agents[coordinator.id])
            #expect(failed.status == .failed)
            #expect(await coordinatorBackend.sentPromptCount() == 1)
            #expect(await coordinatorBackend.shutdownCount() == 1)
            #expect(!(await fixture.runtime.sharedChatParticipants(rootSessionID: "root")).contains {
                $0.id == coordinator.id
            })
            #expect(await fixture.orchestrator.delegatedCoordinatorSessionID(forRootSessionID: "root") == nil)

            // The root's message is refused before anything is delivered, and
            // so is a prompt queued as the live-chat drain would queue it.
            let denial = DirectSubAgentRuntime.endedDelegatedCoordinatorDenial(failed)
            await #expect(throws: denial) {
                _ = try await fixture.runtime.execute(
                    rootSessionID: "root",
                    toolCall: directToolCall(
                        name: "agent.message",
                        arguments: ["id": coordinator.id, "message": "Try again"]
                    ),
                    workingDirectory: workingDirectory,
                    allowedToolNames: nil
                )
            }
            await #expect(throws: denial) {
                try await fixture.runtime.queuePrompt("Try again", for: coordinator.id)
            }

            let current = try #require(await fixture.runtime.agents[coordinator.id])
            #expect(current.status == .failed)
            #expect(current.runTask == nil)
            #expect(current.pendingPrompts.isEmpty)
            #expect(await coordinatorBackend.sentPromptCount() == 1)
            #expect(await coordinatorBackend.shutdownCount() == 1)

            await fixture.runtime.shutdown()
        }
    }

    @Test
    func anIdleDelegatedCoordinatorKeepsItsRoleAndALiveMessageWakesIt() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedCoordinatorFixture(workingDirectory: workingDirectory)
            let coordinator = try await createDelegatedCoordinator(in: fixture, ["prompt": .string("Coordinate")])
            await fixture.runtime.waitForDirectSubAgentTestWorkLoops()
            #expect(await fixture.backend.sentPromptCount() == 1)
            try await expectDelegatedCoordinatorKeepsItsRole(coordinator, in: fixture)

            let delivery = try await fixture.runtime.execute(
                rootSessionID: "root",
                toolCall: directToolCall(
                    name: "agent.message",
                    arguments: ["id": coordinator.id, "message": "Status?"]
                ),
                workingDirectory: workingDirectory,
                allowedToolNames: nil
            )
            #expect(delivery.hasPrefix("Delivered live message to "))
            await fixture.backend.waitUntilSentPromptCount(2)
            await fixture.runtime.waitForDirectSubAgentTestWorkLoops(agentID: coordinator.id)
            try await expectDelegatedCoordinatorKeepsItsRole(coordinator, in: fixture)
            #expect(await fixture.backend.shutdownCount() == 0)

            await fixture.runtime.shutdown()
        }
    }

    @Test(arguments: [false, true])
    func aNewDelegatedCoordinatorMayFollowAClosedOne(afterACompletedGraph: Bool) async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedCoordinatorFixture(workingDirectory: workingDirectory)
            let first = try await createDelegatedCoordinator(in: fixture, name: "first")
            if afterACompletedGraph {
                // Its sub-agent completes the only task of its graph.
                _ = try await fixture.orchestrator.createTasks(
                    sessionID: "\(first.id)_session",
                    graphID: "graph",
                    tasks: [TaskDefinition(id: "a", title: "A", complexity: 3)]
                )
                _ = try await executeBorrowedTool(
                    "agent.create",
                    ["agents": [["name": "worker", "profileRole": "developer", "taskID": "a", "prompt": "Do A"]]],
                    as: first.id,
                    in: fixture
                )
                await fixture.runtime.waitForDirectSubAgentTestWorkLoops()
                let graph = try await fixture.orchestrator.graphSnapshots(sessionID: "root").first
                #expect(graph?.id == "graph")
                #expect(graph?.state == .completed)
            } else {
                // Its open sub-agent without a task holds a reservation.
                _ = try await executeBorrowedTool(
                    "agent.create",
                    ["agents": [["name": "scout", "profileRole": "planner", "complexity": 3]]],
                    as: first.id,
                    in: fixture
                )
                #expect(await fixture.orchestrator.tasklessDelegationReservations["root"]?.count == 2)
            }

            _ = try await fixture.runtime.closeAgent(arguments: ["id": .string(first.id)])
            #expect(await fixture.runtime.snapshots().allSatisfy { $0.status == .closed })
            #expect(await fixture.orchestrator.delegatedSessions.isEmpty)
            #expect(await fixture.orchestrator.tasklessDelegationReservations.isEmpty)

            _ = try await createDelegatedCoordinator(in: fixture, name: "second")
            let second = try #require(await fixture.runtime.activeDelegatedCoordinator(rootSessionID: "root"))
            #expect(second.name == "second")
            #expect(second.id != first.id)
            #expect(
                await fixture.orchestrator.delegatedCoordinatorSessionID(forRootSessionID: "root")
                    == "\(second.id)_session"
            )
            let secondReservation = try #require(second.tasklessDelegationReservationID)
            #expect(await fixture.orchestrator.tasklessDelegationReservations["root"] == [secondReservation])

            await fixture.runtime.shutdown()
        }
    }

    @Test
    func endingTheDelegatedCoordinationIsIdempotentAndWaitsForTheCoordinatorToStop() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedCoordinatorFixture(workingDirectory: workingDirectory)
            let scenario = try await makeDelegatedCoordinationScenario(in: fixture)
            let active = try #require(await fixture.runtime.agents[scenario.coordinator.id])

            // While it is the active coordinator, nothing happens.
            #expect(await fixture.runtime.endDelegatedCoordination(of: active).isEmpty)
            #expect(
                await fixture.orchestrator.delegatedCoordinatorSessionID(forRootSessionID: "root")
                    == scenario.coordinatorSessionID
            )
            #expect(await fixture.runtime.snapshots().allSatisfy { $0.status != .closed })
            #expect(await fixture.backend.shutdownCount() == 0)

            _ = try await fixture.runtime.closeAgent(arguments: ["id": .string(active.id)])
            let closed = try #require(await fixture.runtime.agents[active.id])
            let shutdowns = await fixture.backend.shutdownCount()
            let statuses = await fixture.runtime.snapshots().map { "\($0.id)=\($0.status.rawValue)" }
            let registrations = await fixture.orchestrator.delegatedSessions.keys.sorted()
            let attempts = try await fixture.orchestrator.task(sessionID: "root", taskID: "a").task.attempts
                .map(\.status)
            #expect(shutdowns == 3)
            #expect(registrations == ["\(scenario.rootWorker.id)_session"])

            // Again, with the closed record and with the one taken while it was active.
            for record in [closed, active] {
                #expect(await fixture.runtime.endDelegatedCoordination(of: record).isEmpty)
            }
            #expect(await fixture.backend.shutdownCount() == shutdowns)
            #expect(await fixture.runtime.snapshots().map { "\($0.id)=\($0.status.rawValue)" } == statuses)
            #expect(await fixture.orchestrator.delegatedSessions.keys.sorted() == registrations)
            #expect(
                try await fixture.orchestrator.task(sessionID: "root", taskID: "a").task.attempts.map(\.status)
                    == attempts
            )

            // Nor does it touch the next coordinator of the root, once the
            // root archived the graph it took back.
            _ = try await fixture.orchestrator.archiveGraph(id: "graph", sessionID: "root")
            _ = try await createDelegatedCoordinator(in: fixture, name: "second")
            let second = try #require(await fixture.runtime.activeDelegatedCoordinator(rootSessionID: "root"))
            #expect(await fixture.runtime.endDelegatedCoordination(of: closed).isEmpty)
            #expect(
                await fixture.orchestrator.delegatedCoordinatorSessionID(forRootSessionID: "root")
                    == "\(second.id)_session"
            )
            #expect(await fixture.runtime.activeDelegatedCoordinator(rootSessionID: "root")?.id == second.id)

            await fixture.runtime.shutdown()
        }
    }

    // MARK: - Sub-agents at work

    @Test(arguments: DelegatedCoordinationExit.allCases)
    func theEndOfTheRoleClosesWorkingQueuedAndStandbySubAgentsBeforeTheCoordinatorShutsDown(
        exit: DelegatedCoordinationExit
    ) async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let log = DelegatedEndShutdownLog()
            let coordinatorBackend = CapturingSubAgentRuntimeBackend(
                blocksPrompts: exit == .cancellation,
                failsPrompts: exit == .failure,
                onShutdown: { await log.record("coordinator") }
            )
            let subAgentBackends = Dictionary(uniqueKeysWithValues: ["waiter", "resident", "runner"].map { name in
                (name, CapturingSubAgentRuntimeBackend(
                    blocksPrompts: name == "runner",
                    onShutdown: { await log.record(name) }
                ))
            })
            let fixture = await makeDelegatedCoordinatorFixture(
                workingDirectory: workingDirectory,
                coordinatorBackend: coordinatorBackend,
                subAgentBackends: subAgentBackends
            )
            let coordinator = try await createDelegatedCoordinator(in: fixture)
            await log.watch(fixture.orchestrator, coordinatorSessionID: "\(coordinator.id)_session")
            let runnerBackend = try #require(subAgentBackends["runner"])
            let scene = try await makeSubAgentsAtWork(of: coordinator, in: fixture, runnerBackend: runnerBackend)

            var closeOutput: String?
            switch exit {
            case .close:
                closeOutput = try await fixture.runtime.execute(
                    rootSessionID: "root",
                    toolCall: directToolCall(name: "agent.close", arguments: ["id": coordinator.id]),
                    workingDirectory: workingDirectory,
                    allowedToolNames: nil
                )
            case .failure:
                let loop = try #require(
                    try await fixture.runtime.queuePromptCapturingWorkLoop("Coordinate", for: coordinator.id)
                )
                await loop.value
            case .cancellation:
                let loop = try #require(
                    try await fixture.runtime.queuePromptCapturingWorkLoop("Coordinate", for: coordinator.id)
                )
                await coordinatorBackend.waitUntilSentPromptCount(1)
                loop.cancel()
                await loop.value
            case .interruption:
                await fixture.runtime.interruptAgents(rootSessionID: "root")
            case .shutdown:
                await fixture.runtime.shutdown()
            }
            // The runner's turn was cancelled with it: its work loop ends
            // without tearing it down a second time.
            await scene.runnerLoop.value

            // Each backend shut down once, the coordinator's last, all while
            // the coordinator's session was still registered.
            let shutdowns = await log.shutdowns
            #expect(shutdowns.count == 4)
            #expect(shutdowns.last?.label == "coordinator")
            #expect(Set(shutdowns.dropLast().map(\.label)) == ["waiter", "resident", "runner"])
            #expect(shutdowns.allSatisfy { $0.coordinatorSessionRegistered })
            #expect(await coordinatorBackend.shutdownCount() == 1)
            for backend in subAgentBackends.values {
                #expect(await backend.shutdownCount() == 1)
            }

            // Nothing is left registered, reserved, or in progress.
            #expect(await fixture.runtime.activeDelegatedCoordinator(rootSessionID: "root") == nil)
            #expect(await fixture.orchestrator.delegatedCoordinatorSessionID(forRootSessionID: "root") == nil)
            #expect(await fixture.orchestrator.delegatedSessions.isEmpty)
            #expect(await fixture.orchestrator.tasklessDelegationReservations.isEmpty)
            for agent in scene.subAgents {
                #expect(await fixture.orchestrator.executionScope(for: "\(agent.id)_session") == nil)
            }
            #expect(await fixture.runtime.endingDelegatedCoordinatorIDs.isEmpty)

            if exit != .shutdown {
                let records = await fixture.runtime.agents
                #expect(records[coordinator.id]?.status == (exit == .failure ? .failed : .closed))
                for agent in scene.subAgents {
                    #expect(records[agent.id]?.status == .closed)
                    #expect(records[agent.id]?.pendingPrompts.isEmpty == true)
                    #expect(records[agent.id]?.runTask == nil)
                }
            }

            // The standby attempt stays completed; the active ones ended with
            // the coordinator.
            let tasks = try #require(
                try await fixture.orchestrator.graphSnapshot(sessionID: "root", graphID: "graph")
            ).tasks
            let lastAttemptStatus = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0.attempts.last?.status) })
            #expect(lastAttemptStatus["a"] == .completed)
            #expect(lastAttemptStatus["b"] == exit.subAgentAttemptStatus)
            #expect(lastAttemptStatus["c"] == exit.subAgentAttemptStatus)
            #expect(tasks.allSatisfy { $0.activeAttempt?.status.isActive != true })

            if let closeOutput {
                #expect(closeOutput.contains("\nAlso closed the 3 sub-agent(s) it created.\nSub-agents:\n"))
                for agent in scene.subAgents {
                    #expect(closeOutput.contains("- \(agent.id) name=\(agent.name) status=closed"))
                }
            }

            if exit != .shutdown {
                await fixture.runtime.shutdown()
            }
        }
    }

    // MARK: - A single end

    @Test
    func aCoordinatorInAForwardedWaitIsClosedByTheRootWithASingleEnd() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let wait = directToolCall(name: "agent.wait", arguments: ["timeoutSeconds": 60])
            let coordinatorBackend = CapturingSubAgentRuntimeBackend(
                blocksPrompts: true,
                borrowedToolCallOnPrompt: AgentBorrowedToolCall(
                    id: wait.id,
                    name: wait.name,
                    argumentsJSON: wait.argumentsJSON
                )
            )
            let runnerBackend = CapturingSubAgentRuntimeBackend(blocksPrompts: true)
            let fixture = await makeDelegatedCoordinatorFixture(
                workingDirectory: workingDirectory,
                coordinatorBackend: coordinatorBackend,
                subAgentBackends: ["runner": runnerBackend]
            )
            let coordinator = try await createDelegatedCoordinator(in: fixture)
            _ = try await executeBorrowedTool(
                "agent.create",
                ["agents": [["name": "runner", "profileRole": "planner", "complexity": 3, "prompt": "Investigate"]]],
                as: coordinator.id,
                in: fixture
            )
            await runnerBackend.waitUntilSentPromptCount(1)
            let runner = try #require(await fixture.runtime.snapshots().first { $0.name == "runner" })
            let runnerLoop = try #require(await fixture.runtime.agents[runner.id]?.runTask)

            // The coordinator's turn forwards agent.wait for its running
            // sub-agent and stays suspended in it.
            let coordinatorLoop = try #require(
                try await fixture.runtime.queuePromptCapturingWorkLoop("Coordinate", for: coordinator.id)
            )
            await coordinatorBackend.waitUntilSentPromptCount(1)
            await fixture.runtime.waitUntilSuspendedWakeWaiters()

            let closeOutput = try await fixture.runtime.execute(
                rootSessionID: "root",
                toolCall: directToolCall(name: "agent.close", arguments: ["id": coordinator.id]),
                workingDirectory: workingDirectory,
                allowedToolNames: nil
            )
            await coordinatorLoop.value
            await runnerLoop.value

            // The forwarded wait returned, without waiting for its timeout.
            let waitOutputs = await coordinatorBackend.borrowedToolOutputs()
            #expect(waitOutputs.count == 1)
            #expect(waitOutputs.first?.hasPrefix("Timed out") == false)
            // A single end: each backend shut down once, the runner listed once.
            #expect(await coordinatorBackend.shutdownCount() == 1)
            #expect(await runnerBackend.shutdownCount() == 1)
            #expect(closeOutput.contains("\nAlso closed the 1 sub-agent(s) it created.\nSub-agents:\n"))
            #expect(closeOutput.components(separatedBy: "- \(runner.id) name=runner status=closed").count == 2)
            let records = await fixture.runtime.agents
            #expect(records[coordinator.id]?.status == .closed)
            #expect(records[coordinator.id]?.latestError == nil)
            #expect(records[runner.id]?.status == .closed)
            #expect(await fixture.orchestrator.delegatedSessions.isEmpty)
            #expect(await fixture.orchestrator.tasklessDelegationReservations.isEmpty)
            #expect(await fixture.runtime.endingDelegatedCoordinatorIDs.isEmpty)

            await fixture.runtime.shutdown()
        }
    }

    /// `closeArrivesSecond`: the coordinator's failure ends its role, and the
    /// root's `agent.close` arrives while the failure closes its sub-agent;
    /// otherwise the close ends the role and the failure arrives meanwhile.
    @Test(arguments: [true, false])
    func aFailureAndACloseOfTheCoordinatorEndItsRoleOnce(closeArrivesSecond: Bool) async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let hook = OneShotAsyncHook()
            let scoutBackend = CapturingSubAgentRuntimeBackend(onShutdown: { await hook.fire() })
            let coordinatorBackend = CapturingSubAgentRuntimeBackend(failsPrompts: closeArrivesSecond)
            let fixture = await makeDelegatedCoordinatorFixture(
                workingDirectory: workingDirectory,
                coordinatorBackend: coordinatorBackend,
                subAgentBackends: ["scout": scoutBackend]
            )
            let coordinator = try await createDelegatedCoordinator(in: fixture)
            _ = try await executeBorrowedTool(
                "agent.create",
                ["agents": [["name": "scout", "profileRole": "planner", "complexity": 3]]],
                as: coordinator.id,
                in: fixture
            )
            let scout = try #require(await fixture.runtime.snapshots().first { $0.name == "scout" })
            let runtime = fixture.runtime
            let orchestrator = fixture.orchestrator
            let coordinatorID = coordinator.id

            let closeOutput: String
            if closeArrivesSecond {
                // While the failure closes the scout, the root closes the
                // coordinator: the close waits for the end the failure took
                // over, and returns once the root coordinates again.
                let lateClose = AsyncValueBox<Task<(output: String, coordinatorRegistered: Bool), any Error>>()
                await hook.arm {
                    await lateClose.store(Task {
                        let output = try await runtime.closeAgent(arguments: ["id": .string(coordinatorID)])
                        let registered = await orchestrator.delegatedCoordinatorSessionID(forRootSessionID: "root") != nil
                        return (output: output, coordinatorRegistered: registered)
                    })
                    await runtime.waitUntilSuspendedWakeWaiters()
                }
                let loop = try #require(
                    try await runtime.queuePromptCapturingWorkLoop("Coordinate", for: coordinatorID)
                )
                await loop.value
                let closeTask = try #require(await lateClose.value)
                let close = try await closeTask.value
                #expect(!close.coordinatorRegistered)
                closeOutput = close.output
            } else {
                // While the close closes the scout, the coordinator's turn fails.
                await hook.arm {
                    await runtime.recordFailure(
                        DirectSubAgentRuntimeError.agentNotFound("intentional failure"),
                        agentID: coordinatorID
                    )
                }
                closeOutput = try await runtime.closeAgent(arguments: ["id": .string(coordinatorID)])
            }

            // A single end: each backend shut down once, the scout closed once.
            #expect(await scoutBackend.shutdownCount() == 1)
            #expect(await coordinatorBackend.shutdownCount() == 1)
            #expect(closeOutput.hasPrefix("Closed delegated sub-agent.\nSub-agents:\n- \(coordinatorID) "))
            #expect(closeOutput.contains("\n" + DirectSubAgentRuntime.delegatedCoordinationEndedLine + "\n"))
            let scoutLine = "- \(scout.id) name=scout status=closed"
            #expect(closeOutput.components(separatedBy: scoutLine).count == 2)
            if closeArrivesSecond {
                #expect(closeOutput.contains(
                    "\nIts role had already ended when it stopped, closing the 1 sub-agent(s) it created.\n"
                ))
                #expect(!closeOutput.contains("Also closed"))
            } else {
                #expect(closeOutput.contains("\nAlso closed the 1 sub-agent(s) it created.\n"))
                #expect(!closeOutput.contains("had already ended"))
            }
            let records = await runtime.agents
            #expect(records[coordinatorID]?.status == .closed)
            #expect(records[scout.id]?.status == .closed)
            #expect(await orchestrator.delegatedSessions.isEmpty)
            #expect(await orchestrator.tasklessDelegationReservations.isEmpty)
            #expect(await runtime.endingDelegatedCoordinatorIDs.isEmpty)

            await runtime.shutdown()
        }
    }

    // MARK: - Forwarded agent.close

    @Test
    func aForwardedCloseWithoutArgumentsClosesTheOnlyOpenSubAgent() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedCoordinatorFixture(workingDirectory: workingDirectory)
            let coordinator = try await createDelegatedCoordinator(in: fixture)
            let executor = try await makeDelegatedCoordinatorExecutor(in: fixture)
            // One at a time: an open sub-agent without a task holds the
            // coordinator's taskless reservation until its turn ends.
            for name in ["first", "second"] {
                _ = try await executor.run("agent.create", ["agents": [
                    ["name": name, "profileRole": "planner", "complexity": 3, "prompt": "Look around"],
                ]])
                await fixture.runtime.waitForDirectSubAgentTestWorkLoops()
            }
            let snapshots = await fixture.runtime.snapshots()
            let first = try #require(snapshots.first { $0.name == "first" })
            let second = try #require(snapshots.first { $0.name == "second" })
            _ = try await executor.run("agent.close", ["id": first.id])

            let output = try await executor.run("agent.close")

            #expect(output.hasPrefix("Closed delegated sub-agent.\nSub-agents:\n- \(second.id) name=second status=closed"))
            #expect(await fixture.runtime.agents[second.id]?.status == .closed)
            #expect(await fixture.runtime.activeDelegatedCoordinator(rootSessionID: "root")?.id == coordinator.id)

            await executor.shutdown()
            await fixture.runtime.shutdown()
        }
    }

    @Test
    func aForwardedCloseByTaskIDReportsATaskAttemptThatCannotBeCancelled() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let workerBackend = CapturingSubAgentRuntimeBackend(blocksPrompts: true)
            let fixture = await makeDelegatedCoordinatorFixture(
                workingDirectory: workingDirectory,
                subAgentBackends: ["worker": workerBackend]
            )
            let coordinator = try await createDelegatedCoordinator(in: fixture)
            let executor = try await makeDelegatedCoordinatorExecutor(in: fixture)
            _ = try await executor.run("tasks.create", [
                "graphID": "graph",
                "tasks": [["id": "a", "title": "A", "complexity": 3]],
            ])
            _ = try await executor.run("agent.create", ["agents": [
                ["name": "worker", "profileRole": "developer", "taskID": "a", "prompt": "Do A"],
            ]])
            await workerBackend.waitUntilSentPromptCount(1)
            let worker = try #require(await fixture.runtime.snapshots().first { $0.name == "worker" })
            let workerLoop = try #require(await fixture.runtime.agents[worker.id]?.runTask)
            // The root session's task state is gone: cancelling the worker's
            // attempt fails.
            try await fixture.orchestrator.discardSession(id: "root", deleteCheckpoint: false)

            await #expect(throws: SessionTaskOrchestratorError.taskNotFound("a")) {
                _ = try await executeBorrowedTool("agent.close", ["taskID": "a"], as: coordinator.id, in: fixture)
            }

            // The worker is closed anyway, and says why its attempt was not.
            await workerLoop.value
            let closed = try #require(await fixture.runtime.agents[worker.id])
            #expect(closed.status == .closed)
            #expect(closed.latestError?.hasPrefix("Closed delegated sub-agent, but unable to cancel task attempt: ") == true)
            #expect(await workerBackend.shutdownCount() == 1)
            #expect(await fixture.runtime.activeDelegatedCoordinator(rootSessionID: "root")?.id == coordinator.id)

            await executor.shutdown()
            await fixture.runtime.shutdown()
        }
    }
}

// MARK: - Helpers

/// The sub-agents of a delegated coordinator at work, each bound to a task of
/// graph `graph` of the root session.
private struct SubAgentsAtWork {
    /// Task `c`: holds a queued prompt whose work loop has not started yet.
    let waiter: DirectSubAgentRuntime.AgentSnapshot
    /// Task `a`: its attempt completed and it entered standby.
    let resident: DirectSubAgentRuntime.AgentSnapshot
    /// Task `b`: its turn is running, blocked in its backend.
    let runner: DirectSubAgentRuntime.AgentSnapshot
    /// The runner's work loop.
    let runnerLoop: Task<Void, Never>

    /// In creation order, the order the end of the role closes them in.
    var subAgents: [DirectSubAgentRuntime.AgentSnapshot] {
        [waiter, resident, runner]
    }
}

/// Builds the ``SubAgentsAtWork`` of `coordinator` in `fixture`, whose
/// backend for the runner, `runnerBackend`, blocks its prompts.
private func makeSubAgentsAtWork(
    of coordinator: DirectSubAgentRuntime.AgentSnapshot,
    in fixture: DelegatedCoordinatorFixture,
    runnerBackend: CapturingSubAgentRuntimeBackend,
    sourceLocation: SourceLocation = #_sourceLocation
) async throws -> SubAgentsAtWork {
    _ = try await fixture.orchestrator.createTasks(
        sessionID: "\(coordinator.id)_session",
        graphID: "graph",
        tasks: [
            TaskDefinition(id: "a", title: "A", complexity: 3),
            TaskDefinition(id: "b", title: "B", complexity: 3),
            TaskDefinition(id: "c", title: "C", complexity: 3),
        ]
    )
    // Created in this order: the end of the role closes them in it.
    func create(_ item: [String: Any]) async throws -> DirectSubAgentRuntime.AgentSnapshot {
        _ = try await executeBorrowedTool("agent.create", ["agents": [item]], as: coordinator.id, in: fixture)
        let name = item["name"] as? String
        return try #require(
            await fixture.runtime.snapshots().first { $0.name == name },
            sourceLocation: sourceLocation
        )
    }
    let waiter = try await create(["name": "waiter", "profileRole": "developer", "taskID": "c"])
    let resident = try await create(["name": "resident", "profileRole": "developer", "taskID": "a", "prompt": "Do A"])
    // The resident's turn completes its attempt, and it enters standby.
    await fixture.runtime.waitForDirectSubAgentTestWorkLoops(agentID: resident.id)
    let runner = try await create(["name": "runner", "profileRole": "developer", "taskID": "b", "prompt": "Do B"])
    await runnerBackend.waitUntilSentPromptCount(1)
    let runnerLoop = try #require(await fixture.runtime.agents[runner.id]?.runTask, sourceLocation: sourceLocation)
    // `queuePrompt` leaves the waiter in this state until its work loop runs:
    // queued, its prompt pending. It is held here, before any loop starts.
    await fixture.runtime.mutateAgent(waiter.id) { agent in
        agent.pendingPrompts = ["Do C"]
        agent.pendingOperatorReplyFlags = [false]
        agent.status = .queued
    }

    let records = await fixture.runtime.agents
    #expect(records[waiter.id]?.status == .queued, sourceLocation: sourceLocation)
    #expect(records[resident.id]?.status == .standby, sourceLocation: sourceLocation)
    #expect(records[runner.id]?.status == .running, sourceLocation: sourceLocation)
    for agent in [waiter, resident, runner] {
        #expect(agent.parentAgentID == coordinator.id, sourceLocation: sourceLocation)
    }
    return SubAgentsAtWork(waiter: waiter, resident: resident, runner: runner, runnerLoop: runnerLoop)
}

/// The shutdowns of the backends of a delegated coordinator and of its
/// sub-agents, in order, each with whether the coordinator's session was
/// still registered as delegated when that backend received `shutdown()`.
private actor DelegatedEndShutdownLog {
    struct Shutdown: Sendable {
        let label: String
        let coordinatorSessionRegistered: Bool
    }

    private(set) var shutdowns: [Shutdown] = []
    private var orchestrator: SessionTaskOrchestrator?
    private var coordinatorSessionID: String?

    func watch(_ orchestrator: SessionTaskOrchestrator, coordinatorSessionID: String) {
        self.orchestrator = orchestrator
        self.coordinatorSessionID = coordinatorSessionID
    }

    func record(_ label: String) async {
        var registered = false
        if let orchestrator, let coordinatorSessionID {
            registered = await orchestrator.delegatedSessions[coordinatorSessionID] != nil
        }
        shutdowns.append(Shutdown(label: label, coordinatorSessionRegistered: registered))
    }
}

/// The agents of the end-of-role scenarios, all of root session `root`.
private struct DelegatedCoordinationScenario {
    /// Created by the root before delegating, without a task; its turn
    /// finished, so it holds no reservation and is left open.
    let rootWorker: DirectSubAgentRuntime.AgentSnapshot
    /// The delegated coordinator, idle.
    let coordinator: DirectSubAgentRuntime.AgentSnapshot
    /// Created by the coordinator without a task; its turn finished.
    let scout: DirectSubAgentRuntime.AgentSnapshot
    /// Created by the coordinator for task `a` of graph `graph`, without a
    /// prompt: its attempt is still active.
    let worker: DirectSubAgentRuntime.AgentSnapshot

    var coordinatorSessionID: String { "\(coordinator.id)_session" }
}

/// Builds a ``DelegatedCoordinationScenario`` in `fixture`, whose sub-agent
/// backend must answer prompts without blocking.
private func makeDelegatedCoordinationScenario(
    in fixture: DelegatedCoordinatorFixture,
    sourceLocation: SourceLocation = #_sourceLocation
) async throws -> DelegatedCoordinationScenario {
    _ = try await fixture.runtime.createAgents(
        arguments: ["agents": .array([.object([
            "name": .string("root-worker"),
            "profile": .string("Developer"),
            "prompt": .string("Explore"),
        ])])],
        workingDirectory: fixture.workingDirectory,
        parentAllowedToolNames: nil,
        rootSessionID: "root"
    )
    await fixture.runtime.waitForDirectSubAgentTestWorkLoops()
    let rootWorker = try #require(
        await fixture.runtime.snapshots().first { $0.name == "root-worker" },
        sourceLocation: sourceLocation
    )

    let coordinator = try await createDelegatedCoordinator(in: fixture)
    let coordinatorSessionID = "\(coordinator.id)_session"
    // The scout's turn ends before the graph exists: its reservation would
    // keep the graph from becoming active.
    _ = try await executeBorrowedTool(
        "agent.create",
        ["agents": [["name": "scout", "profileRole": "planner", "complexity": 3, "prompt": "Look around"]]],
        as: coordinator.id,
        in: fixture
    )
    await fixture.runtime.waitForDirectSubAgentTestWorkLoops()
    _ = try await fixture.orchestrator.createTasks(
        sessionID: coordinatorSessionID,
        graphID: "graph",
        tasks: [TaskDefinition(id: "a", title: "A", complexity: 3)]
    )
    _ = try await executeBorrowedTool(
        "agent.create",
        ["agents": [["name": "worker", "profileRole": "developer", "taskID": "a"]]],
        as: coordinator.id,
        in: fixture
    )

    let snapshots = await fixture.runtime.snapshots()
    let scout = try #require(snapshots.first { $0.name == "scout" }, sourceLocation: sourceLocation)
    let worker = try #require(snapshots.first { $0.name == "worker" }, sourceLocation: sourceLocation)
    #expect(rootWorker.parentAgentID == nil, sourceLocation: sourceLocation)
    #expect(scout.parentAgentID == coordinator.id, sourceLocation: sourceLocation)
    #expect(worker.parentAgentID == coordinator.id, sourceLocation: sourceLocation)
    #expect(snapshots.allSatisfy { $0.status == .idle }, sourceLocation: sourceLocation)
    let task = try await fixture.orchestrator.task(sessionID: "root", taskID: "a").task
    #expect(task.activeAttempt?.agentID == worker.id, sourceLocation: sourceLocation)
    #expect(task.activeAttempt?.status.isActive == true, sourceLocation: sourceLocation)
    #expect(
        await fixture.orchestrator.delegatedCoordinatorSessionID(forRootSessionID: "root") == coordinatorSessionID,
        sourceLocation: sourceLocation
    )
    return DelegatedCoordinationScenario(
        rootWorker: rootWorker,
        coordinator: coordinator,
        scout: scout,
        worker: worker
    )
}

/// Checks that the root session of `fixture` coordinates its graph `graph`
/// again: it adds task `b` to it (tasks.create) and assigns it with its own
/// `agent.create`.
private func expectRootCoordinatesItsTaskGraphAgain(
    in fixture: DelegatedCoordinatorFixture,
    sourceLocation: SourceLocation = #_sourceLocation
) async throws {
    _ = try await fixture.orchestrator.createTasks(
        sessionID: "root",
        graphID: "graph",
        tasks: [TaskDefinition(id: "b", title: "B", complexity: 3)]
    )
    _ = try await fixture.runtime.execute(
        rootSessionID: "root",
        toolCall: directToolCall(
            name: "agent.create",
            arguments: ["agents": [["name": "fixer", "profile": "Developer", "taskID": "b"]]]
        ),
        workingDirectory: fixture.workingDirectory,
        allowedToolNames: nil
    )
    let fixer = try #require(
        await fixture.runtime.snapshots().first { $0.name == "fixer" },
        sourceLocation: sourceLocation
    )
    #expect(fixer.parentAgentID == nil, sourceLocation: sourceLocation)
    #expect(fixer.taskID == "b", sourceLocation: sourceLocation)
    #expect(
        try await fixture.orchestrator.task(sessionID: "root", taskID: "b").task.activeAttempt?.agentID == fixer.id,
        sourceLocation: sourceLocation
    )
}

/// Checks that the idle `coordinator` is still the delegated coordinator of
/// `root`, which is refused graph mutations and `agent.create`.
private func expectDelegatedCoordinatorKeepsItsRole(
    _ coordinator: DirectSubAgentRuntime.AgentSnapshot,
    in fixture: DelegatedCoordinatorFixture,
    sourceLocation: SourceLocation = #_sourceLocation
) async throws {
    let coordinatorSessionID = "\(coordinator.id)_session"
    #expect(
        await fixture.runtime.snapshots().first { $0.id == coordinator.id }?.status == .idle,
        sourceLocation: sourceLocation
    )
    #expect(
        await fixture.runtime.activeDelegatedCoordinator(rootSessionID: "root")?.id == coordinator.id,
        sourceLocation: sourceLocation
    )
    #expect(
        await fixture.orchestrator.delegatedCoordinatorSessionID(forRootSessionID: "root") == coordinatorSessionID,
        sourceLocation: sourceLocation
    )
    await #expect(
        throws: SessionTaskOrchestrator.supervisedRootDenied(coordinatorSessionID: coordinatorSessionID),
        sourceLocation: sourceLocation
    ) {
        _ = try await fixture.orchestrator.createTasks(
            sessionID: "root",
            graphID: "graph",
            tasks: [TaskDefinition(id: "a", title: "A", complexity: 3)]
        )
    }
    await #expect(
        throws: DirectSubAgentRuntimeTests.supervisedRootAgentCreateDenial(coordinator),
        sourceLocation: sourceLocation
    ) {
        _ = try await fixture.runtime.createAgents(
            arguments: ["agents": .array([.object([
                "name": .string("worker"),
                "profile": .string("Developer"),
            ])])],
            workingDirectory: fixture.workingDirectory,
            parentAllowedToolNames: nil,
            rootSessionID: "root"
        )
    }
}

/// Records, each time a backend receives `shutdown()`, the session the
/// watched orchestrator holds as the delegated coordinator of `root`.
private actor DelegatedCoordinatorRegistrationObserver {
    private var orchestrator: SessionTaskOrchestrator?
    private(set) var observations: [String?] = []

    func watch(_ orchestrator: SessionTaskOrchestrator) {
        self.orchestrator = orchestrator
    }

    func record() async {
        observations.append(await orchestrator?.delegatedCoordinatorSessionID(forRootSessionID: "root"))
    }
}
