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
}

extension TaskGraphSnapshot {
    var hasActiveAttempt: Bool { tasks.contains { $0.activeAttemptID != nil } }
}
