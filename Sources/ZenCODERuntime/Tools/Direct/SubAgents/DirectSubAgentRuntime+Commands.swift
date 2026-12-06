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
    private struct PreparedAgent {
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
        /// For the delegated coordinator item (`coordinator: true`), the
        /// profiles visible to its working directory, which its prompt offers
        /// for role delegation; `nil` for any other item.
        let coordinatorProjectProfiles: [AgentProfile]?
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
    /// has just resolved it. Its items are refused `coordinator`, `profile`,
    /// and `model`; the working directory resolves inside its own, the grant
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
        if actingCoordinator != nil {
            try Self.validateDelegatedCoordinatorItems(payloads)
        }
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
        // Role-based items bound to a task are resolved against the task's own
        // complexity, read before the synchronous preparation below.
        var complexityByTaskID: [String: Int] = [:]
        for payload in payloads where payload.profileRole != nil {
            guard let taskID = payload.taskID else { continue }
            guard let taskOrchestrator else {
                throw SessionTaskOrchestratorError.permissionDenied(
                    "Task assignment is unavailable because no session task orchestrator is installed."
                )
            }
            complexityByTaskID[taskID] = try await taskOrchestrator.task(
                sessionID: rootSessionID,
                taskID: taskID
            ).task.complexity
        }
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
                complexityByTaskID: complexityByTaskID,
                workingDirectory: workingDirectory,
                parentAllowedToolNames: parentAllowedToolNames,
                delegatorProfileID: delegatorProfileID,
                delegatorProfileName: delegatorProfileName,
                isActingCoordinator: actingCoordinator != nil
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
                        coordinatorSections: item.coordinatorProjectProfiles.map {
                            Self.coordinatorPromptSections(
                                allowedToolNames: childAllowedToolNames,
                                projectProfiles: $0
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

    /// Resolves the directory, profile, model binding, and tool grant of every
    /// item against one catalog snapshot. Synchronous: `createAgents` runs it
    /// under the manifest lock when the runtime coordinates live manifest
    /// reads. The grant is resolved here so that a delegated coordinator whose
    /// profile cannot create sub-agents is refused before any reservation,
    /// task claim, or backend exists.
    ///
    /// The grant derives from `delegatorProfileID` and `delegatorProfileName`,
    /// the profile of the session that delegates. With `isActingCoordinator`
    /// (the delegated coordinator delegates) every item stays inside
    /// `workingDirectory`, whatever the root profile's
    /// ``AgentProfileRole/worksAcrossProjects``.
    private func prepareAgents(
        _ payloads: [RequestedAgentPayload],
        complexityByTaskID: [String: Int],
        workingDirectory: URL,
        parentAllowedToolNames: Set<String>?,
        delegatorProfileID: String?,
        delegatorProfileName: String?,
        isActingCoordinator: Bool
    ) throws -> [PreparedAgent] {
        // Capture one authoritative snapshot so every agent in this batch
        // uses the same provider identities through backend creation.
        let catalogSnapshot = self.coordinatesLiveManifestReads
            ? AgentDelegationCatalog.liveSnapshotUnlocked(
                fileManager: .default
            )
            : self.modelCatalogProvider()
        // Role-based items choose among the configured profiles, and a
        // delegated coordinator learns the ones visible to its project; read
        // them once per batch and only when needed.
        let roleCatalog = payloads.contains { $0.profileRole != nil || $0.isCoordinator }
            ? self.profileCatalogProvider()
            : []
        // Only profiles visible to the item's project may be delegated to:
        // the saved selection, or the system profiles when there is none.
        // The selection is read once per distinct directory.
        var projectSelections: [String: Set<String>?] = [:]
        return try payloads.enumerated().map { offset, payload in
            // A coordinator that works across projects delegates to known
            // projects; any other, and always the delegated coordinator, stays
            // inside its own working directory.
            let itemDirectory = if !isActingCoordinator,
                                   parentProfileRole?.worksAcrossProjects == true {
                try Self.resolvedKnownProjectDirectory(
                    payload.workingDirectory,
                    profileRole: payload.profileRole,
                    coordinatorDirectory: workingDirectory
                )
            } else {
                try payload.workingDirectory.map {
                    try Self.resolvedAgentWorkingDirectory(
                        $0,
                        coordinatorDirectory: workingDirectory
                    )
                } ?? workingDirectory
            }
            let projectSelection: Set<String>?
            if let cached = projectSelections[itemDirectory.path] {
                projectSelection = cached
            } else {
                projectSelection = ProjectAgentSelectionStore.load(
                    workspaceRootURL: itemDirectory
                )
                projectSelections[itemDirectory.path] = projectSelection
            }
            let projectPath = ProjectAgentSelectionStore.workspacePath(
                workspaceRootURL: itemDirectory
            )
            let id = "agent_\(UUID().uuidString.lowercased())"

            let resolved: (payload: RequestedAgentPayload, profile: AgentProfile, note: String?)
            if let profileRole = payload.profileRole {
                guard payload.profileReference == nil else {
                    throw DirectSubAgentRuntimeError.invalidArgument(
                        "agent.create profile and profileRole are mutually exclusive"
                    )
                }
                guard payload.requestedModelID == nil else {
                    throw DirectSubAgentRuntimeError.invalidArgument(
                        "agent.create model cannot be combined with profileRole"
                    )
                }
                guard let complexity = payload.taskID.flatMap({ complexityByTaskID[$0] })
                    ?? payload.complexity else {
                    throw DirectSubAgentRuntimeError.missingArgument("complexity")
                }
                let resolution = try Self.resolvingProfileRole(
                    for: payload,
                    role: profileRole,
                    complexity: complexity,
                    profiles: roleCatalog,
                    projectSelection: projectSelection,
                    projectPath: projectPath,
                    snapshot: catalogSnapshot
                )
                resolved = (resolution.payload, resolution.profile, resolution.note)
            } else {
                guard let profileReference = payload.profileReference?.nilIfBlank else {
                    throw DirectSubAgentRuntimeError.missingArgument("profile or profileRole")
                }
                guard let profile = self.profileResolver(payload) else {
                    throw DirectSubAgentRuntimeError.agentProfileNotFound(profileReference)
                }
                guard ProjectAgentSelectionStore.isAssociated(
                    profile,
                    selection: projectSelection
                ) else {
                    throw DirectSubAgentRuntimeError.agentProfileNotAssociatedWithProject(
                        profileReference,
                        projectPath
                    )
                }
                resolved = (
                    try Self.resolvingModelBinding(
                        for: payload,
                        profile: profile,
                        snapshot: catalogSnapshot
                    ),
                    profile,
                    nil
                )
            }

            let allowedToolNames = SubAgentToolGrant.resolve(
                parentAllowedToolNames: parentAllowedToolNames,
                parentProfileID: delegatorProfileID,
                parentProfileName: delegatorProfileName,
                profile: resolved.profile,
                isTaskBound: resolved.payload.taskID != nil
            )
            var coordinatorProjectProfiles: [AgentProfile]?
            if resolved.payload.isCoordinator {
                guard DirectToolExecutor.isAllowed(
                    "agent.create",
                    allowedToolNames: allowedToolNames
                ) else {
                    throw DirectSubAgentRuntimeError.invalidArgument(
                        "agent.create coordinator requires a profile that grants agent.create "
                            + "(the sub-agents tools); profile '\(resolved.profile.displayName)' does not"
                    )
                }
                // The coordinator delegates in its own working directory, so
                // its prompt offers the profiles visible to that project.
                coordinatorProjectProfiles = ProjectAgentSelectionStore.filter(
                    roleCatalog,
                    selection: projectSelection
                )
            }
            return PreparedAgent(
                offset: offset,
                payload: resolved.payload,
                id: id,
                profile: resolved.profile,
                workingDirectory: itemDirectory,
                note: resolved.note,
                allowedToolNames: allowedToolNames,
                coordinatorProjectProfiles: coordinatorProjectProfiles
            )
        }
    }

    /// Resolves an `agent.create` `workingDirectory`: `~` is expanded and a
    /// relative path is taken from the coordinator's directory. Both paths are
    /// standardized with symlinks resolved only to verify that the result is an
    /// existing directory equal to or inside the coordinator's directory. The
    /// returned URL is expressed under the coordinator's own (unresolved) path,
    /// whose folder name `ProjectStorageKey` keys the project selection and
    /// memory on, so a child sees the same project selection and memory as a
    /// `zen` launched in that directory; a directory equal to the root returns
    /// it unchanged.
    static func resolvedAgentWorkingDirectory(
        _ value: String,
        coordinatorDirectory: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        let expandedPath = NSString(string: value).expandingTildeInPath
        let candidate = expandedPath.hasPrefix("/")
            ? URL(fileURLWithPath: expandedPath, isDirectory: true)
            : coordinatorDirectory.appendingPathComponent(expandedPath, isDirectory: true)
        let resolved = candidate.standardizedFileURL.resolvingSymlinksInPath()
        let root = coordinatorDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: resolved.path, isDirectory: &isDirectory),
              isDirectory.boolValue,
              resolved.path == root.path || resolved.path.hasPrefix(rootPrefix) else {
            throw DirectSubAgentRuntimeError.invalidArgument(
                "agent.create workingDirectory must be an existing directory inside "
                    + "\(coordinatorDirectory.standardizedFileURL.path): \(value)"
            )
        }
        guard resolved.path != root.path else { return coordinatorDirectory }
        let relativePath = String(resolved.path.dropFirst(rootPrefix.count))
        return coordinatorDirectory.standardizedFileURL
            .appendingPathComponent(relativePath, isDirectory: true)
            .standardizedFileURL
    }

    /// Resolves the `workingDirectory` of an item created by a coordinator
    /// that works across projects (``AgentProfileRole/worksAcrossProjects``):
    /// the name or the absolute path of a known project (see ``KnownProjects``),
    /// whose folder the sub-agent works in. The folder of the coordinator does
    /// not limit it. Only an item with the `builder` role may omit it, and then
    /// works in the coordinator's directory.
    static func resolvedKnownProjectDirectory(
        _ value: String?,
        profileRole: AgentProfileRole?,
        coordinatorDirectory: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        guard let value = value?.nilIfBlank else {
            guard profileRole == .builder else {
                throw DirectSubAgentRuntimeError.invalidArgument(
                    "agent.create workingDirectory is required: pass the name or the absolute path "
                        + "of a known project (see Known projects). Only an item with "
                        + "profileRole \"builder\" may omit it."
                )
            }
            return coordinatorDirectory
        }
        do {
            let project = try KnownProjects.resolve(value, fileManager: fileManager)
            return URL(fileURLWithPath: project.path, isDirectory: true)
        } catch let error as KnownProjectResolutionError {
            throw DirectSubAgentRuntimeError.invalidArgument(
                "agent.create workingDirectory: \(error.errorDescription ?? "\(error)")"
            )
        }
    }

    /// The warning reported when an item's task is more complex than the
    /// capability of the model binding its agent uses.
    private static func capabilityGapAdvisory(
        taskID: String,
        taskComplexity: Int,
        capability: Int,
        payload: RequestedAgentPayload,
        profile: AgentProfile
    ) -> String {
        let capabilityGap = taskComplexity - capability
        if let profileRole = payload.profileRole {
            // The runtime chose the profile and binding, so the
            // coordinator has no other choice to make here.
            return "Warning: task \"\(taskID)\" has complexity "
                + "\(taskComplexity) but profileRole "
                + "\"\(profileRole.rawValue)\" for agent "
                + "\"\(payload.name)\" resolved to profile "
                + "\"\(profile.name)\" with model "
                + "\"\(payload.modelID ?? "unknown")\" at capability "
                + "\(capability)/10, a capability gap of \(capabilityGap); "
                + "no authorized binding with this role meets the "
                + "complexity in this project."
        }
        return "Warning: task \"\(taskID)\" has complexity "
            + "\(taskComplexity) but agent \"\(payload.name)\" "
            + "uses profile \"\(profile.name)\" with "
            + "model \"\(payload.modelID ?? "unknown")\" at capability "
            + "\(capability)/10, a capability gap of "
            + "\(capabilityGap). Use this profile only when no "
            + "role-compatible profile with the required tool access has "
            + "sufficient capability; otherwise select the lowest-capability "
            + "compatible profile that meets the task complexity."
    }

    /// The registry record of an agent that has just been created: idle, or
    /// queued when its item carries a prompt. `parentAgentID` is the delegated
    /// coordinator that created it, `nil` for the root session. The record
    /// keeps the delegation identity of `backendContext`, which its executor
    /// received.
    private static func makeAgentRecord(
        for item: PreparedAgent,
        sessionID: String,
        rootSessionID: String,
        receipt: TaskClaimReceipt?,
        tasklessDelegationReservationID: UUID?,
        overviewBatchID: UUID,
        backend: any AgentRuntimeBackend,
        backendContext: BackendContext,
        parentAgentID: String?
    ) -> AgentRecord {
        let payload = item.payload
        let now = Date()
        return AgentRecord(
            id: item.id,
            sessionID: sessionID,
            rootSessionID: rootSessionID,
            taskID: payload.taskID,
            taskAttemptID: receipt?.attemptID,
            taskAttemptOrdinal: receipt?.ordinal,
            tasklessDelegationReservationID: tasklessDelegationReservationID,
            name: payload.name.nilIfBlank ?? "sub-agent-\(item.offset + 1)",
            profileID: item.profile.id,
            profileName: item.profile.name,
            profileRole: item.profile.role,
            parentAgentID: parentAgentID,
            isDelegatedCoordinator: payload.isCoordinator,
            delegatingSessionID: backendContext.delegatingSessionID,
            inheritsFeatureExposures: backendContext.inheritsFeatureExposures,
            workingDirectory: item.workingDirectory,
            allowedToolNames: item.allowedToolNames,
            overviewBatchID: overviewBatchID,
            backend: backend,
            createdAt: now,
            updatedAt: now,
            status: payload.prompt == nil ? .idle : .queued,
            pendingPrompts: [],
            latestOutput: nil,
            latestError: nil,
            configuredModelID: backendContext.modelID,
            modelID: backendContext.modelID,
            runTask: nil
        )
    }

    /// Validates the delegated coordinator request (`coordinator: true`) of a
    /// batch, in this order: only the root coordinator may make it
    /// (`requestedByRootCoordinator`), the item is the only one of its batch,
    /// and it carries no `taskID`. A batch without the request passes
    /// unchanged. Every refusal is an `invalidArgument`.
    static func validateDelegatedCoordinatorRequest(
        _ payloads: [RequestedAgentPayload],
        requestedByRootCoordinator: Bool
    ) throws {
        guard payloads.contains(where: \.isCoordinator) else { return }
        guard requestedByRootCoordinator else {
            throw DirectSubAgentRuntimeError.invalidArgument(
                "agent.create coordinator is available only to the root coordinator"
            )
        }
        guard payloads.count == 1 else {
            throw DirectSubAgentRuntimeError.invalidArgument(
                "agent.create coordinator: true must be the only item of the batch"
            )
        }
        guard payloads[0].taskID == nil else {
            throw DirectSubAgentRuntimeError.invalidArgument(
                "agent.create coordinator cannot be combined with taskID"
            )
        }
    }

    /// Validates the items of an `agent.create` forwarded by the delegated
    /// coordinator, in order: it delegates by role only, so an item naming a
    /// `profile` is refused, then one naming a `model`. Each refusal is an
    /// `invalidArgument`. The `coordinator` request is refused before, by
    /// ``validateDelegatedCoordinatorRequest(_:requestedByRootCoordinator:)``.
    static func validateDelegatedCoordinatorItems(
        _ payloads: [RequestedAgentPayload]
    ) throws {
        for payload in payloads {
            guard payload.profileReference == nil else {
                throw DirectSubAgentRuntimeError.invalidArgument(
                    "agent.create profile is not available to a delegated coordinator: "
                        + "pass profileRole and complexity"
                )
            }
            guard payload.requestedModelID == nil else {
                throw DirectSubAgentRuntimeError.invalidArgument(
                    "agent.create model is not available to a delegated coordinator: "
                        + "the runtime selects the binding"
                )
            }
        }
    }

    /// The denial for an `agent.create` forwarded by the delegated
    /// coordinator `id` once it is no longer the active delegated coordinator
    /// of its root session (closed or failed).
    static func inactiveDelegatedCoordinatorDenial(id: String) -> SessionTaskOrchestratorError {
        .permissionDenied(
            "Delegated coordinator '\(id)' is no longer active, so its agent.create was not completed."
        )
    }

    /// Throws ``inactiveDelegatedCoordinatorDenial(id:)`` when `coordinator`
    /// is no longer the active delegated coordinator of its root session (see
    /// ``activeDelegatedCoordinator(rootSessionID:)``); `nil`, the root
    /// coordinator creating, always passes.
    private func requireStillActive(_ coordinator: AgentRecord?) throws {
        guard let coordinator,
              activeDelegatedCoordinator(rootSessionID: coordinator.rootSessionID)?.id != coordinator.id else {
            return
        }
        throw Self.inactiveDelegatedCoordinatorDenial(id: coordinator.id)
    }

    /// Reserves the delegated coordinator of `rootSessionID` for the session
    /// `executionSessionID` (see
    /// ``SessionTaskOrchestrator/reserveDelegatedCoordinator(rootSessionID:executionSessionID:)``),
    /// which also registers that session as delegated, and returns the
    /// reservation ID. Without a task orchestrator there is no task graph to
    /// delegate, so the request is refused.
    func reserveDelegatedCoordinator(
        executionSessionID: String,
        rootSessionID: String
    ) async throws -> UUID {
        guard let taskOrchestrator else {
            throw SessionTaskOrchestratorError.permissionDenied(
                "agent.create coordinator is unavailable because no session task orchestrator is installed: "
                    + "there is no task graph to delegate."
            )
        }
        return try await taskOrchestrator.reserveDelegatedCoordinator(
            rootSessionID: rootSessionID,
            executionSessionID: executionSessionID
        )
    }

    /// The delegated coordinator of `rootSessionID` that is still alive: the
    /// agent created with `coordinator: true` for that root whose status is
    /// neither `closed` nor `failed`, or `nil` when there is none.
    ///
    /// `first` is deterministic although the registry is unordered: a root
    /// has at most one such agent. Each is created only after the
    /// orchestrator reserves it, at most one per root
    /// (``SessionTaskOrchestrator/reserveDelegatedCoordinator(rootSessionID:executionSessionID:)``),
    /// and the runtime gives the reservation back
    /// (``endDelegatedCoordination(of:)``) only once it is closed or failed,
    /// that is once it no longer matches here.
    func activeDelegatedCoordinator(rootSessionID: String) -> AgentRecord? {
        agents.values.first {
            $0.isDelegatedCoordinator
                && $0.rootSessionID == rootSessionID
                && $0.status != .closed
                && $0.status != .failed
        }
    }

    /// Reserves `tasklessCount` taskless delegations for the root session that
    /// `sessionID` resolves to: the root session itself, or the session of
    /// its delegated coordinator.
    func reserveTasklessDelegationReservations(
        count tasklessCount: Int,
        parentAllowedToolNames: Set<String>?,
        sessionID: String
    ) async throws -> [UUID] {
        guard tasklessCount > 0,
              let taskOrchestrator else {
            return []
        }

        do {
            return try await taskOrchestrator.reserveTasklessDelegations(
                sessionID: sessionID,
                count: tasklessCount,
                requiresExclusiveAccess: SystemPromptBuilder.taskWorkflowToolsAreAvailable(
                    parentAllowedToolNames
                )
            )
        } catch let error as SessionTaskOrchestratorError {
            switch error {
            case let .tasklessDelegationRequiresTaskID(graphID):
                throw DirectSubAgentRuntimeError.taskIDRequiredForActiveTaskGraph(graphID)
            case .tasklessDelegationConflict:
                throw DirectSubAgentRuntimeError.taskGraphRequiredForCoordinatedDelegation
            default:
                throw error
            }
        }
    }
}
