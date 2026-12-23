//
//  SessionTaskOrchestrator+Validation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore

extension SessionTaskOrchestrator {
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
}
