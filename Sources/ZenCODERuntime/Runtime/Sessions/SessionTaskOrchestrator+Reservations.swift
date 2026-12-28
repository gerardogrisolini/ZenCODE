//
//  SessionTaskOrchestrator+Reservations.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore

extension SessionTaskOrchestrator {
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
        if let activeGraphID = sessionStates[sessionID]?.graphs.values
            .first(where: { $0.state == .active })?.id {
            throw SessionTaskOrchestratorError.tasklessDelegationRequiresTaskID(activeGraphID)
        }
        guard count >= 0 else {
            throw SessionTaskOrchestratorError.invalidSnapshot("Taskless delegation reservation count cannot be negative.")
        }
        if requiresExclusiveAccess {
            guard tasklessDelegationReservations[sessionID]?.isEmpty ?? true, count == 1 else {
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

    func releaseTasklessDelegationReservation(
        sessionID rawSessionID: String,
        reservationID: UUID
    ) throws {
        let sessionID = try requireRootAccess(rawSessionID)
        guard var reservations = tasklessDelegationReservations[sessionID] else {
            return
        }
        reservations.remove(reservationID)
        if reservations.isEmpty {
            tasklessDelegationReservations.removeValue(forKey: sessionID)
        } else {
            tasklessDelegationReservations[sessionID] = reservations
        }
    }
}
