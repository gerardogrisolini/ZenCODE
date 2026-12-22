//
//  SessionTaskOrchestrator+ExecutionScopes.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore

extension SessionTaskOrchestrator {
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
