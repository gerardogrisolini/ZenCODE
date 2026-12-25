//
//  DirectSubAgentRuntime+AgentCreation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 22/12/26.
//
//  The steps of one `agent.create` batch, in the order `createAgents` runs
//  them, and the rollback that undoes a batch that fails.
//

import Foundation
import ToolCore

extension DirectSubAgentRuntime {
    /// What every agent of one `agent.create` batch shares, fixed before the
    /// first of them is created.
    struct AgentCreationBatch {
        let items: [PreparedAgent]
        let rootSessionID: String
        /// The session that claims tasks and reserves taskless delegations.
        let orchestratorSessionID: String
        let delegatingSessionID: String?
        let parentAllowedToolNames: Set<String>?
        let delegatorProfileID: String?
        let delegatorProfileName: String?
        /// The delegated coordinator that creates the batch; `nil` for the
        /// root coordinator.
        let actingCoordinator: AgentRecord?
        let overviewBatchID: UUID
        let reservationIDs: [UUID]
        let reservationIDsByAgentID: [String: UUID]
        let responseLanguageSection: String?
    }

    /// What a batch has done so far. Every step records its effect here as soon
    /// as it has it, so that the rollback also finds the ones of a step that
    /// fails later.
    struct AgentCreationProgress {
        var createdIDs: [String] = []
        var createdBackends: [(sessionID: String, backend: any AgentRuntimeBackend)] = []
        var claimReceipts: [TaskClaimReceipt] = []
        /// Role-resolution notes report the chosen profile and binding; the
        /// batch appends its warnings.
        var advisories: [String]
    }

    // MARK: - Validation

    /// The items of an `agent.create`, once the session that sent them may
    /// create agents in the form they ask for.
    func validatedCreationPayloads(
        from arguments: [String: JSONValue],
        rootSessionID: String,
        actingCoordinator: AgentRecord?
    ) throws -> [RequestedAgentPayload] {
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
        return payloads
    }

    // MARK: - Reservations and claims

    /// Reserves the delegations of the items without a task, in their order.
    ///
    /// The delegated coordinator is the only item of its batch (see
    /// ``validateDelegatedCoordinatorRequest(_:requestedByRootCoordinator:)``).
    /// Its reservation also registers its session as the delegated coordinator
    /// of the root.
    func reserveDelegations(
        for prepared: [PreparedAgent],
        rootSessionID: String,
        orchestratorSessionID: String,
        parentAllowedToolNames: Set<String>?,
        actingCoordinator: AgentRecord?
    ) async throws -> [UUID] {
        if let coordinatorItem = prepared.first(where: { $0.payload.isCoordinator }) {
            return [
                try await reserveDelegatedCoordinator(
                    executionSessionID: coordinatorItem.sessionID,
                    rootSessionID: rootSessionID
                )
            ]
        }
        // Checked again after the awaits of `createAgents`: once the delegated
        // coordinator's registration ends, its session resolves to itself,
        // and a reservation made through it would outlive the batch.
        try requireStillActive(actingCoordinator)
        return try await reserveTasklessDelegationReservations(
            count: prepared.filter { $0.payload.taskID == nil }.count,
            parentAllowedToolNames: parentAllowedToolNames,
            sessionID: orchestratorSessionID
        )
    }

    /// Claims the tasks of the batch and supersedes the standby residents
    /// whose task was just claimed.
    func claimTasks(
        of batch: AgentCreationBatch,
        progress: inout AgentCreationProgress
    ) async throws {
        let claims = batch.items.compactMap { item -> TaskClaim? in
            guard let taskID = item.payload.taskID else { return nil }
            return TaskClaim(taskID: taskID, agentID: item.id, executor: .subAgent)
        }
        guard !claims.isEmpty else { return }
        guard let taskOrchestrator else {
            throw SessionTaskOrchestratorError.permissionDenied(
                "Task assignment is unavailable because no session task orchestrator is installed."
            )
        }
        // Checked again after the awaits since the reservations, as it was
        // for them: a claim through an ended registration would
        // not reach the root's task graph.
        try requireStillActive(batch.actingCoordinator)
        progress.claimReceipts = try await taskOrchestrator.claimTasks(
            sessionID: batch.orchestratorSessionID,
            claims: claims
        )
        for receipt in progress.claimReceipts {
            await supersedeStandbyResidents(claimedBy: receipt, rootSessionID: batch.rootSessionID)
        }
    }

    /// Supersedes the standby residents whose task was just claimed by a
    /// new attempt: a new attempt always wins over an old standby. Only
    /// an agent that is actually waiting (`.standby`) is closed right
    /// here; a resident whose follow-up is queued or in flight is flagged
    /// and released at turn end by `recordStandbyTurnCompletion` /
    /// `concludeTaskBoundTurn`, and an `.idle` resident (its follow-up
    /// was already denied) stops accepting messages and is reaped. This
    /// keeps the post-retry fence observable as a permission error
    /// instead of racing the agent to `.closed`.
    private func supersedeStandbyResidents(
        claimedBy receipt: TaskClaimReceipt,
        rootSessionID: String
    ) async {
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

    // MARK: - One agent

    /// Creates the agent of `item`: its backend, its place in the task graph,
    /// its session, its record, and its prompt.
    func createAgent(
        _ item: PreparedAgent,
        in batch: AgentCreationBatch,
        progress: inout AgentCreationProgress
    ) async throws {
        let context = childBackendContext(for: item, in: batch)
        let backend = try await makeChildBackend(for: item, context: context, in: batch)
        progress.createdBackends.append((item.sessionID, backend))
        let receipt = progress.claimReceipts.first { $0.agentID == item.id }
        try await registerWithTaskOrchestrator(
            item,
            backend: backend,
            receipt: receipt,
            in: batch,
            progress: &progress
        )
        // Read once: the session runs with the installed skills of the profile
        // and the batch warns about the ones that are not installed.
        let skills = Self.promptSkills(declaredBy: item.profile)
        if !skills.notInstalled.isEmpty {
            progress.advisories.append(
                "Warning: agent \"\(item.payload.name)\" uses profile \"\(item.profile.name)\", "
                    + "which declares skills that are not installed: "
                    + "\(skills.notInstalled.joined(separator: ", "))."
            )
        }
        await openSession(
            of: item,
            on: backend,
            context: context,
            receipt: receipt,
            promptSkills: skills.installed,
            in: batch
        )

        let record = Self.makeAgentRecord(
            for: item,
            sessionID: item.sessionID,
            rootSessionID: batch.rootSessionID,
            receipt: receipt,
            tasklessDelegationReservationID: batch.reservationIDsByAgentID[item.id],
            overviewBatchID: batch.overviewBatchID,
            backend: backend,
            backendContext: context,
            parentAgentID: batch.actingCoordinator?.id
        )
        // The delegated coordinator may have closed or failed during
        // the awaits above: its sub-agent is not recorded, and the
        // rollback undoes the whole batch.
        try requireStillActive(batch.actingCoordinator)
        mutateAgents { $0[item.id] = record }
        // From this point every following operation can throw. Record
        // the id first so the batch rollback also removes this record,
        // its backend/session scope and its reservation if shared-chat
        // registration rejects it at the participant limit.
        progress.createdIDs.append(item.id)
        try await registerSharedChatAgent(record)

        if let prompt = item.payload.prompt {
            try queuePrompt(prompt, for: item.id, origin: .assignment)
        }
    }

    private func childBackendContext(
        for item: PreparedAgent,
        in batch: AgentCreationBatch
    ) -> BackendContext {
        // The child that inherits the coordinator's restricted grant
        // (see `SubAgentToolGrant.resolve`) inherits, by feature ID,
        // the features exposed to the delegating session too.
        let inheritsFeatureExposures = batch.parentAllowedToolNames != nil
            && SubAgentToolGrant.inheritsParentToolGrant(
                profile: item.profile,
                parentProfileID: batch.delegatorProfileID,
                parentProfileName: batch.delegatorProfileName
            )
        return Self.backendContext(
            for: item.payload,
            profile: item.profile
        )
        .injecting(
            sharedChat: sharedChat,
            sharedChatSenderID: item.id,
            sharedChatRoomID: batch.rootSessionID,
            delegatingSessionID: batch.delegatingSessionID,
            inheritsFeatureExposures: inheritsFeatureExposures,
            isDelegatedCoordinator: item.payload.isCoordinator
        )
    }

    /// Makes the backend of `item` and connects it to this runtime. Only the
    /// factory can fail, before there is a backend to roll back.
    private func makeChildBackend(
        for item: PreparedAgent,
        context: BackendContext,
        in batch: AgentCreationBatch
    ) async throws -> any AgentRuntimeBackend {
        let backend = try backendFactory(context)
        let runtime = self
        let id = item.id
        let rootSessionID = batch.rootSessionID
        await backend.updateBorrowedSubAgentToolExecutor { toolCall in
            try await runtime.executeBorrowedSubAgentTool(
                senderID: id,
                rootSessionID: rootSessionID,
                toolCall: toolCall
            )
        }
        await synchronizeSubAgentToolEventHandler(with: backend)
        if item.payload.taskID == nil {
            // Hands the language source to the child's own sub-agent
            // runtime. That runtime refuses `agent.create` (the
            // defensive guard at the top of `validatedCreationPayloads`): the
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
        return backend
    }

    /// Installs the task orchestrator on the backend of `item` and registers
    /// its session: as delegated without a task, in the scope of its attempt
    /// with one.
    private func registerWithTaskOrchestrator(
        _ item: PreparedAgent,
        backend: any AgentRuntimeBackend,
        receipt: TaskClaimReceipt?,
        in batch: AgentCreationBatch,
        progress: inout AgentCreationProgress
    ) async throws {
        guard let taskOrchestrator else { return }
        let payload = item.payload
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
                executionSessionID: item.sessionID,
                rootSessionID: batch.rootSessionID
            )
        }

        guard let receipt else { return }
        if let capability = payload.capability,
           let taskView = try? await taskOrchestrator.task(
               sessionID: batch.rootSessionID,
               taskID: receipt.taskID,
               graphID: receipt.graphID
           ),
           taskView.task.complexity > capability {
            progress.advisories.append(Self.capabilityGapAdvisory(
                taskID: receipt.taskID,
                taskComplexity: taskView.task.complexity,
                capability: capability,
                payload: payload,
                profile: item.profile
            ))
        }
        try await taskOrchestrator.registerExecutionScope(
            executionSessionID: item.sessionID,
            scope: TaskExecutionScope(
                rootSessionID: batch.rootSessionID,
                graphID: receipt.graphID,
                taskID: receipt.taskID,
                attemptID: receipt.attemptID
            )
        )
    }

    private func openSession(
        of item: PreparedAgent,
        on backend: any AgentRuntimeBackend,
        context: BackendContext,
        receipt: TaskClaimReceipt?,
        promptSkills: [PromptSkill],
        in batch: AgentCreationBatch
    ) async {
        let payload = item.payload
        await backend.createSession(
            id: item.sessionID,
            cwd: item.workingDirectory.path,
            systemPrompt: Self.systemPrompt(
                name: payload.name,
                taskID: payload.taskID,
                taskAttemptID: receipt?.attemptID,
                allowedToolNames: item.allowedToolNames,
                selectedProfile: item.profile,
                workingDirectory: payload.workingDirectory == nil
                    ? nil
                    : item.workingDirectory,
                responseLanguageSection: batch.responseLanguageSection,
                coordinatorSections: item.coordinatorDelegation.map {
                    Self.coordinatorPromptSections(
                        allowedToolNames: item.allowedToolNames,
                        projectProfiles: $0.projectProfiles,
                        snapshot: $0.snapshot
                    )
                }
            ),
            history: [],
            cacheKey: nil,
            allowedToolNames: item.allowedToolNames,
            thinkingSelection: context.thinkingSelection,
            preserveThinking: false
        )
        // The child runs with the prompt skills of its own profile: nothing
        // is inherited from the delegating session, nor merged with its
        // selection, at any delegation depth. The list is a snapshot taken at
        // creation. The provider is registered even when it is empty, since
        // `skills.list` and `skills.read` are intrinsic tools of every child.
        await backend.updateToolProviders(
            [PromptSkillSessionProvider(skills: promptSkills)
                .asToolProvider()],
            sessionID: item.sessionID
        )
    }

    /// The installed skills `profile` declares, in catalog order, derived as
    /// for a session of that profile, and the declared names that are not
    /// installed. A profile that declares none has neither, without reading the
    /// catalog.
    static func promptSkills(
        declaredBy profile: AgentProfile
    ) -> (installed: [PromptSkill], notInstalled: [String]) {
        guard !profile.skills.isEmpty else {
            return ([], [])
        }
        let availableSkills = PromptSkillCatalog.discoverSkills(
            searchRoots: PromptSkillCatalog.appCatalogSearchRoots()
        )
        let skillNames = profile.selectedSkillNames(availableSkills: availableSkills)
        return (
            availableSkills.filter { skillNames.contains($0.canonicalName) },
            profile.uninstalledSkillNames(availableSkills: availableSkills)
        )
    }

    // MARK: - Rollback

    /// Undoes what `progress` records of a batch that failed with `error`, and
    /// its reservations.
    func rollBackAgentCreation(
        _ batch: AgentCreationBatch,
        progress: AgentCreationProgress,
        error: Error
    ) async {
        for id in progress.createdIDs {
            // Not looked up in the registry, which may no longer hold the
            // record: every created agent joined the root room or tried
            // to, and unregistering one that never joined does nothing.
            await sharedChat.unregisterParticipant(id: id, roomID: batch.rootSessionID)
            mutateAgents { $0.removeValue(forKey: id) }
        }
        for (sessionID, backend) in progress.createdBackends {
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
            await releaseClaims(of: batch, progress: progress, error: error, from: taskOrchestrator)
        }
    }

    /// Gives back to the orchestrator the reservations and the task attempts
    /// of a failed batch whose backends have shut down.
    private func releaseClaims(
        of batch: AgentCreationBatch,
        progress: AgentCreationProgress,
        error: Error,
        from taskOrchestrator: SessionTaskOrchestrator
    ) async {
        if let coordinatorItem = batch.items.first(where: { $0.payload.isCoordinator }) {
            // The reservation registered the coordinator session even
            // if the batch failed before its backend existed. When the
            // backend existed, `rollBackAgentCreation` already unregistered it
            // after its shutdown and this call is a no-op. Unregistering
            // also removes the reservation, so the release below finds
            // nothing left to remove.
            await taskOrchestrator.unregisterDelegatedSession(
                executionSessionID: coordinatorItem.sessionID
            )
        }
        // Released through the session that reserved them. A
        // forwarded batch reserved through the delegated coordinator's
        // session: the reservation went to the root while its
        // registration lasted, to that session itself once it ended,
        // and the registration may have ended since. The root is tried
        // as well, so nothing is left under either key; releasing a
        // reservation that is not there does nothing.
        let releasingSessionIDs = batch.orchestratorSessionID == batch.rootSessionID
            ? [batch.rootSessionID]
            : [batch.orchestratorSessionID, batch.rootSessionID]
        for reservationID in batch.reservationIDs {
            for sessionID in releasingSessionIDs {
                try? await taskOrchestrator.releaseTasklessDelegationReservation(
                    sessionID: sessionID,
                    reservationID: reservationID
                )
            }
        }
        for receipt in progress.claimReceipts {
            // A refused interruption neither replaces the error of
            // the batch nor skips the following receipts.
            _ = try? await taskOrchestrator.interruptAttempt(
                sessionID: batch.rootSessionID,
                taskID: receipt.taskID,
                attemptID: receipt.attemptID,
                reason: "sub-agent batch creation failed: \(error.localizedDescription)"
            )
        }
    }
}
