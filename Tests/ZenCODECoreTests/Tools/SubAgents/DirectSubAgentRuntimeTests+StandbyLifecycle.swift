import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

extension DirectSubAgentRuntimeTests {

    @Test
    func standbyAgentIsReleasedWhenGraphCompletes() async throws {
        let backend = CapturingSubAgentRuntimeBackend(responseText: "done")
        let (orchestrator, runtime) = try await standbyRuntime(backend: backend)
        let agent = try #require(await runtime.snapshots().first)
        #expect(agent.status == .standby)
        #expect(agent.latestError == nil)

        // Task validation keeps the goal open and the agent in standby until
        // the coordinator explicitly finalizes the whole objective.
        _ = try await orchestrator.validateTaskResult(
            sessionID: "root",
            taskID: "task-a",
            succeeded: true
        )
        let ready = try #require(try await orchestrator.graphSnapshot(
            sessionID: "root",
            graphID: "workflow"
        ))
        #expect(ready.state == .active)
        #expect(await runtime.snapshots().first { $0.id == agent.id }?.status == .standby)
        let graph = try await orchestrator.updateWorkflow(
            sessionID: "root", graphID: ready.id, state: .completed,
            message: nil, expectedRevision: ready.revision
        )
        #expect(graph.state == .completed)

        // Backend shutdown is emitted only after the graph observer has released
        // the resident. It is the lifecycle edge under test, unlike a snapshot
        // poll that may run before the observer is scheduled.
        await backend.waitUntilShutdownCount(1)
        let released = try #require(await runtime.snapshots().first { $0.id == agent.id })
        #expect(released.status == .closed)
        // The normal end of the work is not a failure: the terminal paints
        // `latestError` as "❌ …", so the release must leave it empty.
        #expect(released.latestError == nil)

        await runtime.shutdown()
    }

    @Test
    func standbyAgentIsSupersededByRetry() async throws {
        let backend = CapturingSubAgentRuntimeBackend(responseText: "done")
        let (orchestrator, runtime) = try await standbyRuntime(
            backend: backend,
            workerName: "worker-1"
        )
        let firstAgent = try #require(await runtime.snapshots().first)
        #expect(firstAgent.status == .standby)

        // Fail validation, then retry.
        _ = try await orchestrator.validateTaskResult(
            sessionID: "root",
            taskID: "task-a",
            succeeded: false,
            failureReason: "validation failed"
        )
        _ = try await orchestrator.retryTask(
            sessionID: "root",
            taskID: "task-a"
        )

        // Create a new agent for the retried task.
        _ = try await runtime.createAgents(
            arguments: [
                "name": .string("worker-2"),
                "profile": .string("Developer"),
                "taskID": .string("task-a"),
            ],
            workingDirectory: URL(fileURLWithPath: "/tmp/ZenCODE-sub-agent-tests"),
            parentAllowedToolNames: nil,
            rootSessionID: "root"
        )
        await runtime.waitForDirectSubAgentTestWorkLoops()

        let agents = await runtime.snapshots()
        let firstAgentAfter = agents.first { $0.id == firstAgent.id }
        // The first agent was superseded by the retried attempt: a `.standby`
        // resident is closed immediately when a newer attempt claims its task
        // (the release path). Assert the exact terminal status, not just that it
        // left `.standby`.
        #expect(firstAgentAfter?.status == .closed)

        await runtime.shutdown()
    }

    @Test
    func releaseDuringInFlightStandbyTurnClosesAgentAtTurnEnd() async throws {
        let backend = BlockingSubAgentRuntimeBackend(responseText: "follow-up done")
        let (orchestrator, runtime) = try await standbyRuntime(backend: backend)
        let agent = try #require(await runtime.snapshots().first)
        #expect(agent.status == .standby)

        // Drive the release deterministically: stop the async graph observer so
        // only the explicit call below releases the resident.
        await runtime.removeGraphObserver(rootSessionID: "root")

        // Queue a follow-up whose backend turn blocks, so the resident is
        // `.running` while the graph becomes terminal.
        await backend.blockNextPrompt()
        try await sendCoordinatorMessage("Summarize the work", to: agent.id, in: runtime)
        await backend.waitUntilBlocked()

        // The graph completes while the standby turn is in flight.
        _ = try await orchestrator.validateTaskResult(
            sessionID: "root",
            taskID: "task-a",
            succeeded: true
        )
        let ready = try #require(try await orchestrator.graphSnapshot(
            sessionID: "root",
            graphID: "workflow"
        ))
        let graph = try await orchestrator.updateWorkflow(
            sessionID: "root", graphID: ready.id, state: .completed,
            message: nil, expectedRevision: ready.revision
        )
        #expect(graph.state == .completed)

        // Releasing terminated graphs flags the in-flight resident for release
        // (it is NOT closed mid-response). A resident remains, so this returns
        // false.
        let noMoreResidents = await runtime.releaseTerminatedStandbyGraphs(rootSessionID: "root")
        #expect(noMoreResidents == false)
        let inFlight = try #require(await runtime.snapshots().first { $0.id == agent.id })
        #expect(inFlight.status == .running)

        // When the in-flight turn lands, the flagged release is completed and the
        // agent is closed — it never returns to `.standby`.
        await backend.release()
        await backend.waitUntilShutdown()
        let released = try #require(await runtime.snapshots().first { $0.id == agent.id })
        #expect(released.status == .closed)
        // The release deferred to the end of the turn is the same normal end:
        // it reports no error either.
        #expect(released.latestError == nil)
        #expect(await backend.shutdownCount() == 1)

        await runtime.shutdown()
    }

    @Test
    func releaseKeepsTheErrorOfAFailedStandbyFollowUp() async throws {
        let backend = BlockingSubAgentRuntimeBackend(responseText: "done")
        let (orchestrator, runtime) = try await standbyRuntime(backend: backend)
        let agent = try #require(await runtime.snapshots().first)
        #expect(agent.status == .standby)
        #expect(agent.latestError == nil)

        // Drive the release deterministically: stop the async graph observer so
        // only the explicit call below releases the resident.
        await runtime.removeGraphObserver(rootSessionID: "root")

        // A follow-up turn fails: that error is real. The runtime shuts the
        // backend down once it has recorded it, which is the edge to wait for.
        await backend.failNextPrompt()
        try await sendCoordinatorMessage("Summarize the work", to: agent.id, in: runtime)
        await backend.waitUntilShutdown()
        let failed = try #require(await runtime.snapshots().first { $0.id == agent.id })
        #expect(failed.status == .failed)
        #expect(failed.latestError == StandbyFollowUpFailure().errorDescription)

        // The graph completes: releasing the failed resident closes it, but the
        // release must not replace the error it really reported.
        _ = try await orchestrator.validateTaskResult(
            sessionID: "root",
            taskID: "task-a",
            succeeded: true
        )
        let ready = try #require(try await orchestrator.graphSnapshot(
            sessionID: "root",
            graphID: "workflow"
        ))
        _ = try await orchestrator.updateWorkflow(
            sessionID: "root", graphID: ready.id, state: .completed,
            message: nil, expectedRevision: ready.revision
        )
        let noMoreResidents = await runtime.releaseTerminatedStandbyGraphs(rootSessionID: "root")
        #expect(noMoreResidents)
        let released = try #require(await runtime.snapshots().first { $0.id == agent.id })
        #expect(released.status == .closed)
        #expect(released.latestError == StandbyFollowUpFailure().errorDescription)

        await runtime.shutdown()
    }

    // Note on the git-status refresh behaviour (review #13, last bullet): that
    // predicate lives in the TerminalChat/TUI layer and is not reachable from a
    // `DirectSubAgentRuntime` unit test without driving a real TerminalChat. It
    // is intentionally not covered here to avoid a brittle, host-dependent TUI
    // test; the standby lifecycle the refresh depends on is covered above.
}

/// Sends `text` to `agentID` on the shared chat as the coordinator of
/// `rootSessionID`: the production path that wakes a delegated agent parked
/// in standby for a follow-up turn.
private func sendCoordinatorMessage(
    _ text: String,
    to agentID: String,
    in runtime: DirectSubAgentRuntime,
    rootSessionID: String = "root"
) async throws {
    let delivery = try await runtime.sharedChat.send(
        roomID: rootSessionID,
        senderID: AgentSharedChat.coordinatorID(for: rootSessionID),
        destination: .direct([agentID]),
        text: text
    )
    #expect(delivery.recipients.map(\.id) == [agentID])
}

/// The error a standby follow-up turn fails with. Its description is fixed, so
/// the test can compare the text the runtime records on every platform.
private struct StandbyFollowUpFailure: LocalizedError {
    var errorDescription: String? { "The standby follow-up failed." }
}

/// A controllable `AgentRuntimeBackend` whose `sendPrompt` suspends until
/// `release()` is called, so a standby follow-up turn can be held in flight
/// while a test mutates the task graph, or fails on demand with
/// ``StandbyFollowUpFailure``. The first turn (the task attempt) completes
/// normally because the gate is armed only after standby is reached.
private actor BlockingSubAgentRuntimeBackend: AgentRuntimeBackend {
    private let responseText: String
    private var shutdownCalls = 0
    private var sentPrompts = 0
    private var shouldBlock = false
    private var shouldFail = false
    private var released = false
    private var blocked = false
    private var continuation: CheckedContinuation<Void, Never>?
    private var blockedWaiters: [CheckedContinuation<Void, Never>] = []
    private var shutdownWaiters: [CheckedContinuation<Void, Never>] = []

    init(responseText: String = "done") {
        self.responseText = responseText
    }

    func blockNextPrompt() {
        shouldBlock = true
    }

    func failNextPrompt() {
        shouldFail = true
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }

    func waitUntilBlocked() async {
        guard !blocked else { return }
        await withCheckedContinuation { continuation in
            blockedWaiters.append(continuation)
        }
    }

    func shutdownCount() -> Int {
        shutdownCalls
    }

    func waitUntilShutdown() async {
        guard shutdownCalls == 0 else { return }
        await withCheckedContinuation { continuation in
            shutdownWaiters.append(continuation)
        }
    }

    func sentPromptCount() -> Int {
        sentPrompts
    }

    func sendPrompt(
        sessionID _: String,
        prompt _: String,
        attachments _: [AgentRuntimeAttachment],
        onEvent _: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> DirectAgentResponse {
        sentPrompts += 1
        if shouldFail {
            shouldFail = false
            throw StandbyFollowUpFailure()
        }
        if shouldBlock {
            shouldBlock = false
            // `released` guards against a `release()` that arrived before this
            // turn suspended: if so, skip the gate entirely (no deadlock).
            if !released {
                blocked = true
                let waiters = blockedWaiters
                blockedWaiters.removeAll()
                for waiter in waiters {
                    waiter.resume()
                }
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    self.continuation = continuation
                }
                blocked = false
            }
            released = false
        }
        return DirectAgentResponse(
            text: responseText,
            stopReason: "stop",
            modelID: "test-model"
        )
    }

    func createSession(
        id _: String,
        cwd _: String,
        systemPrompt _: String?,
        history _: [AgentRuntimeMessage],
        cacheKey _: String?,
        allowedToolNames _: Set<String>?,
        thinkingSelection _: AgentThinkingSelection?,
        preserveThinking _: Bool
    ) {}

    func createSessionIfNeeded(
        id _: String,
        cwd _: String,
        systemPrompt _: String?,
        history _: [AgentRuntimeMessage],
        cacheKey _: String?,
        allowedToolNames _: Set<String>?,
        thinkingSelection _: AgentThinkingSelection?,
        preserveThinking _: Bool
    ) {}

    func updateSessionOptions(
        id _: String,
        systemPrompt _: String?,
        allowedToolNames _: Set<String>?,
        thinkingSelection _: AgentThinkingSelection?,
        preserveThinking _: Bool
    ) {}

    func closeSession(id _: String) async {}

    func shutdown() async {
        shutdownCalls += 1
        let waiters = shutdownWaiters
        shutdownWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    func preloadModel(
        onEvent _: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> String {
        "test-model"
    }

    func activeToolDescriptors() async -> [DirectToolDescriptor] {
        []
    }
}

/// Starts a task-bound first turn in an active graph, without asserting its
/// outcome. Callers keep their own task/agent checks and shutdown sequence.
private func standbyRuntime(
    backend: any AgentRuntimeBackend,
    rootSessionID: String = "root",
    graphID: String = "workflow",
    source: TaskGraphSource = .workflow,
    taskID: String = "task-a",
    workerName: String = "worker",
    pendingTasks: [TaskDefinition] = []
) async throws -> (SessionTaskOrchestrator, DirectSubAgentRuntime) {
    let orchestrator = SessionTaskOrchestrator()
    _ = try await orchestrator.createGraph(
        sessionID: rootSessionID,
        id: graphID,
        source: source,
        state: .active,
        tasks: [
            TaskDefinition(
                id: taskID,
                title: "Implement",
                execution: TaskExecutionSpec(executor: .subAgent)
            )
        ] + pendingTasks
    )
    let runtime = makeDirectSubAgentRuntime(backend: backend)
    await runtime.installTaskOrchestrator(orchestrator)
    _ = try await runtime.createAgents(
        arguments: [
            "name": .string(workerName),
            "profile": .string("Developer"),
            "taskID": .string(taskID),
            "prompt": .string("Do the work"),
        ],
        workingDirectory: URL(fileURLWithPath: "/tmp/ZenCODE-sub-agent-tests"),
        parentAllowedToolNames: nil,
        rootSessionID: rootSessionID
    )
    await runtime.waitForDirectSubAgentTestWorkLoops()
    return (orchestrator, runtime)
}
