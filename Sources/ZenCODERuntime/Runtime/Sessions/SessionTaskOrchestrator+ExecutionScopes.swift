//
//  SessionTaskOrchestrator+ExecutionScopes.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore

extension SessionTaskOrchestrator {
    /// Records the task execution scope of a task-bound sub-agent session.
    public func registerExecutionScope(
        executionSessionID: String,
        scope: TaskExecutionScope
    ) throws {
        let executionSessionID = try normalizedSessionID(executionSessionID)
        let rootSessionID = try normalizedSessionID(scope.rootSessionID)
        guard executionSessionID != rootSessionID else {
            throw SessionTaskOrchestratorError.permissionDenied(
                "A delegated execution session must differ from its root session."
            )
        }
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
    /// own and is not resolved to its root session.
    ///
    /// A session that has an execution scope or task-graph state of its own is
    /// refused: the runtime always registers a fresh session, so this only
    /// catches a misuse that would mix two roles on one session. Registering
    /// the same child again is allowed.
    public func registerDelegatedSession(
        executionSessionID: String,
        rootSessionID: String
    ) throws {
        let executionSessionID = try normalizedSessionID(executionSessionID)
        let rootSessionID = try normalizedSessionID(rootSessionID)
        guard executionSessionID != rootSessionID else {
            throw SessionTaskOrchestratorError.permissionDenied(
                "A delegated session must differ from its root session."
            )
        }
        let conflict: String? = if executionScopes[executionSessionID] != nil {
            "already has a task execution scope"
        } else if sessionStates[executionSessionID] != nil {
            "has task graph state of its own"
        } else {
            nil
        }
        if let conflict {
            throw SessionTaskOrchestratorError.permissionDenied(
                "Session '\(executionSessionID)' \(conflict), so it cannot be registered as a delegated session."
            )
        }
        delegatedSessions[executionSessionID] = rootSessionID
    }

    /// Removes a delegated session registration. Idempotent: an unknown or
    /// blank session ID is ignored.
    public func unregisterDelegatedSession(executionSessionID: String) {
        guard let executionSessionID = executionSessionID.nilIfBlank else { return }
        delegatedSessions.removeValue(forKey: executionSessionID)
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
