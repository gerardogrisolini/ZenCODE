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
        let note: String?
        /// The tool grant of the agent's session, resolved by
        /// ``SubAgentToolGrant/resolve(parentAllowedToolNames:parentProfileID:parentProfileName:profile:isTaskBound:)``
        /// during preparation; `nil` is unrestricted.
        let allowedToolNames: Set<String>?
        /// For the delegated coordinator item (`coordinator: true`), what its
        /// prompt lists for its delegation by name; `nil` for any other item.
        let coordinatorDelegation: CoordinatorDelegation?

        var sessionID: String { "\(id)_session" }
    }

    /// The profiles visible to a delegated coordinator's working directory
    /// and the catalog snapshot of the batch that created it, from which its
    /// prompt lists the profiles and bindings it delegates to by name.
    struct CoordinatorDelegation {
        let projectProfiles: [AgentProfile]
        let snapshot: AgentDelegationCatalogSnapshot
    }

    /// `delegatingSessionID` is the ID of the session executing this
    /// `agent.create` (before root-room resolution); each child receives it
    /// in its ``BackendContext/delegatingSessionID``. A child created with the
    /// coordinator's own profile under a restricted grant also reads that
    /// session's feature exposures
    /// (``BackendContext/inheritsFeatureExposures``).
    ///
    /// Only the runtime of the root coordinator creates agents: the runtime a
    /// sub-agent owns (``sharedChatSenderID`` set) refuses every call, since a
    /// sub-agent's `agent.*` calls reach its coordinator's runtime through the
    /// borrowed executor. While a delegated coordinator is active for
    /// `rootSessionID`, the root coordinator is refused too: only that
    /// delegate creates sub-agents, through
    /// ``createAgents(arguments:actingCoordinator:)``.
    public func createAgents(
        arguments: [String: JSONValue],
        workingDirectory: URL,
        parentAllowedToolNames: Set<String>?,
        rootSessionID: String = "default",
        delegatingSessionID: String? = nil
    ) async throws -> String {
        try await createAgents(
            arguments: arguments,
            workingDirectory: workingDirectory,
            parentAllowedToolNames: parentAllowedToolNames,
            rootSessionID: rootSessionID,
            delegatingSessionID: delegatingSessionID,
            actingCoordinator: nil
        )
    }

    /// The `agent.create` that the active delegated coordinator `coordinator`
    /// forwards through the borrowed surface; the caller
    /// (``executeBorrowedSubAgentTool(senderID:rootSessionID:toolCall:)``)
    /// has just resolved it. Its items delegate by name, like the root's of
    /// any role but `generic`: `coordinator` and `profileRole` are refused (see
    /// ``validateDelegationForm(_:createsDelegatedCoordinatorOnly:)``). The
    /// working directory resolves inside its own, the grant
    /// derives from its profile and grant, task claims and taskless
    /// reservations go through its session, and every created record names it
    /// as `parentAgentID`. Its root session stays the root: room, execution
    /// scopes, and registrations.
    ///
    /// The delegating session of its sub-agents is the session whose feature
    /// exposures it reads (``AgentRecord/featureExposureSessionID``): the
    /// root's when it inherits them, its own otherwise. A Builder it creates
    /// exposes its features there, where the delegated coordinator sees them,
    /// and a sub-agent with its profile under its restricted grant inherits
    /// them from that same session.
    func createAgents(
        arguments: [String: JSONValue],
        actingCoordinator coordinator: AgentRecord
    ) async throws -> String {
        try await createAgents(
            arguments: arguments,
            workingDirectory: coordinator.workingDirectory,
            parentAllowedToolNames: coordinator.allowedToolNames,
            rootSessionID: coordinator.rootSessionID,
            delegatingSessionID: coordinator.featureExposureSessionID,
            actingCoordinator: coordinator
        )
    }

    /// Creates the agents of one `agent.create`: for the root coordinator
    /// when `actingCoordinator` is `nil`, otherwise for that delegated
    /// coordinator. It may stop during any await, so it is checked again just
    /// before the taskless reservations, the task claims, and each record.
    private func createAgents(
        arguments: [String: JSONValue],
        workingDirectory: URL,
        parentAllowedToolNames: Set<String>?,
        rootSessionID: String,
        delegatingSessionID: String?,
        actingCoordinator: AgentRecord?
    ) async throws -> String {
        // MARK: Validate
        let payloads = try validatedCreationPayloads(
            from: arguments,
            rootSessionID: rootSessionID,
            actingCoordinator: actingCoordinator
        )
        // The session that claims tasks and reserves taskless delegations: the
        // delegated coordinator's own, which the orchestrator resolves to the
        // root it owns without the supervised-root refusal.
        let orchestratorSessionID = actingCoordinator?.sessionID ?? rootSessionID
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

        // The grant of every child derives from the profile of the session
        // that delegates: the delegated coordinator's when it acts.
        let (delegatorProfileID, delegatorProfileName) = actingCoordinator.map {
            ($0.profileID, $0.profileName)
        } ?? (parentProfileID, parentProfileName)

        // MARK: Prepare
        let prepare = {
            try self.prepareAgents(
                payloads,
                workingDirectory: workingDirectory,
                parentAllowedToolNames: parentAllowedToolNames,
                delegatorProfileID: delegatorProfileID,
                delegatorProfileName: delegatorProfileName
            )
        }
        let prepared = if coordinatesLiveManifestReads {
            try SensitiveManifestCoordination.withExclusiveLock(operation: prepare)
        } else {
            try prepare()
        }

        // MARK: Materialize
        let reservationIDs = try await reserveDelegations(
            for: prepared,
            rootSessionID: rootSessionID,
            orchestratorSessionID: orchestratorSessionID,
            parentAllowedToolNames: parentAllowedToolNames,
            actingCoordinator: actingCoordinator
        )
        let tasklessAgentIDs = prepared
            .filter { $0.payload.taskID == nil }
            .map(\.id)
        let batch = AgentCreationBatch(
            items: prepared,
            rootSessionID: rootSessionID,
            orchestratorSessionID: orchestratorSessionID,
            delegatingSessionID: delegatingSessionID,
            parentAllowedToolNames: parentAllowedToolNames,
            delegatorProfileID: delegatorProfileID,
            delegatorProfileName: delegatorProfileName,
            actingCoordinator: actingCoordinator,
            overviewBatchID: overviewBatchID,
            reservationIDs: reservationIDs,
            reservationIDsByAgentID: Dictionary(
                uniqueKeysWithValues: zip(tasklessAgentIDs, reservationIDs)
            ),
            // One read per batch: every agent of the batch answers in the
            // coordinator's language; without a source the generic rule applies.
            responseLanguageSection: await responseLanguageSectionProvider?(rootSessionID)
        )

        var progress = AgentCreationProgress(advisories: prepared.compactMap(\.note))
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
        let snapshots = snapshots(for: progress.createdIDs)
        var response = "Created \(snapshots.count) delegated sub-agent\(snapshots.count == 1 ? "" : "s").\n"
            + Self.renderSnapshots(snapshots)
        if !progress.advisories.isEmpty {
            response += "\n" + progress.advisories.joined(separator: "\n")
        }
        return response
    }
}
