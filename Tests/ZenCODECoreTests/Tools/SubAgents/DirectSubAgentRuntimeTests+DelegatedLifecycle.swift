import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

// The delegated-session registration of the sub-agents the runtime creates. A
// child without a task is registered as a delegated session with the task
// orchestrator for the whole life of its backend, so its `<id>_session` can
// never open a task graph of its own. The registration is undone by every exit
// that shuts the backend down, and by the rollback of a failed batch; a failure
// alone leaves it, because a taskless agent stays alive and reactivable. A
// child bound to a task has an execution scope instead and is never registered.
extension DirectSubAgentRuntimeTests {
    @Test
    func taskLessChildSessionIsRegisteredAsDelegatedAndCannotOpenAPrivateTaskGraph() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedLifecycleFixture(workingDirectory: workingDirectory)
            let childIDs = try await createTaskLessLifecycleChildren(
                named: ["worker"],
                in: fixture
            )
            let sessionID = try #require(childIDs.first).delegatedLifecycleSessionID

            let registration = await fixture.orchestrator.delegatedSessions[sessionID]
            #expect(registration?.rootSessionID == "root")
            #expect(await fixture.orchestrator.executionScope(for: sessionID) == nil)
            await expectPrivateTaskGraphDenied(
                on: fixture.orchestrator,
                sessionID: sessionID
            )

            await fixture.runtime.shutdown()
        }
    }

    @Test
    func taskBoundChildUsesAnExecutionScopeAndIsNotRegisteredAsDelegated() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let orchestrator = SessionTaskOrchestrator()
            _ = try await orchestrator.createTasks(
                sessionID: "root",
                graphID: "graph",
                tasks: [TaskDefinition(id: "report", title: "Report findings")]
            )
            let runtime = makeDirectSubAgentRuntime(backend: CapturingSubAgentRuntimeBackend())
            await runtime.installTaskOrchestrator(orchestrator)
            _ = try await runtime.createAgents(
                arguments: [
                    "name": .string("worker"),
                    "profile": .string("Developer"),
                    "taskID": .string("report"),
                ],
                workingDirectory: workingDirectory,
                parentAllowedToolNames: nil,
                rootSessionID: "root"
            )
            let child = try #require(await runtime.snapshots().first)
            let sessionID = child.id.delegatedLifecycleSessionID

            #expect(await orchestrator.delegatedSessions[sessionID] == nil)
            #expect(await orchestrator.executionScope(for: sessionID)?.taskID == "report")

            _ = try await runtime.closeAgent(arguments: ["id": .string(child.id)])

            #expect(await orchestrator.delegatedSessions[sessionID] == nil)
            #expect(await orchestrator.executionScope(for: sessionID) == nil)

            await runtime.shutdown()
        }
    }

    @Test
    func closingATaskLessChildRemovesOnlyItsDelegatedSessionRegistration() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedLifecycleFixture(workingDirectory: workingDirectory)
            let childIDs = try await createTaskLessLifecycleChildren(
                named: ["first", "second"],
                in: fixture
            )
            #expect(childIDs.count == 2)
            let closedID = try #require(childIDs.first)
            let keptID = try #require(childIDs.last)
            #expect(
                await fixture.orchestrator.delegatedSessionIDs
                    == Set(childIDs.map(\.delegatedLifecycleSessionID))
            )

            _ = try await fixture.runtime.closeAgent(arguments: ["id": .string(closedID)])

            #expect(await fixture.orchestrator.delegatedSessionIDs == [keptID.delegatedLifecycleSessionID])
            #expect(await fixture.backend.shutdownCount() == 1)

            await fixture.runtime.shutdown()
        }
    }

    @Test
    func aBatchThatFailsMidwayLeavesNoDelegatedSessionRegistered() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let orchestrator = SessionTaskOrchestrator()
            let backend = CapturingSubAgentRuntimeBackend()
            let recorder = SubAgentFactoryRecorder()
            let runtime = DirectSubAgentRuntime(
                contextualBackendFactory: { context in
                    recorder.append(context)
                    // The first child is fully created and registered; the
                    // factory then refuses the second one.
                    if recorder.contexts.count == 2 {
                        throw DirectSubAgentBackendFactoryError.unavailable
                    }
                    return backend
                },
                profileResolver: builtInDirectSubAgentProfileResolver
            )
            await runtime.installTaskOrchestrator(orchestrator)

            await #expect(throws: DirectSubAgentBackendFactoryError.self) {
                _ = try await runtime.createAgents(
                    arguments: delegatedLifecycleBatchArguments(named: ["first", "second"]),
                    workingDirectory: workingDirectory,
                    parentAllowedToolNames: delegatedLifecycleCoordinatorGrant,
                    rootSessionID: "root"
                )
            }

            #expect(recorder.contexts.count == 2)
            #expect(await backend.shutdownCount() == 1)
            #expect(await runtime.snapshots().isEmpty)
            #expect(await orchestrator.delegatedSessionIDs.isEmpty)
            #expect(await orchestrator.sessionStates.isEmpty)

            await runtime.shutdown()
        }
    }

    @Test
    func aBatchRejectedAfterTheRegistrationLeavesNoDelegatedSessionRegistered() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedLifecycleFixture(workingDirectory: workingDirectory)
            try await leaveOneSharedChatSeatFree(in: fixture.runtime)

            await expectBatchRejectedByTheParticipantLimit(
                on: fixture,
                arguments: delegatedLifecycleBatchArguments(named: ["first", "second"])
            )

            #expect(await fixture.backend.shutdownCount() == 2)
            #expect(await fixture.runtime.snapshots().isEmpty)
            #expect(await fixture.orchestrator.delegatedSessionIDs.isEmpty)

            await fixture.runtime.shutdown()
        }
    }

    /// The first child has a prompt queued, which starts its work loop, when
    /// the room rejects the second one. The rollback settles everything the
    /// test reads before `createAgents` throws, and the loop of the removed
    /// child never touches the orchestrator: it finds no record, or at most
    /// completes a turn for none. So the test needs no wait, and does not
    /// assert whether the backend received the prompt, which depends on how
    /// that loop is scheduled.
    @Test
    func aRolledBackBatchWithAQueuedPromptLeavesNoDelegatedSessionNorSessionState() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedLifecycleFixture(workingDirectory: workingDirectory)
            try await leaveOneSharedChatSeatFree(in: fixture.runtime)

            await expectBatchRejectedByTheParticipantLimit(
                on: fixture,
                arguments: delegatedLifecycleBatchArguments(
                    named: ["first", "second"],
                    prompts: ["first": "Start working"]
                )
            )

            #expect(await fixture.orchestrator.delegatedSessions.isEmpty)
            #expect(await fixture.orchestrator.sessionStates.isEmpty)
            #expect(await fixture.runtime.snapshots().isEmpty)
            #expect(await fixture.backend.shutdownCount() == 2)

            await fixture.runtime.shutdown()
        }
    }

    @Test
    func shutdownRemovesEveryDelegatedSessionRegistration() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedLifecycleFixture(workingDirectory: workingDirectory)
            let childIDs = try await createTaskLessLifecycleChildren(
                named: ["first", "second"],
                in: fixture
            )
            #expect(await fixture.orchestrator.delegatedSessionIDs.count == childIDs.count)

            await fixture.runtime.shutdown()

            #expect(await fixture.orchestrator.delegatedSessionIDs.isEmpty)
            #expect(await fixture.backend.shutdownCount() == childIDs.count)
        }
    }

    @Test
    func interruptingARootSessionRemovesOnlyItsDelegatedSessionRegistrations() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedLifecycleFixture(workingDirectory: workingDirectory)
            let interruptedIDs = try await createTaskLessLifecycleChildren(
                named: ["first", "second"],
                in: fixture,
                rootSessionID: "root"
            )
            let keptIDs = try await createTaskLessLifecycleChildren(
                named: ["other"],
                in: fixture,
                rootSessionID: "other-root"
            )
            #expect(await fixture.orchestrator.delegatedSessionIDs.count == 3)

            let interrupted = await fixture.runtime.interruptAgents(rootSessionID: "root")

            #expect(interrupted == interruptedIDs.count)
            #expect(
                await fixture.orchestrator.delegatedSessionIDs
                    == Set(keptIDs.map(\.delegatedLifecycleSessionID))
            )

            await fixture.runtime.shutdown()
        }
    }

    @Test
    func cancellingATaskLessChildRemovesItsDelegatedSessionRegistration() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedLifecycleFixture(workingDirectory: workingDirectory)
            let childIDs = try await createTaskLessLifecycleChildren(
                named: ["worker"],
                in: fixture
            )
            let childID = try #require(childIDs.first)
            #expect(await fixture.orchestrator.delegatedSessionIDs == [childID.delegatedLifecycleSessionID])

            await fixture.runtime.recordCancellation(agentID: childID)

            #expect(await fixture.orchestrator.delegatedSessionIDs.isEmpty)
            #expect(await fixture.backend.shutdownCount() == 1)

            await fixture.runtime.shutdown()
        }
    }

    @Test
    func aFailedTaskLessChildStaysRegisteredUntilItIsClosed() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let fixture = await makeDelegatedLifecycleFixture(workingDirectory: workingDirectory)
            let childIDs = try await createTaskLessLifecycleChildren(
                named: ["worker"],
                in: fixture
            )
            let childID = try #require(childIDs.first)
            let sessionID = childID.delegatedLifecycleSessionID

            await fixture.runtime.recordFailure(
                DirectSubAgentRuntimeError.agentNotFound("intentional failure"),
                agentID: childID
            )

            // The failed agent keeps its backend and can be woken by
            // `agent.message`, so its session is still delegated.
            #expect(await fixture.runtime.snapshots().first?.status == .failed)
            #expect(await fixture.backend.shutdownCount() == 0)
            #expect(await fixture.orchestrator.delegatedSessionIDs == [sessionID])
            await expectPrivateTaskGraphDenied(
                on: fixture.orchestrator,
                sessionID: sessionID
            )

            _ = try await fixture.runtime.closeAgent(arguments: ["id": .string(childID)])

            #expect(await fixture.orchestrator.delegatedSessionIDs.isEmpty)

            await fixture.runtime.shutdown()
        }
    }
}

// The registration marks a session as delegated for the whole life of its
// backend, so every exit unregisters it only after `backend.shutdown()`: while
// the backend is still running, the session must not behave as a root. Each
// test reads, at the moment the backend receives `shutdown()`, the sessions the
// orchestrator still holds as delegated.
extension DirectSubAgentRuntimeTests {
    @Test
    func closingATaskLessChildUnregistersItsDelegatedSessionOnlyAfterTheBackendShutdown() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let observer = DelegatedShutdownObserver()
            let fixture = await makeDelegatedLifecycleFixture(
                workingDirectory: workingDirectory,
                observingShutdownWith: observer
            )
            let childIDs = try await createTaskLessLifecycleChildren(
                named: ["worker"],
                in: fixture
            )
            let childID = try #require(childIDs.first)

            _ = try await fixture.runtime.closeAgent(arguments: ["id": .string(childID)])

            let registeredAtShutdown = await observer.registeredAtShutdown
            #expect(registeredAtShutdown == [[childID.delegatedLifecycleSessionID]])
            #expect(await fixture.orchestrator.delegatedSessionIDs.isEmpty)

            await fixture.runtime.shutdown()
        }
    }

    @Test
    func interruptingARootSessionUnregistersEachDelegatedSessionOnlyAfterItsBackendShutdown() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let observer = DelegatedShutdownObserver()
            let fixture = await makeDelegatedLifecycleFixture(
                workingDirectory: workingDirectory,
                observingShutdownWith: observer
            )
            let childIDs = try await createTaskLessLifecycleChildren(
                named: ["first", "second"],
                in: fixture
            )

            let interrupted = await fixture.runtime.interruptAgents(rootSessionID: "root")

            #expect(interrupted == childIDs.count)
            let registeredAtShutdown = await observer.registeredAtShutdown
            expectEachShutdownFoundItsSessionRegistered(
                registeredAtShutdown,
                sessionIDs: Set(childIDs.map(\.delegatedLifecycleSessionID))
            )
            #expect(await fixture.orchestrator.delegatedSessionIDs.isEmpty)

            await fixture.runtime.shutdown()
        }
    }

    @Test
    func shuttingDownTheRuntimeUnregistersEachDelegatedSessionOnlyAfterItsBackendShutdown() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let observer = DelegatedShutdownObserver()
            let fixture = await makeDelegatedLifecycleFixture(
                workingDirectory: workingDirectory,
                observingShutdownWith: observer
            )
            let childIDs = try await createTaskLessLifecycleChildren(
                named: ["first", "second"],
                in: fixture
            )

            await fixture.runtime.shutdown()

            let registeredAtShutdown = await observer.registeredAtShutdown
            expectEachShutdownFoundItsSessionRegistered(
                registeredAtShutdown,
                sessionIDs: Set(childIDs.map(\.delegatedLifecycleSessionID))
            )
            #expect(await fixture.orchestrator.delegatedSessionIDs.isEmpty)
        }
    }

    @Test
    func aRolledBackBatchUnregistersEachDelegatedSessionOnlyAfterItsBackendShutdown() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let observer = DelegatedShutdownObserver()
            let fixture = await makeDelegatedLifecycleFixture(
                workingDirectory: workingDirectory,
                observingShutdownWith: observer
            )
            // Same setup as `aBatchRejectedAfterTheRegistrationLeavesNoDelegatedSessionRegistered`:
            // both children are registered as delegated before the room rejects
            // the second one and the batch rolls back.
            try await leaveOneSharedChatSeatFree(in: fixture.runtime)

            await expectBatchRejectedByTheParticipantLimit(
                on: fixture,
                arguments: delegatedLifecycleBatchArguments(named: ["first", "second"])
            )

            let registeredAtShutdown = await observer.registeredAtShutdown
            #expect(registeredAtShutdown.count == 2)
            #expect(registeredAtShutdown.first?.count == 2)
            expectEachShutdownFoundItsSessionRegistered(
                registeredAtShutdown,
                sessionIDs: registeredAtShutdown.first ?? []
            )
            #expect(await fixture.orchestrator.delegatedSessionIDs.isEmpty)

            await fixture.runtime.shutdown()
        }
    }

    @Test
    func cancellingATaskLessChildUnregistersItsDelegatedSessionOnlyAfterTheBackendShutdown() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let observer = DelegatedShutdownObserver()
            let fixture = await makeDelegatedLifecycleFixture(
                workingDirectory: workingDirectory,
                observingShutdownWith: observer
            )
            let childIDs = try await createTaskLessLifecycleChildren(
                named: ["worker"],
                in: fixture
            )
            let childID = try #require(childIDs.first)

            await fixture.runtime.recordCancellation(agentID: childID)

            let registeredAtShutdown = await observer.registeredAtShutdown
            #expect(registeredAtShutdown == [[childID.delegatedLifecycleSessionID]])
            #expect(await fixture.orchestrator.delegatedSessionIDs.isEmpty)

            await fixture.runtime.shutdown()
        }
    }
}

/// Records the delegated sessions the orchestrator holds each time the backend
/// of a fixture receives `shutdown()`, in call order.
private actor DelegatedShutdownObserver {
    private(set) var registeredAtShutdown: [Set<String>] = []

    func record(_ sessionIDs: Set<String>) {
        registeredAtShutdown.append(sessionIDs)
    }
}

/// Checks that each of the sequential backend shutdowns found its session still
/// registered: the first one finds all `sessionIDs`, and each later one finds
/// one session fewer, the previous one having been unregistered after its own
/// shutdown. Unregistering before the shutdown makes the first one find one
/// session fewer, and a lone session find none.
private func expectEachShutdownFoundItsSessionRegistered(
    _ registeredAtShutdown: [Set<String>],
    sessionIDs: Set<String>,
    sourceLocation: SourceLocation = #_sourceLocation
) {
    #expect(
        registeredAtShutdown.count == sessionIDs.count,
        sourceLocation: sourceLocation
    )
    #expect(
        registeredAtShutdown.map(\.count) == Array((1...max(sessionIDs.count, 1)).reversed()),
        sourceLocation: sourceLocation
    )
    #expect(registeredAtShutdown.first == sessionIDs, sourceLocation: sourceLocation)
    for registered in registeredAtShutdown {
        #expect(registered.isSubset(of: sessionIDs), sourceLocation: sourceLocation)
    }
}

/// An orchestrator shared with a runtime whose children all use one capturing
/// backend, so `shutdownCount()` counts the backends shut down, and the
/// working directory the children are created in.
private struct DelegatedLifecycleFixture {
    let orchestrator: SessionTaskOrchestrator
    let backend: CapturingSubAgentRuntimeBackend
    let runtime: DirectSubAgentRuntime
    let workingDirectory: URL
}

private func makeDelegatedLifecycleFixture(
    workingDirectory: URL,
    observingShutdownWith observer: DelegatedShutdownObserver? = nil
) async -> DelegatedLifecycleFixture {
    let orchestrator = SessionTaskOrchestrator()
    var onShutdown: (@Sendable () async -> Void)?
    if let observer {
        onShutdown = {
            await observer.record(await orchestrator.delegatedSessionIDs)
        }
    }
    let backend = CapturingSubAgentRuntimeBackend(onShutdown: onShutdown)
    let runtime = makeDirectSubAgentRuntime(backend: backend)
    await runtime.installTaskOrchestrator(orchestrator)
    return DelegatedLifecycleFixture(
        orchestrator: orchestrator,
        backend: backend,
        runtime: runtime,
        workingDirectory: workingDirectory
    )
}

/// A coordinator grant without the task workflow tools: a taskless batch of
/// several children is then allowed (with them it is limited to one child).
private let delegatedLifecycleCoordinatorGrant: Set<String> = delegatedSurfaceAgentToolNames

/// An `agent.create` batch of children without a task, one per name; the
/// children named in `prompts` also get that prompt.
private func delegatedLifecycleBatchArguments(
    named names: [String],
    prompts: [String: String] = [:]
) -> [String: JSONValue] {
    [
        "agents": .array(
            names.map { name in
                var item: [String: JSONValue] = [
                    "name": .string(name),
                    "profile": .string("Developer"),
                ]
                if let prompt = prompts[name] {
                    item["prompt"] = .string(prompt)
                }
                return .object(item)
            }
        ),
    ]
}

/// Creates one child without a task per name, in one batch, and returns the IDs
/// of the agents that batch added.
private func createTaskLessLifecycleChildren(
    named names: [String],
    in fixture: DelegatedLifecycleFixture,
    rootSessionID: String = "root"
) async throws -> [String] {
    let runtime = fixture.runtime
    let existingIDs = Set(await runtime.snapshots().map(\.id))
    _ = try await runtime.createAgents(
        arguments: delegatedLifecycleBatchArguments(named: names),
        workingDirectory: fixture.workingDirectory,
        parentAllowedToolNames: delegatedLifecycleCoordinatorGrant,
        rootSessionID: rootSessionID
    )
    return await runtime.snapshots()
        .filter { $0.rootSessionID == rootSessionID && !existingIDs.contains($0.id) }
        .map(\.id)
}

/// Fills the shared-chat room of the root session up to one free seat: the
/// first child of a batch takes it, and the second one is registered as
/// delegated before the room rejects it.
private func leaveOneSharedChatSeatFree(
    in runtime: DirectSubAgentRuntime,
    roomID: String = "root"
) async throws {
    _ = try await runtime.sharedChat.registerCoordinator(roomID: roomID)
    for index in 0..<(AgentSharedChat.maximumParticipantsPerRoom - 2) {
        _ = try await runtime.sharedChat.registerAgent(
            id: "filler-\(index)",
            name: "filler-\(index)",
            roomID: roomID
        )
    }
}

/// Creates `arguments` as a batch of the fixture's root session and checks
/// that the shared-chat room rejects it at the participant limit.
private func expectBatchRejectedByTheParticipantLimit(
    on fixture: DelegatedLifecycleFixture,
    arguments: [String: JSONValue],
    sourceLocation: SourceLocation = #_sourceLocation
) async {
    do {
        _ = try await fixture.runtime.createAgents(
            arguments: arguments,
            workingDirectory: fixture.workingDirectory,
            parentAllowedToolNames: delegatedLifecycleCoordinatorGrant,
            rootSessionID: "root"
        )
        Issue.record(
            "The batch was created beyond the shared-chat participant limit",
            sourceLocation: sourceLocation
        )
    } catch AgentSharedChat.Error.roomParticipantLimitExceeded {
        // Expected: the second child is rejected after its registration.
    } catch {
        Issue.record(
            "The batch failed with \(error) instead of the participant limit",
            sourceLocation: sourceLocation
        )
    }
}

/// Checks that a session cannot create a task graph of its own: the
/// orchestrator refuses with `permissionDenied` and creates no state for it.
private func expectPrivateTaskGraphDenied(
    on orchestrator: SessionTaskOrchestrator,
    sessionID: String,
    sourceLocation: SourceLocation = #_sourceLocation
) async {
    do {
        _ = try await orchestrator.createTasks(
            sessionID: sessionID,
            tasks: [TaskDefinition(id: "private", title: "Private graph")]
        )
        Issue.record(
            "\(sessionID) created a task graph of its own",
            sourceLocation: sourceLocation
        )
    } catch SessionTaskOrchestratorError.permissionDenied(_) {
        // Expected: a delegated session never mutates the task graph.
    } catch {
        Issue.record(
            "\(sessionID) failed with \(error) instead of permissionDenied",
            sourceLocation: sourceLocation
        )
    }
    #expect(
        await orchestrator.sessionStates[sessionID] == nil,
        "\(sessionID) left task graph state behind",
        sourceLocation: sourceLocation
    )
}

extension SessionTaskOrchestrator {
    fileprivate var delegatedSessionIDs: Set<String> {
        Set(delegatedSessions.keys)
    }
}

extension String {
    /// The backend session ID of the delegated agent with this ID.
    fileprivate var delegatedLifecycleSessionID: String {
        "\(self)_session"
    }
}
