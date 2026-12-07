//
//  SessionTaskOrchestrator+Restore.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

extension SessionTaskOrchestrator {
    /// Restores `snapshot` into the session and makes it current, keeping the
    /// session's other graphs.
    ///
    /// A root supervised by a delegated coordinator may still restore a graph
    /// (session restore), but never displace or rewrite the coordinator's
    /// work: the restore is refused with the supervised-root denial when it
    /// would make current a graph other than the current non-terminal graph,
    /// or replace a graph with active attempts. Restoring the current graph
    /// onto itself without active attempts stays allowed. Without supervision
    /// (and for the delegated coordinator itself) nothing changes.
    @discardableResult
    public func restoreTaskGraph(
        _ snapshot: TaskGraphSnapshot,
        sessionID rawSessionID: String,
        interruptActiveAttempts: Bool = true
    ) throws -> TaskGraphSnapshot {
        let access = try ownerAccess(rawSessionID)
        let sessionID = access.sessionID
        if let coordinatorSessionID = access.supervisingCoordinatorSessionID {
            try requireSupervisedRestore(
                graphID: snapshot.id,
                sessionID: sessionID,
                coordinatorSessionID: coordinatorSessionID
            )
        }
        var graph = snapshot
        try validate(graph)
        if interruptActiveAttempts {
            markActiveAttemptsInterrupted(in: &graph)
        }
        try validate(graph)
        // Preserve other graphs in the session: replace only the restored graph
        // and make it current, instead of rebuilding SessionState from scratch
        // (which would silently destroy every other graph).
        var graphs = sessionStates[sessionID]?.graphs ?? [:]
        graphs[graph.id] = graph
        let state = SessionState(
            currentGraphID: graph.id,
            graphs: graphs
        )
        try commit(
            sessionID: sessionID,
            state: state,
            eventKind: .restored,
            graphID: graph.id
        )
        return graph
    }

    /// The restore rule of a supervised root (see
    /// ``restoreTaskGraph(_:sessionID:interruptActiveAttempts:)``): `graphID`
    /// may become current only when no other non-terminal graph is current,
    /// and may not replace a graph with active attempts.
    private func requireSupervisedRestore(
        graphID: String,
        sessionID: String,
        coordinatorSessionID: String
    ) throws {
        let state = sessionStates[sessionID] ?? .empty
        var displacesCurrentGraph = false
        if let currentGraphID = state.currentGraphID,
           currentGraphID != graphID,
           let current = state.graphs[currentGraphID],
           !current.state.isTerminal {
            displacesCurrentGraph = true
        }
        let replacesActiveAttempts = state.graphs[graphID]?.hasActiveAttempt ?? false
        if displacesCurrentGraph || replacesActiveAttempts {
            throw Self.supervisedRootDenied(coordinatorSessionID: coordinatorSessionID)
        }
    }

    func restoreCheckpoint(
        _ checkpoint: SessionTaskGraphCheckpoint,
        interruptActiveAttempts: Bool,
        persist shouldPersist: Bool
    ) throws {
        guard checkpoint.schemaVersion == SessionTaskGraphCheckpoint.currentSchemaVersion else {
            throw SessionTaskOrchestratorError.invalidSnapshot(
                "unsupported checkpoint schema version \(checkpoint.schemaVersion)"
            )
        }
        let sessionID = try normalizedSessionID(checkpoint.sessionID)
        var graphs: [String: TaskGraphSnapshot] = [:]
        for var graph in checkpoint.graphs {
            guard graphs[graph.id] == nil else {
                throw SessionTaskOrchestratorError.invalidSnapshot(
                    "duplicate graph id \(graph.id)"
                )
            }
            try validate(graph)
            if interruptActiveAttempts {
                markActiveAttemptsInterrupted(in: &graph)
            }
            try validate(graph)
            graphs[graph.id] = graph
        }
        if let currentGraphID = checkpoint.currentGraphID,
           graphs[currentGraphID] == nil {
            throw SessionTaskOrchestratorError.invalidSnapshot(
                "current graph \(currentGraphID) is missing"
            )
        }

        let state = SessionState(
            currentGraphID: checkpoint.currentGraphID,
            graphs: graphs
        )
        if shouldPersist {
            try commit(
                sessionID: sessionID,
                state: state,
                eventKind: .restored,
                graphID: checkpoint.currentGraphID
            )
        } else {
            sessionStates[sessionID] = state
            emit(
                sessionID: sessionID,
                graphID: checkpoint.currentGraphID,
                revision: checkpoint.currentGraphID.flatMap { graphs[$0]?.revision },
                kind: .restored
            )
        }
    }

    func markActiveAttemptsInterrupted(in graph: inout TaskGraphSnapshot) {
        let now = Date()
        var graphChanged = false
        for index in graph.tasks.indices {
            var task = graph.tasks[index]
            var taskChanged = false
            for attemptIndex in task.attempts.indices
            where task.attempts[attemptIndex].status.isActive {
                task.attempts[attemptIndex].status = .interrupted
                task.attempts[attemptIndex].finishedAt = now
                task.attempts[attemptIndex].error =
                    "execution interrupted during session restore"
                taskChanged = true
            }
            if task.activeAttemptID != nil || task.status == .inProgress {
                task.activeAttemptID = nil
                task.status = .blocked
                task.statusReason = "execution interrupted during session restore"
                taskChanged = true
            }
            if taskChanged {
                touchTask(&task, at: now)
                graph.tasks[index] = task
                graphChanged = true
            }
        }
        if graphChanged {
            if graph.state == .completed {
                graph.state = .active
            }
            touchGraph(&graph, at: now)
        }
    }
}
