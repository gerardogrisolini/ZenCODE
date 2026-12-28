//
//  DirectSubAgentRuntime+Commands.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import ToolCore

extension DirectSubAgentRuntime {
    /// One `agent.create` item after validation and profile resolution.
    struct PreparedAgent {
        let offset: Int
        let payload: RequestedAgentPayload
        let id: String
        let profile: AgentProfile
        let workingDirectory: URL
        /// The tool grant of the agent's session, resolved by
        /// ``SubAgentToolGrant/resolve(parentAllowedToolNames:parentProfileID:parentProfileName:profile:isTaskBound:)``
        /// during preparation; `nil` is unrestricted.
        let allowedToolNames: Set<String>?

        var sessionID: String { "\(id)_session" }
    }

    /// Creates the agents of one `agent.create`.
    ///
    /// `delegatingSessionID` is the ID of the session executing this
    /// `agent.create` (before root-room resolution); each child receives it
    /// in its ``BackendContext/delegatingSessionID``. A child created with the
    /// coordinator's own profile under a restricted grant also reads that
    /// session's feature exposures
    /// (``BackendContext/inheritsFeatureExposures``).
    ///
    /// Only the runtime of the root coordinator creates agents: the runtime a
    /// sub-agent owns (``sharedChatSenderID`` set) refuses every call.
    public func createAgents(
        arguments: [String: JSONValue],
        workingDirectory: URL,
        parentAllowedToolNames: Set<String>?,
        rootSessionID: String = "default",
        delegatingSessionID: String? = nil
    ) async throws -> String {
        // Defensive: the borrowed executor receives every `agent.*` call of a
        // sub-agent, so reaching its own runtime means that executor is missing.
        if let sharedChatSenderID {
            throw SessionTaskOrchestratorError.permissionDenied(
                "agent.create is unavailable in the own runtime of sub-agent '\(sharedChatSenderID)': "
                    + "only its coordinator's runtime creates sub-agents."
            )
        }
        let payloads = try Self.requestedAgentPayloads(from: arguments)
        guard !payloads.isEmpty else {
            throw DirectSubAgentRuntimeError.missingArgument("agents")
        }
        if let taskOrchestrator,
           await taskOrchestrator.executionScope(for: rootSessionID) != nil {
            throw SessionTaskOrchestratorError.permissionDenied(
                "A task-bound delegated sub-agent cannot create nested sub-agents."
            )
        }
        pruneTerminalAgentRecords()
        // Sub-agents created while an earlier batch is still working join that
        // batch, so sequential `agent.create` calls stay visible together in the
        // transient overview instead of replacing each other.
        let overviewBatchID = currentOverviewWaveID()
        let previousOverviewBatchID = latestOverviewBatchID

        // MARK: Prepare
        let prepare = {
            try self.prepareAgents(
                payloads,
                workingDirectory: workingDirectory,
                parentAllowedToolNames: parentAllowedToolNames
            )
        }
        let prepared = if coordinatesLiveManifestReads {
            try SensitiveManifestCoordination.withExclusiveLock(operation: prepare)
        } else {
            try prepare()
        }

        // MARK: Materialize
        let tasklessAgentIDs = prepared
            .filter { $0.payload.taskID == nil }
            .map(\.id)
        let reservationIDs = try await reserveTasklessDelegationReservations(
            count: tasklessAgentIDs.count,
            parentAllowedToolNames: parentAllowedToolNames,
            rootSessionID: rootSessionID
        )
        let batch = AgentCreationBatch(
            items: prepared,
            rootSessionID: rootSessionID,
            delegatingSessionID: delegatingSessionID,
            parentAllowedToolNames: parentAllowedToolNames,
            overviewBatchID: overviewBatchID,
            reservationIDs: reservationIDs,
            reservationIDsByAgentID: Dictionary(
                uniqueKeysWithValues: zip(tasklessAgentIDs, reservationIDs)
            ),
            // One read per batch: every agent of the batch answers in the
            // coordinator's language; without a source the generic rule applies.
            responseLanguageSection: await responseLanguageSectionProvider?(rootSessionID)
        )

        var progress = AgentCreationProgress()
        do {
            try await claimTasks(of: batch, progress: &progress)
            _ = try await sharedChat.registerCoordinator(roomID: rootSessionID)
            for item in prepared {
                try await createAgent(item, in: batch, progress: &progress)
            }
        } catch {
            // Restored before any await of the rollback, so no step can skip
            // it.
            latestOverviewBatchID = previousOverviewBatchID
            await rollBackAgentCreation(batch, progress: progress, error: error)
            throw error
        }

        latestOverviewBatchID = overviewBatchID
        startBatchAgents(progress.createdIDs)
        let snapshots = snapshots(for: progress.createdIDs)
        var response = "Created \(snapshots.count) delegated sub-agent\(snapshots.count == 1 ? "" : "s").\n"
            + Self.renderSnapshots(snapshots)
        if !progress.advisories.isEmpty {
            response += "\n" + progress.advisories.joined(separator: "\n")
        }
        return response
    }
}
