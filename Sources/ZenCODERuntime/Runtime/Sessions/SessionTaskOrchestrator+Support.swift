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

    /// The session whose task graph a caller session reads: the root of its
    /// execution scope, or the caller itself. A delegated child without a task
    /// resolves to itself and so sees no graph.
    func resolvedRootSessionID(_ rawValue: String) throws -> String {
        let sessionID = try normalizedSessionID(rawValue)
        return executionScopes[sessionID]?.rootSessionID ?? sessionID
    }

    /// The normalized caller session of a task-graph or task-lifecycle
    /// mutation, which a delegated sub-agent session, scoped or not, is refused.
    func requireRootAccess(_ rawValue: String) throws -> String {
        let sessionID = try normalizedSessionID(rawValue)
        guard executionScopes[sessionID] == nil,
              delegatedSessions[sessionID] == nil else {
            throw SessionTaskOrchestratorError.permissionDenied(
                "A delegated sub-agent cannot mutate the task graph or control task lifecycle."
            )
        }
        return sessionID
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
        guard tasklessDelegationReservations[sessionID]?.isEmpty ?? true else {
            throw SessionTaskOrchestratorError.activeGraphBlockedByTasklessDelegation
        }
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
}
