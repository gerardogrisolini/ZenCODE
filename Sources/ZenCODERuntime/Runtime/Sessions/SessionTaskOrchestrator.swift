//
//  SessionTaskOrchestrator.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore

/// One unapproved plan and the task definitions it materializes into when
/// saved as a non-current draft graph.
public struct SavedPlanDraft: Sendable, Equatable {
    public let savedPlan: TaskGraphSavedPlan
    public let tasks: [TaskDefinition]

    public init(savedPlan: TaskGraphSavedPlan, tasks: [TaskDefinition]) {
        self.savedPlan = savedPlan
        self.tasks = tasks
    }
}

public actor SessionTaskOrchestrator {
    public struct Limits: Equatable, Sendable {
        public var maximumTasksPerGraph: Int
        public var maximumIDLength: Int
        public var maximumDetailsLength: Int
        public var maximumAcceptanceCriterionLength: Int
        public var maximumAttemptOutputLength: Int
        public var maximumAttemptsPerTask: Int
        public var maximumGraphDepth: Int

        public init(
            maximumTasksPerGraph: Int = 256,
            maximumIDLength: Int = 128,
            maximumDetailsLength: Int = 16_384,
            maximumAcceptanceCriterionLength: Int = 2_048,
            maximumAttemptOutputLength: Int = 64 * 1_024,
            maximumAttemptsPerTask: Int = 32,
            maximumGraphDepth: Int = 64
        ) {
            self.maximumTasksPerGraph = maximumTasksPerGraph
            self.maximumIDLength = maximumIDLength
            self.maximumDetailsLength = maximumDetailsLength
            self.maximumAcceptanceCriterionLength = maximumAcceptanceCriterionLength
            self.maximumAttemptOutputLength = maximumAttemptOutputLength
            self.maximumAttemptsPerTask = maximumAttemptsPerTask
            self.maximumGraphDepth = maximumGraphDepth
        }
    }

    struct SessionState: Sendable {
        var currentGraphID: String?
        var graphs: [String: TaskGraphSnapshot]

        static let empty = SessionState(currentGraphID: nil, graphs: [:])

        /// The current non-terminal workflow graph (if it is not `graphID`),
        /// which no other graph may displace.
        func blockingWorkflowGraphID(otherThan graphID: String) -> String? {
            guard let currentGraphID, currentGraphID != graphID,
                  let current = graphs[currentGraphID],
                  current.source.isWorkflow, !current.state.isTerminal else { return nil }
            return currentGraphID
        }

        /// Archives the current graph before another becomes current; a graph
        /// with a live attempt cannot be superseded.
        mutating func archiveCurrentGraph(except graphID: String, at now: Date) throws {
            guard let previousID = currentGraphID,
                  previousID != graphID,
                  var previous = graphs[previousID],
                  previous.state != .archived else { return }
            guard !previous.hasActiveAttempt else {
                throw SessionTaskOrchestratorError.graphNotMutable(previousID)
            }
            previous.state = .archived
            previous.revision += 1
            previous.updatedAt = now
            graphs[previousID] = previous
        }
    }

    /// A delegated sub-agent session that has no task execution scope. The
    /// registry is in-memory only and never enters a persisted checkpoint.
    ///
    /// A session with a `coordinatorReservationID` is the delegated
    /// coordinator of its root session (see
    /// ``reserveDelegatedCoordinator(rootSessionID:executionSessionID:)``): it
    /// owns the root task graph, while the root only supervises. Without one
    /// it is a child without a task, which can never mutate the task graph.
    ///
    /// The coordinator role depends only on this registration, never on the
    /// reservation it records: that reservation is excluded from every
    /// taskless-delegation check (see
    /// ``tasklessDelegationReservations(excludingDelegatedCoordinatorOf:)``),
    /// so the runtime may release it at the end of a turn without effect. Only
    /// ``unregisterDelegatedSession(executionSessionID:)`` (or discarding the
    /// root) ends the role and gives the task graph back to the root.
    struct DelegatedSession: Sendable {
        let rootSessionID: String
        let coordinatorReservationID: UUID?

        init(rootSessionID: String, coordinatorReservationID: UUID? = nil) {
            self.rootSessionID = rootSessionID
            self.coordinatorReservationID = coordinatorReservationID
        }
    }

    public let limits: Limits
    let store: SessionTaskGraphStore?
    var sessionStates: [String: SessionState] = [:]
    var workingDirectories: [String: URL] = [:]
    var persistedCheckpoints: [String: SessionTaskGraphCheckpoint] = [:]
    var restoredSessionIDs = Set<String>()
    var executionScopes: [String: TaskExecutionScope] = [:]
    var delegatedSessions: [String: DelegatedSession] = [:]
    var tasklessDelegationReservations: [String: Set<UUID>] = [:]
    var eventContinuations: [String: [UUID: AsyncStream<TaskGraphEvent>.Continuation]] = [:]

    public init(
        limits: Limits = Limits(),
        store: SessionTaskGraphStore? = nil
    ) {
        self.limits = limits
        self.store = store
    }

    public func registerSession(
        id rawSessionID: String,
        workingDirectory: URL,
        restoreIfAvailable: Bool = true
    ) throws {
        let sessionID = try normalizedSessionID(rawSessionID)
        let workingDirectory = workingDirectory.standardizedFileURL
        if let existingWorkingDirectory = workingDirectories[sessionID],
           existingWorkingDirectory != workingDirectory {
            throw SessionTaskOrchestratorError.invalidSnapshot(
                "session \(sessionID) is already registered for \(existingWorkingDirectory.path), not \(workingDirectory.path)"
            )
        }
        workingDirectories[sessionID] = workingDirectory

        guard restoreIfAvailable,
              !restoredSessionIDs.contains(sessionID) else {
            return
        }
        guard sessionStates[sessionID] == nil,
              let store else {
            restoredSessionIDs.insert(sessionID)
            return
        }

        do {
            if let checkpoint = try store.load(
                sessionID: sessionID,
                workingDirectory: workingDirectory
            ) {
                persistedCheckpoints[sessionID] = checkpoint
                try restoreCheckpoint(
                    checkpoint,
                    interruptActiveAttempts: true,
                    persist: true
                )
            } else {
                // No checkpoint on disk (e.g. a discarded session re-registered in
                // this process): keep the CAS precondition in sync with disk.
                persistedCheckpoints.removeValue(forKey: sessionID)
            }
            restoredSessionIDs.insert(sessionID)
        } catch {
            restoredSessionIDs.remove(sessionID)
            throw error
        }
    }

    public func graphSnapshot(
        sessionID rawSessionID: String,
        graphID: String? = nil
    ) throws -> TaskGraphSnapshot? {
        let sessionID = try resolvedRootSessionID(rawSessionID)
        guard let state = sessionStates[sessionID] else {
            return nil
        }
        let resolvedGraphID = graphID?.nilIfBlank ?? state.currentGraphID
        guard let resolvedGraphID else {
            return nil
        }
        return state.graphs[resolvedGraphID]
    }

    public func graphSnapshots(sessionID rawSessionID: String) throws -> [TaskGraphSnapshot] {
        let sessionID = try resolvedRootSessionID(rawSessionID)
        return sessionStates[sessionID]?.graphs.values.sorted(by: Self.graphSortOrder) ?? []
    }

    /// Atomically verifies that a taskless delegation can begin and leases it,
    /// preventing a graph from becoming active until it finishes or closes; this
    /// closes the gap between checking graph state and creating an agent in
    /// another actor.
    func reserveTasklessDelegations(
        sessionID rawSessionID: String,
        count: Int,
        requiresExclusiveAccess: Bool
    ) throws -> [UUID] {
        let sessionID = try requireRootAccess(rawSessionID)
        // The delegated coordinator's own reservation never conflicts with the
        // taskless sub-agents it creates.
        let existingReservations = tasklessDelegationReservations(
            excludingDelegatedCoordinatorOf: sessionID
        )
        if let activeGraphID = sessionStates[sessionID]?.graphs.values
            .first(where: { $0.state == .active })?.id {
            throw SessionTaskOrchestratorError.tasklessDelegationRequiresTaskID(activeGraphID)
        }
        guard count >= 0 else {
            throw SessionTaskOrchestratorError.invalidSnapshot("Taskless delegation reservation count cannot be negative.")
        }
        if requiresExclusiveAccess {
            guard existingReservations.isEmpty, count == 1 else {
                throw SessionTaskOrchestratorError.tasklessDelegationConflict
            }
        }

        let reservationIDs = (0..<count).map { _ in UUID() }
        if !reservationIDs.isEmpty {
            tasklessDelegationReservations[sessionID, default: []]
                .formUnion(reservationIDs)
        }
        return reservationIDs
    }

    /// Releases a taskless delegation reservation. A supervised root session
    /// may still call it: the runtime releases the reservations of the
    /// sub-agents it closes with the root session ID.
    func releaseTasklessDelegationReservation(
        sessionID rawSessionID: String,
        reservationID: UUID
    ) throws {
        let sessionID = try requireOwnerAccess(rawSessionID)
        removeTasklessDelegationReservation(reservationID, rootSessionID: sessionID)
    }

    func removeTasklessDelegationReservation(_ reservationID: UUID, rootSessionID: String) {
        guard var reservations = tasklessDelegationReservations[rootSessionID] else {
            return
        }
        reservations.remove(reservationID)
        if reservations.isEmpty {
            tasklessDelegationReservations.removeValue(forKey: rootSessionID)
        } else {
            tasklessDelegationReservations[rootSessionID] = reservations
        }
    }

    /// Atomically reserves the delegated coordinator of a root session: the
    /// session `executionSessionID` will own the root task graph, and the root
    /// will only supervise until
    /// ``unregisterDelegatedSession(executionSessionID:)`` removes it.
    ///
    /// The checks run in this order: the root must not be a delegated session
    /// (scoped or not), must not already have a delegated coordinator;
    /// `executionSessionID` must not already be registered as delegated, have
    /// an execution scope, or have task-graph state of its own; the root must
    /// have no non-terminal `/goal` workflow graph, which the root session
    /// drives, no graph with an active attempt, whose agent or direct work
    /// belongs to the root, and no other taskless delegation reservation.
    /// Every refusal is `permissionDenied`. An active graph, or a current
    /// graph that is not terminal, does not stop the reservation: the
    /// delegated coordinator takes it over, since its session resolves to the
    /// root's graphs. On success a taskless delegation reservation is inserted
    /// for the root and the session is registered as delegated with that
    /// reservation ID, which is returned. The registry is in-memory only.
    ///
    /// The reservation is kept as prescribed, but the role depends only on
    /// the registration (see ``DelegatedSession``): the reservation is
    /// excluded from every check, and its release by the runtime at the end
    /// of a turn has no effect.
    func reserveDelegatedCoordinator(
        rootSessionID rawRootSessionID: String,
        executionSessionID rawExecutionSessionID: String
    ) throws -> UUID {
        let rootSessionID = try normalizedSessionID(rawRootSessionID)
        let executionSessionID = try normalizedSessionID(rawExecutionSessionID)
        guard executionSessionID != rootSessionID else {
            throw SessionTaskOrchestratorError.permissionDenied(
                "A delegated coordinator session must differ from its root session."
            )
        }
        guard executionScopes[rootSessionID] == nil,
              delegatedSessions[rootSessionID] == nil else {
            throw SessionTaskOrchestratorError.permissionDenied(
                "Session '\(rootSessionID)' is a delegated sub-agent session and cannot create a delegated coordinator. Only the root session can delegate coordination of its task graph."
            )
        }
        if let coordinatorSessionID = delegatedCoordinatorSessionID(forRootSessionID: rootSessionID) {
            throw SessionTaskOrchestratorError.permissionDenied(
                "Session '\(rootSessionID)' already has delegated coordinator session '\(coordinatorSessionID)'. Close it with agent.close before creating another delegated coordinator."
            )
        }
        try requireNoDelegatedRegistrationConflict(
            executionSessionID: executionSessionID,
            refusing: [.delegatedCoordinator, .delegatedSession, .executionScope, .ownTaskGraphState]
        )
        // Sorted, so that the graph a refusal names does not depend on the
        // order of the dictionary.
        let graphs = sessionStates[rootSessionID]?.graphs.values
            .sorted(by: Self.graphSortOrder) ?? []
        if let workflowGraph = graphs.first(where: {
            $0.source.isWorkflow && !$0.state.isTerminal
        }) {
            throw SessionTaskOrchestratorError.permissionDenied(
                "Task graph '\(workflowGraph.id)' is the /goal workflow, which the root session drives. Complete, cancel, or archive it before creating a delegated coordinator."
            )
        }
        if let busyGraph = graphs.first(where: \.hasActiveAttempt) {
            throw SessionTaskOrchestratorError.permissionDenied(
                "Task graph '\(busyGraph.id)' has a task attempt in progress. Let it finish, or close its sub-agent with agent.close, before creating a delegated coordinator, which takes the task graph over."
            )
        }
        if let reservations = tasklessDelegationReservations[rootSessionID],
           !reservations.isEmpty {
            throw SessionTaskOrchestratorError.permissionDenied(
                "Session '\(rootSessionID)' has \(reservations.count) taskless sub-agent(s) still open. Close them with agent.close before creating a delegated coordinator."
            )
        }

        let reservationID = UUID()
        tasklessDelegationReservations[rootSessionID, default: []].insert(reservationID)
        delegatedSessions[executionSessionID] = DelegatedSession(
            rootSessionID: rootSessionID,
            coordinatorReservationID: reservationID
        )
        return reservationID
    }

    /// The session ID of the delegated coordinator that owns the task graph of
    /// `rootSessionID`, or `nil` when the root owns it.
    public func delegatedCoordinatorSessionID(forRootSessionID rawRootSessionID: String) -> String? {
        guard let rootSessionID = rawRootSessionID.nilIfBlank else { return nil }
        return delegatedCoordinator(forRootSessionID: rootSessionID)?.sessionID
    }

    public func registeredSessionIDs() -> [String] {
        Array(Set(sessionStates.keys).union(workingDirectories.keys)).sorted()
    }

    @discardableResult
    public func createGraph(
        sessionID rawSessionID: String,
        id rawGraphID: String,
        source: TaskGraphSource,
        state graphState: TaskGraphState = .draft,
        tasks definitions: [TaskDefinition],
        makeCurrent: Bool = true,
        archivePreviousCurrent: Bool = true,
        originalGoal: String? = nil
    ) throws -> TaskGraphSnapshot {
        let sessionID = try requireRootAccess(rawSessionID)
        if graphState == .active {
            try requireNoTasklessDelegations(sessionID: sessionID)
        }
        let graphID = try normalizedGraphID(rawGraphID)
        var sessionState = sessionStates[sessionID] ?? .empty
        guard sessionState.graphs[graphID] == nil else {
            throw SessionTaskOrchestratorError.graphAlreadyExists(graphID)
        }
        if makeCurrent, let blocking = sessionState.blockingWorkflowGraphID(otherThan: graphID) {
            throw SessionTaskOrchestratorError.graphNotMutable(blocking)
        }

        let now = Date()
        let records = try makeTaskRecords(definitions, existingTasks: [], now: now)
        var graph = TaskGraphSnapshot(
            id: graphID,
            source: source,
            state: graphState,
            tasks: records,
            workflow: originalGoal.map { TaskGraphWorkflow(originalGoal: $0) },
            createdAt: now,
            updatedAt: now
        )
        try validate(graph)

        if makeCurrent {
            if archivePreviousCurrent {
                try sessionState.archiveCurrentGraph(except: graphID, at: now)
            }
            sessionState.currentGraphID = graphID
        }
        updateGraphCompletion(&graph, at: now)
        sessionState.graphs[graphID] = graph
        try commit(sessionID: sessionID, state: sessionState, eventKind: .created, graphID: graphID)
        return graph
    }

    @discardableResult
    public func createTasks(
        sessionID rawSessionID: String,
        graphID rawGraphID: String? = nil,
        source: TaskGraphSource = .manual,
        initialGraphState: TaskGraphState = .active,
        tasks definitions: [TaskDefinition]
    ) throws -> TaskGraphSnapshot {
        let sessionID = try requireRootAccess(rawSessionID)
        var sessionState = sessionStates[sessionID] ?? .empty
        let now = Date()

        let requestedGraphID = rawGraphID?.nilIfBlank
        if let requestedGraphID,
           let blocking = sessionState.blockingWorkflowGraphID(otherThan: requestedGraphID) {
            throw SessionTaskOrchestratorError.graphNotMutable(blocking)
        }
        let graphID: String
        if let requestedGraphID {
            graphID = try normalizedGraphID(requestedGraphID)
        } else if let currentGraphID = sessionState.currentGraphID,
                  let current = sessionState.graphs[currentGraphID],
                  !current.state.isTerminal {
            graphID = currentGraphID
        } else {
            graphID = "tasks_\(UUID().uuidString.lowercased())"
        }

        if sessionState.graphs[graphID] == nil, initialGraphState == .active {
            try requireNoTasklessDelegations(sessionID: sessionID)
        }

        var graph: TaskGraphSnapshot
        if let existing = sessionState.graphs[graphID] {
            guard existing.state == .draft || existing.state == .active else {
                throw SessionTaskOrchestratorError.graphNotMutable(graphID)
            }
            graph = existing
        } else {
            try sessionState.archiveCurrentGraph(except: graphID, at: now)
            graph = TaskGraphSnapshot(
                id: graphID,
                source: source,
                state: initialGraphState,
                tasks: [],
                createdAt: now,
                updatedAt: now
            )
            sessionState.currentGraphID = graphID
        }

        let additions = try makeTaskRecords(
            definitions,
            existingTasks: graph.tasks,
            now: now
        )
        graph.tasks.append(contentsOf: additions)
        touchGraph(&graph, at: now)
        try validate(graph)
        updateGraphCompletion(&graph, at: now)
        sessionState.graphs[graphID] = graph
        try commit(sessionID: sessionID, state: sessionState, eventKind: .updated, graphID: graphID)
        return graph
    }

    @discardableResult
    public func activateGraph(
        id graphID: String,
        sessionID rawSessionID: String
    ) throws -> TaskGraphSnapshot {
        let sessionID = try requireRootAccess(rawSessionID)
        try requireNoTasklessDelegations(sessionID: sessionID)
        guard var sessionState = sessionStates[sessionID],
              var graph = sessionState.graphs[graphID] else {
            throw SessionTaskOrchestratorError.graphNotFound(graphID)
        }
        guard graph.state == .draft || graph.state == .active else {
            throw SessionTaskOrchestratorError.graphNotMutable(graphID)
        }
        if let blocking = sessionState.blockingWorkflowGraphID(otherThan: graphID) {
            throw SessionTaskOrchestratorError.graphNotMutable(blocking)
        }

        let now = Date()
        for otherID in sessionState.graphs.keys where otherID != graphID {
            guard let other = sessionState.graphs[otherID],
                  other.state == .active else { continue }
            guard !other.source.isWorkflow
                || other.state.isTerminal else {
                throw SessionTaskOrchestratorError.graphNotMutable(otherID)
            }
            guard !other.hasActiveAttempt else {
                throw SessionTaskOrchestratorError.graphNotMutable(otherID)
            }
        }
        for otherID in sessionState.graphs.keys where otherID != graphID {
            guard var other = sessionState.graphs[otherID],
                  other.state == .active else { continue }
            other.state = .archived
            touchGraph(&other, at: now)
            sessionState.graphs[otherID] = other
        }
        graph.state = .active
        touchGraph(&graph, at: now)
        sessionState.currentGraphID = graphID
        sessionState.graphs[graphID] = graph
        try commit(sessionID: sessionID, state: sessionState, eventKind: .activated, graphID: graphID)
        return graph
    }

    @discardableResult
    public func archiveGraph(
        id graphID: String,
        sessionID rawSessionID: String
    ) throws -> TaskGraphSnapshot {
        let sessionID = try requireRootAccess(rawSessionID)
        guard var sessionState = sessionStates[sessionID],
              var graph = sessionState.graphs[graphID] else {
            throw SessionTaskOrchestratorError.graphNotFound(graphID)
        }
        guard !graph.hasActiveAttempt else {
            throw SessionTaskOrchestratorError.graphNotMutable(graphID)
        }
        graph.state = .archived
        touchGraph(&graph, at: Date())
        sessionState.graphs[graphID] = graph
        if sessionState.currentGraphID == graphID {
            sessionState.currentGraphID = nil
        }
        try commit(sessionID: sessionID, state: sessionState, eventKind: .archived, graphID: graphID)
        return graph
    }

    /// Removes a task graph entirely from the session so it can be recreated with
    /// the same id (unlike ``archiveGraph`` which preserves it in an archived state).
    /// Used when a draft plan changes and its task graph must be rebuilt at approval.
    @discardableResult
    public func removeGraph(
        id graphID: String,
        sessionID rawSessionID: String
    ) throws -> TaskGraphSnapshot {
        let sessionID = try requireRootAccess(rawSessionID)
        guard var sessionState = sessionStates[sessionID],
              let graph = sessionState.graphs[graphID] else {
            throw SessionTaskOrchestratorError.graphNotFound(graphID)
        }
        guard !graph.hasActiveAttempt else {
            throw SessionTaskOrchestratorError.graphNotMutable(graphID)
        }
        sessionState.graphs[graphID] = nil
        if sessionState.currentGraphID == graphID {
            sessionState.currentGraphID = nil
        }
        try commit(sessionID: sessionID, state: sessionState, eventKind: .archived, graphID: graphID)
        return graph
    }

    public func clearTaskGraphs(sessionID rawSessionID: String) throws {
        let sessionID = try requireRootAccess(rawSessionID)
        guard !(sessionStates[sessionID]?.graphs.values.contains(where: \.hasActiveAttempt) ?? false) else {
            throw SessionTaskOrchestratorError.permissionDenied("Cannot clear task graphs while execution attempts are active.")
        }
        try commit(sessionID: sessionID, state: .empty, eventKind: .cleared, graphID: nil)
    }

    /// Discards the state of the root session `rawSessionID`: its task graphs,
    /// its checkpoint (when `deleteCheckpoint` is `true`), and its pending
    /// taskless-delegation reservations; its event streams are finished. It
    /// also removes the execution scopes and the delegated-session
    /// registrations rooted in the session, its delegated coordinator and the
    /// coordinator's reservation included.
    ///
    /// The caller must first interrupt the sub-agents of the session, as
    /// ``AgentCoreSessionRunner`` does: a sub-agent still alive when the
    /// registrations are removed would lose its delegated-session registration,
    /// and with it the refusal of task-graph mutations from its session.
    ///
    /// Discarding a delegated session itself (`rawSessionID` is the session of
    /// a delegated coordinator or of another sub-agent) removes nothing of its
    /// registration and leaves the root task graph untouched: the session owns
    /// no graph of its own, and the runtime unregisters it with
    /// ``unregisterDelegatedSession(executionSessionID:)`` only after its
    /// backend has shut down, so a delegated coordinator keeps the root
    /// supervised until then.
    public func discardSession(
        id rawSessionID: String,
        deleteCheckpoint: Bool = true
    ) throws {
        let sessionID = try normalizedSessionID(rawSessionID)
        let workingDirectory = workingDirectories[sessionID]
        if deleteCheckpoint,
           let store,
           let workingDirectory {
            _ = try store.delete(
                sessionID: sessionID,
                workingDirectory: workingDirectory
            )
        }
        sessionStates.removeValue(forKey: sessionID)
        workingDirectories.removeValue(forKey: sessionID)
        // The CAS precondition must not outlive the session: a stale entry would
        // make the next persist() fail with staleCheckpoint.
        persistedCheckpoints.removeValue(forKey: sessionID)
        restoredSessionIDs.remove(sessionID)
        executionScopes = executionScopes.filter { $0.value.rootSessionID != sessionID }
        delegatedSessions = delegatedSessions.filter { $0.value.rootSessionID != sessionID }
        tasklessDelegationReservations.removeValue(forKey: sessionID)
        emit(sessionID: sessionID, graphID: nil, revision: nil, kind: .cleared)
        finishEventStreams(sessionID: sessionID)
    }

    public func flush(sessionID rawSessionID: String? = nil) throws {
        if let rawSessionID {
            let sessionID = try resolvedRootSessionID(rawSessionID)
            guard let state = sessionStates[sessionID] else { return }
            try persist(sessionID: sessionID, state: state)
            return
        }
        for (sessionID, state) in sessionStates {
            try persist(sessionID: sessionID, state: state)
        }
    }

    /// Records the task execution scope of a task-bound sub-agent session. A
    /// delegated coordinator session passed as the scope root stands for the
    /// root it owns, and a delegated coordinator session can never receive a
    /// scope.
    public func registerExecutionScope(
        executionSessionID: String,
        scope: TaskExecutionScope
    ) throws {
        // A delegated coordinator session stands for the root it owns: the
        // scope always records the real root session.
        let (executionSessionID, rootSessionID) = try delegatedRegistrationSessionIDs(
            executionSessionID: executionSessionID,
            rootSessionID: scope.rootSessionID,
            sameSessionMessage: "A delegated execution session must differ from its root session.",
            refusing: [.delegatedCoordinator]
        )
        guard let state = sessionStates[rootSessionID],
              let graphID = scope.graphID ?? state.currentGraphID,
              let graph = state.graphs[graphID],
              let task = graph.tasks.first(where: { $0.id == scope.taskID }),
              task.activeAttemptID == scope.attemptID else {
            throw SessionTaskOrchestratorError.permissionDenied(
                "A delegated execution scope must reference an active claimed task attempt."
            )
        }
        executionScopes[executionSessionID] = TaskExecutionScope(
            rootSessionID: rootSessionID,
            graphID: graphID,
            taskID: scope.taskID,
            attemptID: scope.attemptID
        )
    }

    public func unregisterExecutionScope(executionSessionID: String) {
        executionScopes.removeValue(forKey: executionSessionID)
    }

    /// Marks a session as a delegated sub-agent session that has no task
    /// execution scope, so it can never mutate the task graph or control task
    /// lifecycle. Reads are unaffected: the session still sees no graph of its
    /// own and is not resolved to its root session. A delegated coordinator
    /// session passed as `rootSessionID` stands for the root it owns. A
    /// session that is already a delegated coordinator, has an execution
    /// scope, or has task-graph state of its own is refused; registering the
    /// same child again is allowed.
    public func registerDelegatedSession(
        executionSessionID: String,
        rootSessionID: String
    ) throws {
        let (executionSessionID, rootSessionID) = try delegatedRegistrationSessionIDs(
            executionSessionID: executionSessionID,
            rootSessionID: rootSessionID,
            sameSessionMessage: "A delegated session must differ from its root session.",
            refusing: [.delegatedCoordinator, .executionScope, .ownTaskGraphState]
        )
        delegatedSessions[executionSessionID] = DelegatedSession(rootSessionID: rootSessionID)
    }

    /// Removes a delegated session registration. For a delegated coordinator
    /// it also removes its reservation, if still present, so the root owns its
    /// task graph again. Idempotent: an unknown or blank session ID is ignored.
    public func unregisterDelegatedSession(executionSessionID: String) {
        guard let executionSessionID = executionSessionID.nilIfBlank,
              let removed = delegatedSessions.removeValue(forKey: executionSessionID) else {
            return
        }
        if let reservationID = removed.coordinatorReservationID {
            removeTasklessDelegationReservation(
                reservationID,
                rootSessionID: removed.rootSessionID
            )
        }
    }

    public func executionScope(for sessionID: String) -> TaskExecutionScope? {
        executionScopes[sessionID]
    }

    public func events(sessionID rawSessionID: String) -> AsyncStream<TaskGraphEvent> {
        // A read boundary like graphSnapshot: delegated sessions observe their
        // root graph, and the canonical key lets root discard finish every observer.
        let sessionID = (try? resolvedRootSessionID(rawSessionID))
            ?? rawSessionID.trimmingCharacters(in: .whitespacesAndNewlines)
        let observerID = UUID()
        // `makeStream` registers the continuation synchronously within the actor.
        // Observers re-read the snapshot on a debounced render, so keeping only the
        // newest pending event is correct and bounds memory under bursts.
        let (stream, continuation) = AsyncStream<TaskGraphEvent>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        eventContinuations[sessionID, default: [:]][observerID] = continuation
        // `[weak self]`: the actor owns the continuation, so a strong capture
        // would keep it alive until the consumer terminates.
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            Task(name: "SessionTaskOrchestrator.removeEventContinuation") {
                await self.removeEventContinuation(sessionID: sessionID, id: observerID)
            }
        }
        return stream
    }

    /// Terminates every active event subscription so observers stop promptly
    /// (runner shutdown path).
    public func finishEventStreams() {
        let continuations = eventContinuations
        eventContinuations.removeAll()
        for continuationsBySession in continuations.values {
            for continuation in continuationsBySession.values {
                continuation.finish()
            }
        }
    }

    /// Finishes observers of one discarded session only.
    func finishEventStreams(sessionID: String) {
        let continuations = eventContinuations.removeValue(forKey: sessionID) ?? [:]
        for continuation in continuations.values {
            continuation.finish()
        }
    }

    func removeEventContinuation(sessionID: String, id: UUID) {
        eventContinuations[sessionID]?.removeValue(forKey: id)
        if eventContinuations[sessionID]?.isEmpty == true {
            eventContinuations.removeValue(forKey: sessionID)
        }
    }
}

extension TaskGraphSnapshot {
    var hasActiveAttempt: Bool { tasks.contains { $0.activeAttemptID != nil } }
}
