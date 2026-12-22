//
//  DirectSubAgentRuntime+AgentPreparation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import ToolCore

extension DirectSubAgentRuntime {
    /// Resolves the directory, profile, model binding, and tool grant of every
    /// item against one catalog snapshot. Synchronous: `createAgents` runs it
    /// under the manifest lock when the runtime coordinates live manifest
    /// reads. The grant is resolved here so that a delegated coordinator whose
    /// profile cannot create sub-agents is refused before any reservation,
    /// task claim, or backend exists.
    ///
    /// An item named by `profile` uses the delegator's own agents: the profile
    /// must be visible to `workingDirectory`, the delegator's project, wherever
    /// the item works. The delegated coordinator, the one item named by
    /// `profileRole`, uses the agents of the project it works in: its role
    /// resolves among the profiles visible to its own directory, which its
    /// prompt then lists for its delegation by name.
    ///
    /// The grant derives from `delegatorProfileID` and `delegatorProfileName`,
    /// the profile of the session that delegates. Every item stays inside
    /// `workingDirectory`, whoever delegates.
    func prepareAgents(
        _ payloads: [RequestedAgentPayload],
        workingDirectory: URL,
        parentAllowedToolNames: Set<String>?,
        delegatorProfileID: String?,
        delegatorProfileName: String?
    ) throws -> [PreparedAgent] {
        // Capture one authoritative snapshot so every agent in this batch
        // uses the same provider identities through backend creation.
        let catalogSnapshot = self.coordinatesLiveManifestReads
            ? AgentDelegationCatalog.liveSnapshotUnlocked(
                fileManager: .default
            )
            : self.modelCatalogProvider()
        // The delegated coordinator's role chooses among the configured
        // profiles, and its prompt lists the ones visible to its project; read
        // them once per batch and only when needed.
        let roleCatalog = payloads.contains { $0.profileRole != nil || $0.isCoordinator }
            ? self.profileCatalogProvider()
            : []
        // Only profiles visible to a project may be delegated to: its saved
        // selection, or the system profiles when there is none. The selection
        // is read once per distinct directory.
        var projectSelections: [String: Set<String>?] = [:]
        func projectSelection(of directory: URL) -> Set<String>? {
            if let cached = projectSelections[directory.path] {
                return cached
            }
            let selection = ProjectAgentSelectionStore.load(workspaceRootURL: directory)
            projectSelections[directory.path] = selection
            return selection
        }
        return try payloads.enumerated().map { offset, payload in
            let itemDirectory = try payload.workingDirectory.map {
                try Self.resolvedAgentWorkingDirectory(
                    $0,
                    coordinatorDirectory: workingDirectory
                )
            } ?? workingDirectory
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
                let resolution = try Self.resolvingProfileRole(
                    for: payload,
                    role: profileRole,
                    profiles: roleCatalog,
                    projectSelection: projectSelection(of: itemDirectory),
                    projectPath: ProjectAgentSelectionStore.workspacePath(
                        workspaceRootURL: itemDirectory
                    ),
                    snapshot: catalogSnapshot
                )
                resolved = (resolution.payload, resolution.profile, resolution.note)
            } else {
                guard let profileReference = payload.profileReference?.nilIfBlank else {
                    throw DirectSubAgentRuntimeError.missingArgument("profile")
                }
                guard let profile = self.profileResolver(payload) else {
                    throw DirectSubAgentRuntimeError.agentProfileNotFound(profileReference)
                }
                // The Assistant is the main session's agent, never a
                // sub-agent: no roster lists it.
                guard !profile.isAssistant else {
                    throw DirectSubAgentRuntimeError.invalidArgument(
                        "agent.create cannot delegate to the Assistant profile '\(profile.displayName)': "
                            + "delegate to a profile listed in the roster"
                    )
                }
                guard ProjectAgentSelectionStore.isAssociated(
                    profile,
                    selection: projectSelection(of: workingDirectory)
                ) else {
                    throw DirectSubAgentRuntimeError.agentProfileNotAssociatedWithProject(
                        profileReference,
                        ProjectAgentSelectionStore.workspacePath(
                            workspaceRootURL: workingDirectory
                        )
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
            var coordinatorDelegation: CoordinatorDelegation?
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
                // The coordinator delegates by name in its own working
                // directory, so its prompt lists the profiles visible to that
                // project, with the bindings of this batch's snapshot.
                coordinatorDelegation = CoordinatorDelegation(
                    projectProfiles: ProjectAgentSelectionStore.filter(
                        roleCatalog,
                        selection: projectSelection(of: itemDirectory)
                    ),
                    snapshot: catalogSnapshot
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
                coordinatorDelegation: coordinatorDelegation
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

    /// The warning reported when an item's task is more complex than the
    /// capability of the model binding its agent uses. Only an item named by
    /// `profile` carries a task: the delegated coordinator, the one item named
    /// by `profileRole`, never does.
    static func capabilityGapAdvisory(
        taskID: String,
        taskComplexity: Int,
        capability: Int,
        payload: RequestedAgentPayload,
        profile: AgentProfile
    ) -> String {
        "Warning: task \"\(taskID)\" has complexity "
            + "\(taskComplexity) but agent \"\(payload.name)\" "
            + "uses profile \"\(profile.name)\" with "
            + "model \"\(payload.modelID ?? "unknown")\" at capability "
            + "\(capability)/10, a capability gap of "
            + "\(taskComplexity - capability). Use this profile only when no "
            + "role-compatible profile with the required tool access has "
            + "sufficient capability; otherwise select the lowest-capability "
            + "compatible profile that meets the task complexity."
    }

    /// The registry record of an agent that has just been created: idle, or
    /// queued when its item carries a prompt. `parentAgentID` is the delegated
    /// coordinator that created it, `nil` for the root session. The record
    /// keeps the delegation identity of `backendContext`, which its executor
    /// received.
    static func makeAgentRecord(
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
            taskGraphID: receipt?.graphID,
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
            thinkingSelection: backendContext.thinkingSelection,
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

    /// Validates the form of every item against the session that delegates,
    /// after ``validateDelegatedCoordinatorRequest(_:requestedByRootCoordinator:)``.
    ///
    /// - With `createsDelegatedCoordinatorOnly`, a root session whose profile
    ///   is the Assistant, each item must be the delegated coordinator, by
    ///   role: `coordinator: true` and a `profileRole` of any role, `generic`
    ///   included (it resolves among the custom `generic` profiles, never the
    ///   Assistant), without `profile` or `model`. Being the only item, without
    ///   `taskID`, was checked before.
    /// - Otherwise, any other root session, custom `generic` profiles
    ///   included, and the delegated coordinator, whatever its role: every
    ///   item delegates by name, and `profileRole` and `coordinator` are
    ///   refused.
    ///
    /// Every refusal is an `invalidArgument` that states the expected form.
    static func validateDelegationForm(
        _ payloads: [RequestedAgentPayload],
        createsDelegatedCoordinatorOnly: Bool
    ) throws {
        for payload in payloads {
            if createsDelegatedCoordinatorOnly {
                guard payload.isCoordinator,
                      payload.profileRole != nil,
                      payload.profileReference == nil,
                      payload.requestedModelID == nil else {
                    throw DirectSubAgentRuntimeError.invalidArgument(
                        "agent.create in this session only creates a delegated coordinator: send one "
                            + "agents item with coordinator true, profileRole (a role whose profile can "
                            + "create sub-agents, such as developer) and the "
                            + "whole request as prompt, plus workingDirectory for the destination folder "
                            + "of the request; "
                            + "profile, model, and taskID are not available"
                    )
                }
            } else {
                guard payload.profileRole == nil, !payload.isCoordinator else {
                    throw DirectSubAgentRuntimeError.invalidArgument(
                        "agent.create delegates by name in this session: send profile with the exact "
                            + "roster name, plus model when that profile lists bindings; profileRole and "
                            + "coordinator are not available"
                    )
                }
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
    func requireStillActive(_ coordinator: AgentRecord?) throws {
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
