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
        // Defensive: the runtime a sub-agent owns creates no agent. Its
        // `agent.*` calls go to its coordinator's runtime through the borrowed
        // executor, which forwards `agent.create` only for the delegated
        // coordinator; reaching this runtime means that executor is missing.
        if let sharedChatSenderID, actingCoordinator == nil {
            throw SessionTaskOrchestratorError.permissionDenied(
                "agent.create is unavailable in the own runtime of sub-agent '\(sharedChatSenderID)': "
                    + "only its coordinator's runtime creates sub-agents."
            )
        }
        // The supervision check runs before any other operation: while a
        // delegated coordinator owns the root session, only it delegates.
        if actingCoordinator == nil,
           let coordinator = activeDelegatedCoordinator(rootSessionID: rootSessionID) {
            throw SessionTaskOrchestratorError.permissionDenied(
                "Delegated coordinator '\(coordinator.name)' (\(coordinator.id)) coordinates this session, "
                    + "so agent.create is unavailable here. Steer it with agent.message, or close it "
                    + "with agent.close to take coordination back."
            )
        }
        let payloads = try Self.requestedAgentPayloads(from: arguments)
        guard !payloads.isEmpty else {
            throw DirectSubAgentRuntimeError.missingArgument("agents")
        }
        // Past the guard above, a request without an acting delegated
        // coordinator comes from the root coordinator.
        try Self.validateDelegatedCoordinatorRequest(
            payloads,
            requestedByRootCoordinator: actingCoordinator == nil
        )
        // The Assistant creates only its delegated coordinator, by role; every
        // other coordinator, the delegated one included, delegates by name.
        try Self.validateDelegationForm(
            payloads,
            createsDelegatedCoordinatorOnly: actingCoordinator == nil
                && AgentProfileStore.isAssistant(
                    profileID: parentProfileID,
                    role: parentProfileRole
                )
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
        // The delegated coordinator is the only item of its batch (see
        // `validateDelegatedCoordinatorRequest`). Its reservation also
        // registers its session as the delegated coordinator of the root.
        let coordinatorItem = prepared.first { $0.payload.isCoordinator }
        let reservationIDs: [UUID]
        if let coordinatorItem {
            reservationIDs = [
                try await reserveDelegatedCoordinator(
                    executionSessionID: "\(coordinatorItem.id)_session",
                    rootSessionID: rootSessionID
                )
            ]
        } else {
            // Checked again after the awaits above: once the delegated
            // coordinator's registration ends, its session resolves to itself,
            // and a reservation made through it would outlive the batch.
            try requireStillActive(actingCoordinator)
            reservationIDs = try await reserveTasklessDelegationReservations(
                count: prepared.filter { $0.payload.taskID == nil }.count,
                parentAllowedToolNames: parentAllowedToolNames,
                sessionID: orchestratorSessionID
            )
        }
        // One read per batch: every agent of the batch answers in the
        // coordinator's language; without a source the generic rule applies.
        let responseLanguageSection = await responseLanguageSectionProvider?(rootSessionID)
        let tasklessAgentIDs = prepared
            .filter { $0.payload.taskID == nil }
            .map(\.id)
        let reservationIDsByAgentID = Dictionary(
            uniqueKeysWithValues: zip(tasklessAgentIDs, reservationIDs)
        )

        var createdIDs: [String] = []
        var createdBackends: [(String, any AgentRuntimeBackend)] = []
        var claimReceipts: [TaskClaimReceipt] = []
        // Role-resolution notes report the chosen profile and binding.
        var advisories: [String] = prepared.compactMap(\.note)
        do {
            let claims = prepared.compactMap { item -> TaskClaim? in
                guard let taskID = item.payload.taskID else { return nil }
                return TaskClaim(taskID: taskID, agentID: item.id, executor: .subAgent)
            }
            if claims.isEmpty {
                claimReceipts = []
            } else {
                guard let taskOrchestrator else {
                    throw SessionTaskOrchestratorError.permissionDenied(
                        "Task assignment is unavailable because no session task orchestrator is installed."
                    )
                }
                // Checked again after the awaits above, as for the
                // reservations: a claim through an ended registration would
                // not reach the root's task graph.
                try requireStillActive(actingCoordinator)
                claimReceipts = try await taskOrchestrator.claimTasks(
                    sessionID: orchestratorSessionID,
                    claims: claims
                )
            }
            // Supersede the standby residents whose task was just claimed by a
            // new attempt: a new attempt always wins over an old standby. Only
            // an agent that is actually waiting (`.standby`) is closed right
            // here; a resident whose follow-up is queued or in flight is flagged
            // and released at turn end by `recordStandbyTurnCompletion` /
            // `concludeTaskBoundTurn`, and an `.idle` resident (its follow-up
            // was already denied) stops accepting messages and is reaped. This
            // keeps the post-retry fence observable as a permission error
            // instead of racing the agent to `.closed`.
            for receipt in claimReceipts {
                let supersededResidents = agents.values.filter {
                    isStandbyResident($0)
                        && $0.taskID == receipt.taskID
                        && $0.rootSessionID == rootSessionID
                }
                for record in supersededResidents {
                    mutateAgent(record.id) { agent in
                        agent.supersededByAttemptID = receipt.attemptID
                        agent.pendingRelease = true
                        agent.updatedAt = .now
                    }
                    guard record.status == .standby else { continue }
                    await closeStandbyAgent(id: record.id)
                }
            }
            let receiptsByAgentID = Dictionary(
                uniqueKeysWithValues: claimReceipts.compactMap { receipt in
                    receipt.agentID.map { ($0, receipt) }
                }
            )
            _ = try await sharedChat.registerCoordinator(roomID: rootSessionID)
            for item in prepared {
                let payload = item.payload
                let id = item.id
                let sessionID = "\(id)_session"
                // The child that inherits the coordinator's restricted grant
                // (see `SubAgentToolGrant.resolve`) inherits, by feature ID,
                // the features exposed to the delegating session too.
                let inheritsFeatureExposures = parentAllowedToolNames != nil
                    && SubAgentToolGrant.inheritsParentToolGrant(
                        profile: item.profile,
                        parentProfileID: delegatorProfileID,
                        parentProfileName: delegatorProfileName
                    )
                let backendContext = Self.backendContext(
                    for: payload,
                    profile: item.profile
                )
                .injecting(
                    sharedChat: sharedChat,
                    sharedChatSenderID: id,
                    sharedChatRoomID: rootSessionID,
                    delegatingSessionID: delegatingSessionID,
                    inheritsFeatureExposures: inheritsFeatureExposures,
                    isDelegatedCoordinator: payload.isCoordinator
                )
                let backend = try backendFactory(backendContext)
                let runtime = self
                await backend.updateBorrowedSubAgentToolExecutor { toolCall in
                    try await runtime.executeBorrowedSubAgentTool(
                        senderID: id,
                        rootSessionID: rootSessionID,
                        toolCall: toolCall
                    )
                }
                await synchronizeSubAgentToolEventHandler(with: backend)
                if payload.taskID == nil {
                    // Hands the language source to the child's own sub-agent
                    // runtime. That runtime refuses `agent.create` (the
                    // defensive guard at the top of `createAgents`): the
                    // borrowed executor installed above receives all the
                    // child's `agent.*` calls. It serves `agent.list`,
                    // `agent.get`, and `agent.message` to every child, and
                    // forwards `agent.create`, `agent.wait`, and `agent.close`
                    // only for the active delegated coordinator, whose
                    // sub-agents this runtime creates and records.
                    await backend.updateSubAgentResponseLanguageSectionProvider(
                        responseLanguageSectionProvider
                    )
                }
                createdBackends.append((id, backend))
                if let taskOrchestrator {
                    await backend.installTaskOrchestrator(taskOrchestrator)
                    // The delegated coordinator's reservation already
                    // registered its session, as the coordinator of the root.
                    if payload.taskID == nil, !payload.isCoordinator {
                        // A child without a task has no execution scope, so
                        // its session would resolve as its own root and could
                        // open a private task graph. Mark it delegated for the
                        // whole life of its backend. The backend is already in
                        // `createdBackends`, so the batch rollback undoes this.
                        try await taskOrchestrator.registerDelegatedSession(
                            executionSessionID: sessionID,
                            rootSessionID: rootSessionID
                        )
                    }
                }

                let receipt = receiptsByAgentID[id]
                if let receipt, let taskOrchestrator {
                    if let capability = payload.capability,
                       let taskView = try? await taskOrchestrator.task(
                           sessionID: rootSessionID,
                           taskID: receipt.taskID,
                           graphID: receipt.graphID
                       ),
                       taskView.task.complexity > capability {
                        advisories.append(Self.capabilityGapAdvisory(
                            taskID: receipt.taskID,
                            taskComplexity: taskView.task.complexity,
                            capability: capability,
                            payload: payload,
                            profile: item.profile
                        ))
                    }
                    try await taskOrchestrator.registerExecutionScope(
                        executionSessionID: sessionID,
                        scope: TaskExecutionScope(
                            rootSessionID: rootSessionID,
                            graphID: receipt.graphID,
                            taskID: receipt.taskID,
                            attemptID: receipt.attemptID
                        )
                    )
                }

                let childAllowedToolNames = item.allowedToolNames
                await backend.createSession(
                    id: sessionID,
                    cwd: item.workingDirectory.path,
                    systemPrompt: Self.systemPrompt(
                        name: payload.name,
                        taskID: payload.taskID,
                        taskAttemptID: receipt?.attemptID,
                        allowedToolNames: childAllowedToolNames,
                        selectedProfile: item.profile,
                        workingDirectory: payload.workingDirectory == nil
                            ? nil
                            : item.workingDirectory,
                        responseLanguageSection: responseLanguageSection,
                        coordinatorSections: item.coordinatorDelegation.map {
                            Self.coordinatorPromptSections(
                                allowedToolNames: childAllowedToolNames,
                                projectProfiles: $0.projectProfiles,
                                snapshot: $0.snapshot
                            )
                        }
                    ),
                    history: [],
                    cacheKey: nil,
                    allowedToolNames: childAllowedToolNames,
                    thinkingSelection: backendContext.thinkingSelection,
                    preserveThinking: false
                )
                // Propagate the parent session's prompt-skill provider so the
                // sub-agent can actually execute `skills.list` and `skills.read`
                // through its own backend executor.
                if let promptSkillToolProvider {
                    await backend.updateToolProviders(
                        [promptSkillToolProvider],
                        sessionID: sessionID
                    )
                }

                let record = Self.makeAgentRecord(
                    for: item,
                    sessionID: sessionID,
                    rootSessionID: rootSessionID,
                    receipt: receipt,
                    tasklessDelegationReservationID: reservationIDsByAgentID[id],
                    overviewBatchID: overviewBatchID,
                    backend: backend,
                    backendContext: backendContext,
                    parentAgentID: actingCoordinator?.id
                )
                // The delegated coordinator may have closed or failed during
                // the awaits above: its sub-agent is not recorded, and the
                // rollback below undoes the whole batch.
                try requireStillActive(actingCoordinator)
                mutateAgents { $0[id] = record }
                // From this point every following operation can throw. Record
                // the id first so the batch rollback also removes this record,
                // its backend/session scope and its reservation if shared-chat
                // registration rejects it at the participant limit.
                createdIDs.append(id)
                try await registerSharedChatAgent(record)

                if let prompt = payload.prompt {
                    try queuePrompt(prompt, for: id)
                }
            }
        } catch {
            // Restored before any await of the rollback, so no step can skip
            // it.
            latestOverviewBatchID = previousOverviewBatchID
            for id in createdIDs {
                // Not looked up in the registry, which may no longer hold the
                // record: every created agent joined the root room or tried
                // to, and unregistering one that never joined does nothing.
                await sharedChat.unregisterParticipant(id: id, roomID: rootSessionID)
                mutateAgents { $0.removeValue(forKey: id) }
            }
            for (id, backend) in createdBackends {
                let sessionID = "\(id)_session"
                if let taskOrchestrator {
                    await taskOrchestrator.unregisterExecutionScope(
                        executionSessionID: sessionID
                    )
                }
                await backend.updateBorrowedSubAgentToolExecutor(nil)
                await backend.shutdown()
                if let taskOrchestrator {
                    // A child without a task is registered as delegated for
                    // the life of its backend: unregister only once it has
                    // shut down.
                    await taskOrchestrator.unregisterDelegatedSession(
                        executionSessionID: sessionID
                    )
                }
            }
            if let taskOrchestrator {
                if let coordinatorItem {
                    // The reservation registered the coordinator session even
                    // if the batch failed before its backend existed. When the
                    // backend existed, the loop above already unregistered it
                    // after its shutdown and this call is a no-op. Unregistering
                    // also removes the reservation, so the release below finds
                    // nothing left to remove.
                    await taskOrchestrator.unregisterDelegatedSession(
                        executionSessionID: "\(coordinatorItem.id)_session"
                    )
                }
                // Released through the session that reserved them. A
                // forwarded batch reserved through the delegated coordinator's
                // session: the reservation went to the root while its
                // registration lasted, to that session itself once it ended,
                // and the registration may have ended since. The root is tried
                // as well, so nothing is left under either key; releasing a
                // reservation that is not there does nothing.
                let releasingSessionIDs = orchestratorSessionID == rootSessionID
                    ? [rootSessionID]
                    : [orchestratorSessionID, rootSessionID]
                for reservationID in reservationIDs {
                    for sessionID in releasingSessionIDs {
                        try? await taskOrchestrator.releaseTasklessDelegationReservation(
                            sessionID: sessionID,
                            reservationID: reservationID
                        )
                    }
                }
                for receipt in claimReceipts {
                    // A refused interruption neither replaces the error of
                    // the batch nor skips the following receipts.
                    _ = try? await taskOrchestrator.interruptAttempt(
                        sessionID: rootSessionID,
                        taskID: receipt.taskID,
                        attemptID: receipt.attemptID,
                        reason: "sub-agent batch creation failed: \(error.localizedDescription)"
                    )
                }
            }
            throw error
        }

        latestOverviewBatchID = overviewBatchID
        let snapshots = snapshots(for: createdIDs)
        var response = "Created \(snapshots.count) delegated sub-agent\(snapshots.count == 1 ? "" : "s").\n"
            + Self.renderSnapshots(snapshots)
        if !advisories.isEmpty {
            response += "\n" + advisories.joined(separator: "\n")
        }
        return response
    }
}
