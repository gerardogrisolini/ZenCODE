//
//  SessionTaskOrchestrator+Support.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore

extension SessionTaskOrchestrator {
    func normalizedSessionID(_ rawValue: String) throws -> String {
        guard let value = rawValue.nilIfBlank else {
            throw SessionTaskOrchestratorError.invalidSessionID
        }
        return value
    }

    func normalizedGraphID(_ rawValue: String) throws -> String {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty,
              value.count <= limits.maximumIDLength else {
            throw SessionTaskOrchestratorError.invalidGraphID(rawValue)
        }
        return value
    }

    func resolvedRootSessionID(_ rawValue: String) throws -> String {
        ownerSessionID(forCaller: try normalizedSessionID(rawValue))
    }

    /// The session whose task graph a normalized caller session reads and
    /// mutates: the root of its execution scope, the root its delegated
    /// coordinator session owns, or the caller itself. A delegated child
    /// without a task resolves to itself and so sees no graph.
    func ownerSessionID(forCaller sessionID: String) -> String {
        executionScopes[sessionID]?.rootSessionID
            ?? delegatedCoordinatorRootSessionID(sessionID)
            ?? sessionID
    }

    /// The root session owned by the delegated coordinator session
    /// `sessionID`, or `nil` when the session is not a delegated coordinator.
    func delegatedCoordinatorRootSessionID(_ sessionID: String) -> String? {
        guard let delegated = delegatedSessions[sessionID],
              delegated.coordinatorReservationID != nil else {
            return nil
        }
        return delegated.rootSessionID
    }

    /// The delegated coordinator registered for `rootSessionID`, if any. The
    /// reservation in ``reserveDelegatedCoordinator(rootSessionID:executionSessionID:)``
    /// keeps at most one per root.
    func delegatedCoordinator(
        forRootSessionID rootSessionID: String
    ) -> (sessionID: String, session: DelegatedSession)? {
        guard let entry = delegatedSessions.first(where: {
            $0.value.rootSessionID == rootSessionID && $0.value.coordinatorReservationID != nil
        }) else {
            return nil
        }
        return (entry.key, entry.value)
    }

    /// The denial for a delegated sub-agent session, scoped or not, that tries
    /// to mutate the task graph or control task lifecycle.
    static var delegatedMutationDenied: SessionTaskOrchestratorError {
        .permissionDenied(
            "A delegated sub-agent cannot mutate the task graph or control task lifecycle."
        )
    }

    /// The denial for a root session whose task graph a delegated coordinator
    /// owns: the root only supervises until the coordinator is closed.
    static func supervisedRootDenied(coordinatorSessionID: String) -> SessionTaskOrchestratorError {
        .permissionDenied(
            "Delegated coordinator session '\(coordinatorSessionID)' owns this session's task graph. Close the delegated coordinator with agent.close to take the task graph back."
        )
    }

    /// The owner access of a caller session, normalized once: a delegated
    /// sub-agent session, scoped or not, is refused, a delegated coordinator
    /// session resolves to the root it owns, and any other session to itself.
    /// `supervisingCoordinatorSessionID` is the delegated coordinator that
    /// owns the task graph when the caller is that root itself (a supervised
    /// root), and `nil` otherwise.
    func ownerAccess(
        _ rawValue: String
    ) throws -> (sessionID: String, supervisingCoordinatorSessionID: String?) {
        let callerSessionID = try normalizedSessionID(rawValue)
        guard executionScopes[callerSessionID] == nil else {
            throw Self.delegatedMutationDenied
        }
        if let delegated = delegatedSessions[callerSessionID] {
            guard delegated.coordinatorReservationID != nil else {
                throw Self.delegatedMutationDenied
            }
            return (delegated.rootSessionID, nil)
        }
        return (
            callerSessionID,
            delegatedCoordinator(forRootSessionID: callerSessionID)?.sessionID
        )
    }

    /// The owner access check without the supervision denial (see
    /// ``ownerAccess(_:)``). Only
    /// ``releaseTasklessDelegationReservation(sessionID:reservationID:)`` uses
    /// it, so a supervised root keeps releasing reservations;
    /// ``savePlanDrafts(_:sessionID:)`` and
    /// ``restoreTaskGraph(_:sessionID:interruptActiveAttempts:)`` use
    /// ``ownerAccess(_:)`` with their own supervised-root rules, and
    /// everything else goes through ``requireRootAccess(_:)``.
    func requireOwnerAccess(_ rawValue: String) throws -> String {
        try ownerAccess(rawValue).sessionID
    }

    /// The owner access check for task-graph and task-lifecycle mutations:
    /// ``ownerAccess(_:)`` plus the refusal of a root session while a
    /// delegated coordinator owns its task graph.
    func requireRootAccess(_ rawValue: String) throws -> String {
        let access = try ownerAccess(rawValue)
        if let coordinatorSessionID = access.supervisingCoordinatorSessionID {
            throw Self.supervisedRootDenied(coordinatorSessionID: coordinatorSessionID)
        }
        return access.sessionID
    }

    /// What a new delegated registration of a session refuses to find already
    /// recorded for that session.
    struct DelegatedRegistrationConflicts: OptionSet {
        let rawValue: Int

        /// The session is already the delegated coordinator of a root.
        static let delegatedCoordinator = Self(rawValue: 1 << 0)
        /// The session is already registered as delegated, coordinator or not.
        static let delegatedSession = Self(rawValue: 1 << 1)
        /// The session already has a task execution scope.
        static let executionScope = Self(rawValue: 1 << 2)
        /// The session already has task-graph state of its own.
        static let ownTaskGraphState = Self(rawValue: 1 << 3)
    }

    /// Defensive guard of the delegated registrations: refuses to register
    /// the normalized `executionSessionID` when it already holds one of
    /// `conflicts`. The runtime always registers a fresh session, so these
    /// refusals only catch a misuse that would mix two roles on one session.
    func requireNoDelegatedRegistrationConflict(
        executionSessionID: String,
        refusing conflicts: DelegatedRegistrationConflicts
    ) throws {
        let reason: String
        if conflicts.contains(.delegatedCoordinator),
           delegatedSessions[executionSessionID]?.coordinatorReservationID != nil {
            reason = "is already a delegated coordinator session"
        } else if conflicts.contains(.delegatedSession),
                  delegatedSessions[executionSessionID] != nil {
            reason = "is already registered as a delegated session"
        } else if conflicts.contains(.executionScope),
                  executionScopes[executionSessionID] != nil {
            reason = "already has a task execution scope"
        } else if conflicts.contains(.ownTaskGraphState),
                  sessionStates[executionSessionID] != nil {
            reason = "has task graph state of its own"
        } else {
            return
        }
        throw SessionTaskOrchestratorError.permissionDenied(
            "Session '\(executionSessionID)' \(reason), so it cannot be registered as a delegated session."
        )
    }

    /// The normalized sessions of a delegated registration
    /// (``registerDelegatedSession(executionSessionID:rootSessionID:)`` and
    /// ``registerExecutionScope(executionSessionID:scope:)``): a delegated
    /// coordinator session given as root stands for the real root it owns.
    /// Refuses, in this order, an execution session equal to the requested or
    /// the real root (`sameSessionMessage`) and one that already holds one of
    /// `conflicts`.
    func delegatedRegistrationSessionIDs(
        executionSessionID rawExecutionSessionID: String,
        rootSessionID rawRootSessionID: String,
        sameSessionMessage: String,
        refusing conflicts: DelegatedRegistrationConflicts
    ) throws -> (executionSessionID: String, rootSessionID: String) {
        let executionSessionID = try normalizedSessionID(rawExecutionSessionID)
        let requestedRootSessionID = try normalizedSessionID(rawRootSessionID)
        let rootSessionID = delegatedCoordinatorRootSessionID(requestedRootSessionID)
            ?? requestedRootSessionID
        guard executionSessionID != requestedRootSessionID,
              executionSessionID != rootSessionID else {
            throw SessionTaskOrchestratorError.permissionDenied(sameSessionMessage)
        }
        try requireNoDelegatedRegistrationConflict(
            executionSessionID: executionSessionID,
            refusing: conflicts
        )
        return (executionSessionID, rootSessionID)
    }

    func selectedGraph(
        sessionID: String,
        graphID: String?
    ) throws -> TaskGraphSnapshot? {
        guard let state = sessionStates[sessionID] else {
            return nil
        }
        let resolvedID = graphID?.nilIfBlank ?? state.currentGraphID
        guard let resolvedID else {
            return nil
        }
        guard let graph = state.graphs[resolvedID] else {
            throw SessionTaskOrchestratorError.graphNotFound(resolvedID)
        }
        return graph
    }

    func mutableTaskLocation(
        sessionID: String,
        graphID: String?,
        taskID: String
    ) throws -> (SessionState, TaskGraphSnapshot, Int) {
        guard let sessionState = sessionStates[sessionID] else {
            throw SessionTaskOrchestratorError.taskNotFound(taskID)
        }
        let resolvedGraphID = graphID?.nilIfBlank ?? sessionState.currentGraphID
        guard let resolvedGraphID,
              let graph = sessionState.graphs[resolvedGraphID],
              let taskIndex = graph.tasks.firstIndex(where: { $0.id == taskID }) else {
            throw SessionTaskOrchestratorError.taskNotFound(taskID)
        }
        return (sessionState, graph, taskIndex)
    }

    func makeTaskRecords(
        _ definitions: [TaskDefinition],
        existingTasks: [TaskRecord],
        now: Date
    ) throws -> [TaskRecord] {
        guard existingTasks.count + definitions.count <= limits.maximumTasksPerGraph else {
            throw SessionTaskOrchestratorError.taskLimitExceeded(limits.maximumTasksPerGraph)
        }

        var usedIDs = Set(existingTasks.map(\.id))
        let nextOrder = (existingTasks.map(\.order).max() ?? 0) + 1
        var records: [TaskRecord] = []
        records.reserveCapacity(definitions.count)

        for (offset, definition) in definitions.enumerated() {
            let id = definition.id?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? "task_\(UUID().uuidString.lowercased())"
            guard !id.isEmpty,
                  id.count <= limits.maximumIDLength else {
                throw SessionTaskOrchestratorError.invalidTaskID(id)
            }
            guard usedIDs.insert(id).inserted else {
                throw SessionTaskOrchestratorError.duplicateTaskID(id)
            }

            let title = definition.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else {
                throw SessionTaskOrchestratorError.emptyTitle(id)
            }
            if let details = definition.details?.nilIfBlank {
                try validateLength(details, field: "details", limit: limits.maximumDetailsLength)
            }
            for criterion in definition.acceptanceCriteria {
                try validateLength(
                    criterion,
                    field: "acceptanceCriteria",
                    limit: limits.maximumAcceptanceCriterionLength
                )
            }
            let sanitizedOutput: String?
            if let output = definition.output?.nilIfBlank {
                try validateLength(
                    output,
                    field: "output",
                    limit: limits.maximumAttemptOutputLength
                )
                sanitizedOutput = sanitizedPersistedText(output)
            } else {
                sanitizedOutput = nil
            }

            let result = sanitizedOutput.map {
                TaskResult(output: $0, finishedAt: definition.status == .completed ? now : nil)
            }
            records.append(
                TaskRecord(
                    id: id,
                    title: title,
                    details: definition.details,
                    order: definition.order ?? (nextOrder + offset),
                    status: definition.status,
                    priority: definition.priority,
                    dependsOn: Self.uniqueIdentifiers(definition.dependsOn),
                    execution: definition.execution,
                    acceptanceCriteria: definition.acceptanceCriteria,
                    result: result,
                    complexity: definition.complexity ?? 5,
                    createdAt: now,
                    updatedAt: now
                )
            )
        }

        return records
    }

    func validate(_ graph: TaskGraphSnapshot) throws {
        guard graph.schemaVersion == TaskGraphSnapshot.currentSchemaVersion else {
            throw SessionTaskOrchestratorError.invalidSnapshot(
                "unsupported graph schema version \(graph.schemaVersion)"
            )
        }
        _ = try normalizedGraphID(graph.id)
        guard graph.tasks.count <= limits.maximumTasksPerGraph else {
            throw SessionTaskOrchestratorError.taskLimitExceeded(limits.maximumTasksPerGraph)
        }
        if let savedPlan = graph.savedPlan {
            guard graph.source.planID == graph.id,
                  savedPlan.plan.id == graph.id else {
                throw SessionTaskOrchestratorError.invalidSnapshot(
                    "saved plan metadata does not match graph \(graph.id)"
                )
            }
            guard savedPlan.plan.originalGoal.nilIfBlank != nil,
                  savedPlan.plan.consolidatedText.nilIfBlank != nil else {
                throw SessionTaskOrchestratorError.invalidSnapshot(
                    "saved plan metadata for \(graph.id) is empty"
                )
            }
            let savedPointIDs = savedPlan.plan.points.map(\.id)
            guard savedPointIDs.allSatisfy({ $0.nilIfBlank != nil }),
                  Set(savedPointIDs).count == savedPointIDs.count,
                  Set(savedPointIDs) == Set(graph.tasks.map(\.id)) else {
                throw SessionTaskOrchestratorError.invalidSnapshot(
                    "saved plan points do not match graph \(graph.id)"
                )
            }
        }

        var tasksByID: [String: TaskRecord] = [:]
        for task in graph.tasks {
            guard !task.id.isEmpty,
                  task.id.count <= limits.maximumIDLength else {
                throw SessionTaskOrchestratorError.invalidTaskID(task.id)
            }
            guard tasksByID.updateValue(task, forKey: task.id) == nil else {
                throw SessionTaskOrchestratorError.duplicateTaskID(task.id)
            }
            guard !task.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw SessionTaskOrchestratorError.emptyTitle(task.id)
            }
            if let details = task.details {
                try validateLength(details, field: "details", limit: limits.maximumDetailsLength)
            }
            if task.attempts.count > limits.maximumAttemptsPerTask {
                throw SessionTaskOrchestratorError.attemptLimitExceeded(task.id)
            }
            if let activeAttemptID = task.activeAttemptID {
                guard let attempt = task.attempts.first(where: { $0.id == activeAttemptID }),
                      attempt.status.isActive else {
                    throw SessionTaskOrchestratorError.invalidSnapshot(
                        "task \(task.id) references a non-active attempt"
                    )
                }
            }
        }

        if let workflow = graph.workflow {
            guard graph.source.isWorkflow,
                  workflow.revision > 0,
                  workflow.originalGoal.map({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) ?? true,
                  workflow.state == .running || workflow.state == .completed || workflow.message?.nilIfBlank != nil else {
                throw SessionTaskOrchestratorError.invalidSnapshot("invalid workflow control metadata")
            }
            if workflow.state == .completed,
               (!graph.state.isTerminal || graph.tasks.isEmpty || graph.tasks.contains(where: { $0.status != .completed })) {
                throw SessionTaskOrchestratorError.invalidSnapshot(
                    "completed workflow requires a terminal graph with all tasks completed and validated"
                )
            }
            if let message = workflow.message, message.count > limits.maximumDetailsLength {
                throw SessionTaskOrchestratorError.valueTooLong(field: "workflow.message", limit: limits.maximumDetailsLength)
            }
        }

        if graph.source.isWorkflow {
            for task in graph.tasks {
                try validateWorkflowTaskLifecycle(task)
            }
            if graph.state == .completed,
               (graph.tasks.isEmpty || graph.tasks.contains(where: { $0.status != .completed })) {
                throw SessionTaskOrchestratorError.invalidSnapshot(
                    "completed workflow graph \(graph.id) contains non-completed tasks"
                )
            }
        }

        for task in graph.tasks {
            for dependencyID in task.dependsOn {
                if dependencyID == task.id {
                    throw SessionTaskOrchestratorError.dependencyOnSelf(task.id)
                }
                guard tasksByID[dependencyID] != nil else {
                    throw SessionTaskOrchestratorError.missingDependency(
                        taskID: task.id,
                        dependencyID: dependencyID
                    )
                }
            }
        }

        try validateAcyclicDependencies(tasksByID)
    }

    /// Workflow attempts are an execution fence, not merely historical data.
    /// Keep these restore-time invariants scoped to workflow graphs so older
    /// manually managed graph snapshots retain their established compatibility.
    func validateWorkflowTaskLifecycle(_ task: TaskRecord) throws {
        let activeAttempts = task.attempts.filter { $0.status.isActive }
        if task.status == .inProgress {
            guard let activeAttemptID = task.activeAttemptID,
                  activeAttempts.count == 1,
                  activeAttempts[0].id == activeAttemptID else {
                throw SessionTaskOrchestratorError.invalidSnapshot(
                    "workflow task \(task.id) in_progress must reference its only queued or running attempt"
                )
            }
        } else {
            guard task.activeAttemptID == nil else {
                throw SessionTaskOrchestratorError.invalidSnapshot(
                    "workflow task \(task.id) has an active attempt outside in_progress"
                )
            }
            guard activeAttempts.isEmpty else {
                throw SessionTaskOrchestratorError.invalidSnapshot(
                    "workflow task \(task.id) has an orphaned queued or running attempt"
                )
            }
        }

        switch task.status {
        case .awaitingValidation, .completed:
            guard task.attempts.last?.status == .completed else {
                throw SessionTaskOrchestratorError.invalidSnapshot(
                    "workflow task \(task.id) requires a preceding completed attempt"
                )
            }
        case .failed:
            guard let latestAttemptStatus = task.attempts.last?.status,
                  latestAttemptStatus == .failed || latestAttemptStatus == .completed else {
                throw SessionTaskOrchestratorError.invalidSnapshot(
                    "failed workflow task \(task.id) requires a failed attempt or a completed attempt rejected by validation"
                )
            }
        case .pending, .inProgress, .blocked, .cancelled:
            break
        }
    }

    func validateAcyclicDependencies(_ tasksByID: [String: TaskRecord]) throws {
        enum Mark {
            case visiting
            case visited
        }
        var marks: [String: Mark] = [:]
        var path: [String] = []

        func visit(_ id: String, depth: Int) throws {
            if depth > limits.maximumGraphDepth {
                throw SessionTaskOrchestratorError.graphTooDeep(limits.maximumGraphDepth)
            }
            if marks[id] == .visited { return }
            if marks[id] == .visiting {
                let cycleStart = path.firstIndex(of: id) ?? 0
                throw SessionTaskOrchestratorError.dependencyCycle(
                    Array(path[cycleStart...]) + [id]
                )
            }

            marks[id] = .visiting
            path.append(id)
            for dependencyID in tasksByID[id]?.dependsOn ?? [] {
                try visit(dependencyID, depth: depth + 1)
            }
            _ = path.popLast()
            marks[id] = .visited
        }

        for id in tasksByID.keys.sorted() {
            try visit(id, depth: 1)
        }
    }

    func sanitizedPersistedText(_ value: String) -> String {
        var output = value
        let replacements: [(String, String)] = [
            (#"(?i)\bBearer\s+[A-Za-z0-9._~+/=-]{8,}"#, "Bearer [REDACTED]"),
            (#"(?i)\b(api[_-]?key|access[_-]?token|refresh[_-]?token|secret|password|authorization)\b\s*[:=]\s*[^\s,;]+"#, "$1=[REDACTED]"),
            (#"-----BEGIN [^-]*PRIVATE KEY-----[\s\S]*?-----END [^-]*PRIVATE KEY-----"#, "[REDACTED PRIVATE KEY]"),
        ]
        for (pattern, replacement) in replacements {
            output = output.replacingOccurrences(
                of: pattern,
                with: replacement,
                options: .regularExpression
            )
        }
        return output
    }

    func validateLength(_ value: String, field: String, limit: Int) throws {
        guard value.count <= limit else {
            throw SessionTaskOrchestratorError.valueTooLong(field: field, limit: limit)
        }
    }

    func isRunnable(_ task: TaskRecord, in graph: TaskGraphSnapshot) -> Bool {
        guard graph.state == .active,
              task.status == .pending,
              task.activeAttemptID == nil else {
            return false
        }
        let statuses = Dictionary(uniqueKeysWithValues: graph.tasks.map { ($0.id, $0.status) })
        return task.dependsOn.allSatisfy { statuses[$0] == .completed }
    }

    func view(for task: TaskRecord, in graph: TaskGraphSnapshot) -> TaskRecordView {
        let tasksByID = Dictionary(uniqueKeysWithValues: graph.tasks.map { ($0.id, $0) })
        let blockedBy = task.dependsOn.filter { tasksByID[$0]?.status != .completed }
        let blockedReason: String?
        if let statusReason = task.statusReason?.nilIfBlank {
            blockedReason = statusReason
        } else if graph.state != .active {
            blockedReason = "graph is \(graph.state.rawValue)"
        } else if let failedDependency = blockedBy.first(where: {
            tasksByID[$0]?.status.preventsDependentExecution == true
        }), let status = tasksByID[failedDependency]?.status {
            blockedReason = "dependency \(failedDependency) \(status.rawValue)"
        } else if !blockedBy.isEmpty {
            blockedReason = "waiting for dependencies: \(blockedBy.joined(separator: ", "))"
        } else if task.status != .pending,
                  task.status != .inProgress {
            blockedReason = task.status.rawValue
        } else {
            blockedReason = nil
        }
        let dependents = graph.tasks
            .filter { $0.dependsOn.contains(task.id) }
            .sorted(by: Self.taskSortOrder)
            .map(\.id)
        return TaskRecordView(
            graphID: graph.id,
            graphRevision: graph.revision,
            graphState: graph.state,
            task: task,
            isRunnable: isRunnable(task, in: graph),
            blockedBy: blockedBy,
            blockedReason: blockedReason,
            dependents: dependents
        )
    }

    static func isTransitionAllowed(from: TaskStatus, to: TaskStatus) -> Bool {
        switch (from, to) {
        case (.pending, .inProgress),
             (.pending, .blocked),
             (.pending, .cancelled),
             (.inProgress, .awaitingValidation),
             (.inProgress, .completed),
             (.inProgress, .failed),
             (.inProgress, .blocked),
             (.inProgress, .cancelled),
             (.awaitingValidation, .completed),
             (.awaitingValidation, .failed),
             (.awaitingValidation, .blocked),
             (.awaitingValidation, .cancelled):
            true
        default:
            false
        }
    }

    static func uniqueIdentifiers(_ identifiers: [String]) -> [String] {
        var seen = Set<String>()
        return identifiers.compactMap { rawValue in
            guard let value = rawValue.nilIfBlank,
                  seen.insert(value).inserted else {
                return nil
            }
            return value
        }
    }

    static func taskSortOrder(_ lhs: TaskRecord, _ rhs: TaskRecord) -> Bool {
        if lhs.priority.sortRank != rhs.priority.sortRank {
            return lhs.priority.sortRank > rhs.priority.sortRank
        }
        if lhs.order != rhs.order {
            return lhs.order < rhs.order
        }
        if lhs.createdAt != rhs.createdAt {
            return lhs.createdAt < rhs.createdAt
        }
        return lhs.id < rhs.id
    }

    static func graphSortOrder(_ lhs: TaskGraphSnapshot, _ rhs: TaskGraphSnapshot) -> Bool {
        if lhs.createdAt != rhs.createdAt {
            return lhs.createdAt < rhs.createdAt
        }
        return lhs.id < rhs.id
    }

    func requireNoTasklessDelegations(sessionID: String) throws {
        guard tasklessDelegationReservations(
            excludingDelegatedCoordinatorOf: sessionID
        ).isEmpty else {
            throw SessionTaskOrchestratorError.activeGraphBlockedByTasklessDelegation
        }
    }

    /// The taskless delegation reservations of a root session, without the
    /// reservation of its delegated coordinator: the coordinator may activate
    /// a graph and create its own sub-agents.
    func tasklessDelegationReservations(
        excludingDelegatedCoordinatorOf rootSessionID: String
    ) -> Set<UUID> {
        var reservations = tasklessDelegationReservations[rootSessionID] ?? []
        if let coordinatorReservationID = delegatedCoordinator(
            forRootSessionID: rootSessionID
        )?.session.coordinatorReservationID {
            reservations.remove(coordinatorReservationID)
        }
        return reservations
    }

    func touchTask(_ task: inout TaskRecord, at date: Date) {
        task.revision += 1
        task.updatedAt = date
    }

    func touchGraph(_ graph: inout TaskGraphSnapshot, at date: Date) {
        graph.revision += 1
        graph.updatedAt = date
    }

    func updateGraphCompletion(_ graph: inout TaskGraphSnapshot, at date: Date) {
        // A workflow may discover more work after its last current task. Only
        // updateWorkflow(.completed) finalizes its objective, including legacy
        // active workflows without metadata. Manual/plan graphs remain derived.
        guard !graph.source.isWorkflow else { return }
        let allCompleted = !graph.tasks.isEmpty
            && graph.tasks.allSatisfy { $0.status == .completed }
        if allCompleted, graph.state == .active {
            graph.state = .completed
            graph.updatedAt = date
        } else if !allCompleted, graph.state == .completed {
            graph.state = .active
            graph.updatedAt = date
        }
    }

    func checkpoint(
        sessionID: String,
        state: SessionState
    ) -> SessionTaskGraphCheckpoint {
        SessionTaskGraphCheckpoint(
            sessionID: sessionID,
            currentGraphID: state.currentGraphID,
            graphs: state.graphs.values.sorted(by: Self.graphSortOrder),
            savedAt: Date()
        )
    }

    /// Ordinary session checkpoints are recovery records, not a graph history.
    /// Keep only graphs that startup can actually offer for resumption. The
    /// explicit saved-plan library deliberately bypasses this projection.
    func resumableGraphs(in state: SessionState) -> [TaskGraphSnapshot] {
        state.graphs.values.filter { graph in
            !graph.state.isTerminal
                && (graph.source.isWorkflow || graph.tasks.contains(where: { !$0.status.isTerminal }))
        }
    }

    func persist(sessionID: String, state: SessionState) throws {
        guard let store,
              let workingDirectory = workingDirectories[sessionID] else {
            return
        }
        let librarySessionID = Self.savedPlanLibrarySessionID(
            for: workingDirectory
        )
        guard sessionID == librarySessionID else {
            let graphs = resumableGraphs(in: state)
            guard !graphs.isEmpty else {
                _ = try store.compareAndDelete(
                    sessionID: sessionID,
                    replacing: persistedCheckpoints[sessionID],
                    workingDirectory: workingDirectory
                )
                persistedCheckpoints.removeValue(forKey: sessionID)
                return
            }
            let resumableGraphIDs = Set(graphs.map(\.id))
            let nextCheckpoint = SessionTaskGraphCheckpoint(
                sessionID: sessionID,
                currentGraphID: state.currentGraphID.flatMap {
                    resumableGraphIDs.contains($0) ? $0 : nil
                },
                graphs: graphs.sorted(by: Self.graphSortOrder),
                savedAt: Date()
            )
            try store.compareAndSwap(
                nextCheckpoint,
                replacing: persistedCheckpoints[sessionID],
                workingDirectory: workingDirectory
            )
            persistedCheckpoints[sessionID] = nextCheckpoint
            return
        }

        let nextCheckpoint = checkpoint(sessionID: sessionID, state: state)
        try store.compareAndSwap(
            nextCheckpoint,
            replacing: persistedCheckpoints[sessionID],
            workingDirectory: workingDirectory
        )
        persistedCheckpoints[sessionID] = nextCheckpoint
    }

    func commit(
        sessionID: String,
        state: SessionState,
        eventKind: TaskGraphEvent.Kind,
        graphID: String?
    ) throws {
        try persist(sessionID: sessionID, state: state)
        sessionStates[sessionID] = state
        mirrorCompletedPlanToSavedPlanLibrary(
            sessionID: sessionID,
            state: state,
            graphID: graphID
        )
        let revision = graphID.flatMap { state.graphs[$0]?.revision }
        emit(
            sessionID: sessionID,
            graphID: graphID,
            revision: revision,
            kind: eventKind
        )
    }

    func emit(
        sessionID: String,
        graphID: String?,
        revision: Int?,
        kind: TaskGraphEvent.Kind
    ) {
        let event = TaskGraphEvent(
            sessionID: sessionID,
            graphID: graphID,
            revision: revision,
            kind: kind,
            emittedAt: Date()
        )
        for continuation in eventContinuations[sessionID]?.values ?? [:].values {
            continuation.yield(event)
        }
    }
}
