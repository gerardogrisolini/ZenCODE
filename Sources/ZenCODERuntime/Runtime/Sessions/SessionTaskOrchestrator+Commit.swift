//
//  SessionTaskOrchestrator+Commit.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

extension SessionTaskOrchestrator {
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
