//
//  DirectSubAgentRuntimeTests+DelegatedCoordinator.swift
//  ZenCODE
//
//  The creation of the delegated coordinator with `agent.create`
//  `coordinator: true`: the request is validated (root coordinator only, the
//  only item of its batch, no taskID), its profile must grant `agent.create`,
//  a task orchestrator must be installed, and the orchestrator reserves the
//  coordinator of the root session. A refused request creates no backend and
//  leaves no reservation or registration; a batch that fails after the
//  reservation rolls it back. The coordinator's backend context, prompt, and
//  record say what it is.
//
//  The forwarding of `agent.create`, `agent.wait`, and `agent.close` is in
//  `+DelegatedCoordinatorForwarding.swift`, the end of the role in
//  `+DelegatedCoordinatorEnd.swift`, and the shared chat in
//  `+DelegatedCoordinatorChat.swift`.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

extension DirectSubAgentRuntimeTests {
    private static let coordinatorAloneInTheBatchMessage =
        "agent.create coordinator: true must be the only item of the batch"
    private static let coordinatorWithTaskIDMessage =
        "agent.create coordinator cannot be combined with taskID"
    private static let coordinatorWithoutOrchestratorDenial = SessionTaskOrchestratorError.permissionDenied(
        "agent.create coordinator is unavailable because no session task orchestrator is installed: "
            + "there is no task graph to delegate."
    )

    private static func coordinatorWithoutAgentCreateMessage(profile: String) -> String {
        "agent.create coordinator requires a profile that grants agent.create (the sub-agents tools); "
            + "profile '\(profile)' does not"
    }

    // MARK: - Creation

    @Test
    func aDelegatedCoordinatorIsCreatedWithItsContextPromptRecordAndReservation() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedCoordinatorFixture(workingDirectory: workingDirectory)

            let snapshot = try await createDelegatedCoordinator(in: fixture)

            #expect(snapshot.isDelegatedCoordinator)
            #expect(snapshot.parentAgentID == nil)
            #expect(snapshot.taskID == nil)
            #expect(snapshot.profileName == "Developer")
            #expect(snapshot.status == .idle)
            let context = try #require(fixture.recorder.contexts.first)
            #expect(fixture.recorder.contexts.count == 1)
            #expect(context.isDelegatedCoordinator)
            #expect(context.sharedChatSenderID == snapshot.id)
            #expect(context.sharedChatRoomID == "root")

            let sessionID = "\(snapshot.id)_session"
            let session = try #require(await fixture.backend.createdSessions().first)
            #expect(session.id == sessionID)
            #expect(DirectToolExecutor.isAllowed("agent.create", allowedToolNames: session.allowedToolNames))
            #expect(DirectToolExecutor.isAllowed("tasks.create", allowedToolNames: session.allowedToolNames))
            let prompt = try #require(session.systemPrompt)
            #expect(prompt.contains(DirectSubAgentRuntime.delegatedCoordinatorRoleLine))
            #expect(prompt.contains("Task workflow policy:"))
            #expect(prompt.contains("Delegation by role:"))
            let developer = try #require(delegatedCoordinatorProfiles.first { $0.role == .developer })
            #expect(prompt == DirectSubAgentRuntime.systemPrompt(
                name: "coordinator",
                allowedToolNames: session.allowedToolNames,
                selectedProfile: developer,
                coordinatorSections: DirectSubAgentRuntime.coordinatorPromptSections(
                    allowedToolNames: session.allowedToolNames,
                    projectProfiles: delegatedCoordinatorProfiles
                )
            ))

            // The reservation registered the coordinator: no ordinary
            // delegated-session registration replaced it.
            #expect(
                await fixture.orchestrator.delegatedCoordinatorSessionID(forRootSessionID: "root")
                    == sessionID
            )
            let registration = try #require(await fixture.orchestrator.delegatedSessions[sessionID])
            let reservationID = try #require(registration.coordinatorReservationID)
            #expect(registration.rootSessionID == "root")
            #expect(await fixture.orchestrator.tasklessDelegationReservations["root"] == [reservationID])

            let record = try #require(await fixture.runtime.activeDelegatedCoordinator(rootSessionID: "root"))
            #expect(record.id == snapshot.id)
            #expect(record.isDelegatedCoordinator)
            #expect(record.parentAgentID == nil)
            #expect(record.tasklessDelegationReservationID == reservationID)
            #expect(record.allowedToolNames == session.allowedToolNames)
            #expect(record.workingDirectory == workingDirectory)
            #expect(await fixture.runtime.activeDelegatedCoordinator(rootSessionID: "other-root") == nil)

            await fixture.runtime.shutdown()
        }
    }

    @Test
    func aDelegatedCoordinatorResolvesItsProfileByRole() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedCoordinatorFixture(workingDirectory: workingDirectory)

            let snapshot = try await createDelegatedCoordinator(
                in: fixture,
                ["profileRole": .string("developer"), "complexity": .number(5)]
            )

            #expect(snapshot.isDelegatedCoordinator)
            #expect(snapshot.profileRole == .developer)
            #expect(fixture.recorder.contexts.first?.isDelegatedCoordinator == true)
            #expect(
                await fixture.orchestrator.delegatedCoordinatorSessionID(forRootSessionID: "root")
                    == "\(snapshot.id)_session"
            )

            await fixture.runtime.shutdown()
        }
    }

    @Test
    func aDelegatedCoordinatorPromptOffersOnlyTheProfilesVisibleToItsProject() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            // The project leaves the Builder out of its selection.
            try ProjectAgentSelectionStore.save(
                agentIDs: [AgentProfileRole.developer.rawValue, AgentProfileRole.planner.rawValue],
                workspaceRootURL: workingDirectory
            )
            let fixture = await makeDelegatedCoordinatorFixture(workingDirectory: workingDirectory)

            try await createDelegatedCoordinator(in: fixture)

            let session = try #require(await fixture.backend.createdSessions().first)
            let prompt = try #require(session.systemPrompt)
            let projectProfiles = delegatedCoordinatorProfiles.filter { $0.role != .builder }
            #expect(projectProfiles.count == 2)
            let projectDelegation = try #require(DirectSubAgentRuntime.coordinatorPromptSections(
                allowedToolNames: session.allowedToolNames,
                projectProfiles: projectProfiles
            ).last)
            let everyProfileDelegation = try #require(DirectSubAgentRuntime.coordinatorPromptSections(
                allowedToolNames: session.allowedToolNames,
                projectProfiles: delegatedCoordinatorProfiles
            ).last)
            #expect(projectDelegation != everyProfileDelegation)
            #expect(prompt.contains(projectDelegation))
            #expect(!prompt.contains(everyProfileDelegation))

            await fixture.runtime.shutdown()
        }
    }

    @Test
    func activeDelegatedCoordinatorIgnoresAFailedOrClosedCoordinatorAndOrdinaryAgents() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedCoordinatorFixture(workingDirectory: workingDirectory)
            let snapshot = try await createDelegatedCoordinator(in: fixture)
            #expect(await fixture.runtime.activeDelegatedCoordinator(rootSessionID: "root")?.id == snapshot.id)

            await fixture.runtime.recordFailure(
                DirectSubAgentRuntimeError.agentNotFound("intentional failure"),
                agentID: snapshot.id
            )
            #expect(await fixture.runtime.snapshots().first?.status == .failed)
            #expect(await fixture.runtime.activeDelegatedCoordinator(rootSessionID: "root") == nil)

            _ = try await fixture.runtime.closeAgent(arguments: ["id": .string(snapshot.id)])
            #expect(await fixture.runtime.activeDelegatedCoordinator(rootSessionID: "root") == nil)
            // Closing the coordinator returns the task graph to the root.
            #expect(await fixture.orchestrator.delegatedCoordinatorSessionID(forRootSessionID: "root") == nil)
            #expect(await fixture.orchestrator.delegatedSessions.isEmpty)
            #expect(await fixture.orchestrator.tasklessDelegationReservations.isEmpty)

            // An ordinary agent without a task is never the coordinator.
            _ = try await fixture.runtime.createAgents(
                arguments: ["agents": .array([.object([
                    "name": .string("worker"),
                    "profile": .string("Developer"),
                ])])],
                workingDirectory: workingDirectory,
                parentAllowedToolNames: nil,
                rootSessionID: "root"
            )
            #expect(await fixture.runtime.snapshots().contains { $0.name == "worker" && !$0.isDelegatedCoordinator })
            #expect(await fixture.runtime.activeDelegatedCoordinator(rootSessionID: "root") == nil)

            await fixture.runtime.shutdown()
        }
    }

    // MARK: - Request validation

    @Test
    func theOwnRuntimeOfASubAgentRefusesEveryAgentCreate() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedCoordinatorFixture(
                workingDirectory: workingDirectory,
                sharedChatSenderID: "agent_parent"
            )
            let denial = SessionTaskOrchestratorError.permissionDenied(
                "agent.create is unavailable in the own runtime of sub-agent 'agent_parent': "
                    + "only its coordinator's runtime creates sub-agents."
            )

            // The guard runs before any validation: an ordinary item, the
            // coordinator request, and a batch the root would refuse alike.
            let worker = JSONValue.object([
                "name": .string("worker"), "profileRole": .string("developer"), "complexity": .number(3),
            ])
            for items in [
                [worker],
                [delegatedCoordinatorItem()],
                [delegatedCoordinatorItem(), .object(["name": .string("worker"), "profile": .string("Developer")])],
            ] {
                await #expect(throws: denial) {
                    _ = try await fixture.runtime.createAgents(
                        arguments: ["agents": .array(items)],
                        workingDirectory: workingDirectory,
                        parentAllowedToolNames: nil,
                        rootSessionID: "root"
                    )
                }
            }

            await expectNoDelegatedCoordinatorResidue(in: fixture)
            await fixture.runtime.shutdown()
        }
    }

    @Test
    func aDelegatedCoordinatorMustBeTheOnlyItemOfItsBatch() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedCoordinatorFixture(workingDirectory: workingDirectory)
            let worker = JSONValue.object(["name": .string("worker"), "profile": .string("Developer")])

            // The batch check runs before the taskID check.
            for items in [
                [delegatedCoordinatorItem(), worker],
                [worker, delegatedCoordinatorItem()],
                [delegatedCoordinatorItem(["taskID": .string("a")]), worker],
                [delegatedCoordinatorItem(name: "first"), delegatedCoordinatorItem(name: "second")],
            ] {
                let message = await coordinatorCreationInvalidArgument(
                    in: fixture,
                    arguments: ["agents": .array(items)]
                )
                #expect(message == Self.coordinatorAloneInTheBatchMessage)
            }

            await expectNoDelegatedCoordinatorResidue(in: fixture)
            await fixture.runtime.shutdown()
        }
    }

    @Test
    func aDelegatedCoordinatorCannotBeBoundToATask() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedCoordinatorFixture(workingDirectory: workingDirectory)
            _ = try await fixture.orchestrator.createGraph(
                sessionID: "root", id: "graph", source: .manual, state: .active,
                tasks: [TaskDefinition(id: "a", title: "A")]
            )

            let message = await coordinatorCreationInvalidArgument(
                in: fixture,
                arguments: ["agents": .array([delegatedCoordinatorItem(["taskID": .string("a")])])]
            )

            #expect(message == Self.coordinatorWithTaskIDMessage)
            // The task was never claimed.
            #expect(
                try await fixture.orchestrator.task(sessionID: "root", taskID: "a").task.attempts.isEmpty
            )
            await expectNoDelegatedCoordinatorResidue(in: fixture)
            await fixture.runtime.shutdown()
        }
    }

    // MARK: - Profile grant and orchestrator

    @Test
    func aProfileThatCannotCreateSubAgentsCannotBeTheDelegatedCoordinator() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedCoordinatorFixture(workingDirectory: workingDirectory)

            let cases: [(fields: [String: JSONValue], profileName: String)] = [
                (["profile": .string("Planner")], "Planner"),
                (["profileRole": .string("builder"), "complexity": .number(3)], "Builder"),
            ]
            for (fields, profileName) in cases {
                let message = await coordinatorCreationInvalidArgument(
                    in: fixture,
                    arguments: ["agents": .array([delegatedCoordinatorItem(fields)])]
                )
                #expect(message == Self.coordinatorWithoutAgentCreateMessage(profile: profileName))
            }

            await expectNoDelegatedCoordinatorResidue(in: fixture)
            await fixture.runtime.shutdown()
        }
    }

    @Test
    func aRuntimeWithoutATaskOrchestratorCannotCreateADelegatedCoordinator() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedCoordinatorFixture(
                workingDirectory: workingDirectory,
                installsTaskOrchestrator: false
            )

            await #expect(throws: Self.coordinatorWithoutOrchestratorDenial) {
                _ = try await createDelegatedCoordinator(in: fixture)
            }
            // The profile grant is checked first.
            let message = await coordinatorCreationInvalidArgument(
                in: fixture,
                arguments: ["agents": .array([delegatedCoordinatorItem(["profile": .string("Planner")])])]
            )
            #expect(message == Self.coordinatorWithoutAgentCreateMessage(profile: "Planner"))

            await expectNoDelegatedCoordinatorResidue(in: fixture)
            await fixture.runtime.shutdown()
        }
    }

    // MARK: - Reservation preconditions

    @Test
    func aSecondDelegatedCoordinatorIsRefused() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedCoordinatorFixture(workingDirectory: workingDirectory)
            let first = try await createDelegatedCoordinator(in: fixture, name: "first")
            let firstSessionID = "\(first.id)_session"
            let reservations = await fixture.orchestrator.tasklessDelegationReservations["root"]

            // The supervised root is refused before the orchestrator, whose
            // own refusal of a second coordinator stays as the backstop.
            await #expect(throws: Self.supervisedRootAgentCreateDenial(first)) {
                _ = try await createDelegatedCoordinator(in: fixture, name: "second")
            }

            #expect(fixture.recorder.contexts.count == 1)
            #expect(await fixture.backend.createdSessions().count == 1)
            #expect(await fixture.runtime.snapshots().map(\.id) == [first.id])
            #expect(await fixture.orchestrator.delegatedSessions.keys.sorted() == [firstSessionID])
            #expect(await fixture.orchestrator.tasklessDelegationReservations["root"] == reservations)
            #expect(await fixture.runtime.activeDelegatedCoordinator(rootSessionID: "root")?.id == first.id)

            await fixture.runtime.shutdown()
        }
    }

    @Test
    func aDelegatedCoordinatorTakesOverTheActiveTaskGraphAndDelegatesItsTasks() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedCoordinatorFixture(workingDirectory: workingDirectory)
            // The root made the graph first, as its task workflow policy asks.
            _ = try await fixture.orchestrator.createGraph(
                sessionID: "root", id: "active", source: .manual, state: .active,
                tasks: [TaskDefinition(id: "a", title: "A", complexity: 3)]
            )
            let coordinator = try await createDelegatedCoordinator(in: fixture)
            #expect(
                await fixture.orchestrator.delegatedCoordinatorSessionID(forRootSessionID: "root")
                    == "\(coordinator.id)_session"
            )
            let executor = try await makeDelegatedCoordinatorExecutor(in: fixture)

            // Its ordinary sub-agents still need a task of the active graph.
            do {
                _ = try await executor.run("agent.create", [
                    "agents": [["name": "loose", "profileRole": "developer", "complexity": 3]],
                ])
                Issue.record("A taskless sub-agent should be refused while the graph is active")
            } catch let error as DirectSubAgentRuntimeError {
                guard case let .taskIDRequiredForActiveTaskGraph(graphID) = error else {
                    Issue.record("Unexpected error: \(error.localizedDescription)")
                    return
                }
                #expect(graphID == "active")
            }

            // It assigns the task the root created.
            let created = try await executor.run("agent.create", [
                "agents": [["name": "worker", "profileRole": "developer", "taskID": "a"]],
            ])
            let worker = try #require(await fixture.runtime.snapshots().first { $0.name == "worker" })
            #expect(created.contains("parent=\(coordinator.id)"))
            #expect(worker.parentAgentID == coordinator.id)
            #expect(worker.taskID == "a")
            let task = try await fixture.orchestrator.task(sessionID: "root", taskID: "a").task
            #expect(task.activeAttempt?.agentID == worker.id)
            #expect(await fixture.runtime.snapshots().map(\.name).sorted() == ["coordinator", "worker"])

            await executor.shutdown()
            await fixture.runtime.shutdown()
        }
    }

    @Test
    func aTaskAttemptInProgressRefusesADelegatedCoordinator() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedCoordinatorFixture(workingDirectory: workingDirectory)
            _ = try await fixture.orchestrator.createGraph(
                sessionID: "root", id: "active", source: .manual, state: .active,
                tasks: [TaskDefinition(id: "a", title: "A")]
            )
            // The root works on the task itself: the delegate could neither
            // wait for that attempt nor close it.
            _ = try await fixture.orchestrator.updateTask(
                sessionID: "root", taskID: "a", update: TaskUpdate(status: .inProgress)
            )

            await #expect(throws: SessionTaskOrchestratorError.permissionDenied(
                "Task graph 'active' has a task attempt in progress. Let it finish, or close its sub-agent with agent.close, before creating a delegated coordinator, which takes the task graph over."
            )) {
                _ = try await createDelegatedCoordinator(in: fixture)
            }

            await expectNoDelegatedCoordinatorResidue(in: fixture)
            await fixture.runtime.shutdown()
        }
    }

    @Test
    func anOpenSubAgentWithoutATaskRefusesADelegatedCoordinator() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedCoordinatorFixture(workingDirectory: workingDirectory)
            _ = try await fixture.runtime.createAgents(
                arguments: ["agents": .array([.object([
                    "name": .string("worker"),
                    "profile": .string("Developer"),
                ])])],
                workingDirectory: workingDirectory,
                parentAllowedToolNames: nil,
                rootSessionID: "root"
            )
            let worker = try #require(await fixture.runtime.snapshots().first)
            let workerReservations = await fixture.orchestrator.tasklessDelegationReservations["root"]
            #expect(workerReservations?.count == 1)

            await #expect(throws: SessionTaskOrchestratorError.permissionDenied(
                "Session 'root' has 1 taskless sub-agent(s) still open. Close them with agent.close before creating a delegated coordinator."
            )) {
                _ = try await createDelegatedCoordinator(in: fixture)
            }

            // Only the worker's backend, registration, and reservation remain.
            #expect(fixture.recorder.contexts.count == 1)
            #expect(fixture.recorder.contexts.allSatisfy { !$0.isDelegatedCoordinator })
            #expect(await fixture.runtime.snapshots().map(\.id) == [worker.id])
            #expect(await fixture.orchestrator.delegatedSessions.keys.sorted() == ["\(worker.id)_session"])
            #expect(await fixture.orchestrator.delegatedSessions["\(worker.id)_session"]?.coordinatorReservationID == nil)
            #expect(await fixture.orchestrator.tasklessDelegationReservations["root"] == workerReservations)
            #expect(await fixture.orchestrator.delegatedCoordinatorSessionID(forRootSessionID: "root") == nil)
            #expect(await fixture.runtime.activeDelegatedCoordinator(rootSessionID: "root") == nil)

            await fixture.runtime.shutdown()
        }
    }

    // MARK: - Rollback after the reservation

    @Test
    func aCoordinatorBatchRejectedByTheParticipantLimitLeavesNoRoleNorReservation() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedCoordinatorFixture(workingDirectory: workingDirectory)
            // Every seat of the room is taken: the coordinator is reserved and
            // its backend created before the room rejects it.
            _ = try await fixture.runtime.sharedChat.registerCoordinator(roomID: "root")
            for index in 0..<(AgentSharedChat.maximumParticipantsPerRoom - 1) {
                _ = try await fixture.runtime.sharedChat.registerAgent(
                    id: "filler-\(index)",
                    name: "filler-\(index)",
                    roomID: "root"
                )
            }

            do {
                try await createDelegatedCoordinator(in: fixture)
                Issue.record("The coordinator was created beyond the shared-chat participant limit")
            } catch AgentSharedChat.Error.roomParticipantLimitExceeded {
                // Expected: the room rejects the coordinator after its reservation.
            }

            #expect(fixture.recorder.contexts.count == 1)
            #expect(fixture.recorder.contexts.first?.isDelegatedCoordinator == true)
            #expect(await fixture.backend.createdSessions().count == 1)
            #expect(await fixture.backend.shutdownCount() == 1)
            #expect(await fixture.runtime.snapshots().isEmpty)
            #expect(await fixture.orchestrator.delegatedSessions.isEmpty)
            #expect(await fixture.orchestrator.tasklessDelegationReservations.isEmpty)
            #expect(await fixture.orchestrator.delegatedCoordinatorSessionID(forRootSessionID: "root") == nil)
            #expect(await fixture.runtime.activeDelegatedCoordinator(rootSessionID: "root") == nil)

            await fixture.runtime.shutdown()
        }
    }

    @Test
    func aCoordinatorBatchWhoseBackendCannotBeCreatedLeavesNoRoleNorReservation() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedCoordinatorFixture(
                workingDirectory: workingDirectory,
                factoryFailure: DirectSubAgentBackendFactoryError.unavailable
            )

            await #expect(throws: DirectSubAgentBackendFactoryError.self) {
                _ = try await createDelegatedCoordinator(in: fixture)
            }

            // The reservation had registered the coordinator before the factory
            // failed, with no backend for the rollback to shut down.
            #expect(fixture.recorder.contexts.count == 1)
            #expect(await fixture.backend.createdSessions().isEmpty)
            #expect(await fixture.backend.shutdownCount() == 0)
            #expect(await fixture.runtime.snapshots().isEmpty)
            #expect(await fixture.orchestrator.delegatedSessions.isEmpty)
            #expect(await fixture.orchestrator.tasklessDelegationReservations.isEmpty)
            #expect(await fixture.orchestrator.delegatedCoordinatorSessionID(forRootSessionID: "root") == nil)

            // The root still owns its task graph and may delegate again.
            _ = try await fixture.orchestrator.createTasks(
                sessionID: "root",
                tasks: [TaskDefinition(id: "a", title: "A")]
            )

            await fixture.runtime.shutdown()
        }
    }
}

// MARK: - Helpers

/// The `invalidArgument` message `createAgents` fails with, recording an issue
/// when it succeeds or fails otherwise.
private func coordinatorCreationInvalidArgument(
    in fixture: DelegatedCoordinatorFixture,
    arguments: [String: JSONValue],
    sourceLocation: SourceLocation = #_sourceLocation
) async -> String? {
    do {
        _ = try await fixture.runtime.createAgents(
            arguments: arguments,
            workingDirectory: fixture.workingDirectory,
            parentAllowedToolNames: nil,
            rootSessionID: "root"
        )
        Issue.record("The coordinator request was accepted", sourceLocation: sourceLocation)
    } catch DirectSubAgentRuntimeError.invalidArgument(let message) {
        return message
    } catch {
        Issue.record(
            "The coordinator request failed with \(error) instead of invalidArgument",
            sourceLocation: sourceLocation
        )
    }
    return nil
}

/// Checks that refused requests left nothing behind: no backend was created,
/// the runtime holds no agent, and the orchestrator holds no reservation, no
/// delegated-session registration, and no coordinator for `root`.
private func expectNoDelegatedCoordinatorResidue(
    in fixture: DelegatedCoordinatorFixture,
    sourceLocation: SourceLocation = #_sourceLocation
) async {
    #expect(fixture.recorder.contexts.isEmpty, sourceLocation: sourceLocation)
    #expect(await fixture.backend.createdSessions().isEmpty, sourceLocation: sourceLocation)
    #expect(await fixture.runtime.snapshots().isEmpty, sourceLocation: sourceLocation)
    #expect(await fixture.runtime.activeDelegatedCoordinator(rootSessionID: "root") == nil, sourceLocation: sourceLocation)
    #expect(await fixture.orchestrator.delegatedSessions.isEmpty, sourceLocation: sourceLocation)
    #expect(await fixture.orchestrator.tasklessDelegationReservations.isEmpty, sourceLocation: sourceLocation)
    #expect(
        await fixture.orchestrator.delegatedCoordinatorSessionID(forRootSessionID: "root") == nil,
        sourceLocation: sourceLocation
    )
}
