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
    /// reads.
    ///
    /// Every profile must be visible to `workingDirectory`, the coordinator's
    /// project, and every item stays inside that directory.
    func prepareAgents(
        _ payloads: [RequestedAgentPayload],
        workingDirectory: URL,
        parentAllowedToolNames: Set<String>?
    ) throws -> [PreparedAgent] {
        // Capture one authoritative snapshot so every agent in this batch
        // uses the same provider identities through backend creation.
        let catalogSnapshot = self.coordinatesLiveManifestReads
            ? AgentDelegationCatalog.liveSnapshotUnlocked(
                fileManager: .default
            )
            : self.modelCatalogProvider()
        // Only profiles visible to the project may be delegated to: its saved
        // selection, or the system profiles when there is none.
        let projectSelection = ProjectAgentSelectionStore.load(workspaceRootURL: workingDirectory)
        return try payloads.enumerated().map { offset, payload in
            let itemDirectory = try payload.workingDirectory.map {
                try Self.resolvedAgentWorkingDirectory(
                    $0,
                    coordinatorDirectory: workingDirectory
                )
            } ?? workingDirectory
            guard let profileReference = payload.profileReference?.nilIfBlank else {
                throw DirectSubAgentRuntimeError.missingArgument("profile")
            }
            guard let profile = self.profileResolver(payload) else {
                throw DirectSubAgentRuntimeError.agentProfileNotFound(profileReference)
            }
            guard ProjectAgentSelectionStore.isAssociated(profile, selection: projectSelection) else {
                throw DirectSubAgentRuntimeError.agentProfileNotAssociatedWithProject(
                    profileReference,
                    ProjectAgentSelectionStore.workspacePath(workspaceRootURL: workingDirectory)
                )
            }
            return PreparedAgent(
                offset: offset,
                payload: try Self.resolvingModelBinding(
                    for: payload,
                    profile: profile,
                    snapshot: catalogSnapshot
                ),
                id: "agent_\(UUID().uuidString.lowercased())",
                profile: profile,
                workingDirectory: itemDirectory,
                allowedToolNames: SubAgentToolGrant.resolve(
                    parentAllowedToolNames: parentAllowedToolNames,
                    parentProfileID: parentProfileID,
                    parentProfileName: parentProfileName,
                    profile: profile,
                    isTaskBound: payload.taskID != nil
                )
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
        coordinatorDirectory: URL
    ) throws -> URL {
        let expandedPath = NSString(string: value).expandingTildeInPath
        let candidate = expandedPath.hasPrefix("/")
            ? URL(fileURLWithPath: expandedPath, isDirectory: true)
            : coordinatorDirectory.appendingPathComponent(expandedPath, isDirectory: true)
        let resolved = candidate.standardizedFileURL.resolvingSymlinksInPath()
        let root = coordinatorDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory),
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
    /// capability of the model binding its agent uses.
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
    /// queued when its item carries a prompt.
    static func makeAgentRecord(
        for item: PreparedAgent,
        sessionID: String,
        rootSessionID: String,
        receipt: TaskClaimReceipt?,
        tasklessDelegationReservationID: UUID?,
        overviewBatchID: UUID,
        backend: any AgentRuntimeBackend,
        backendContext: BackendContext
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
            taskComplexity: receipt?.complexity,
            tasklessDelegationReservationID: tasklessDelegationReservationID,
            name: payload.name.nilIfBlank ?? "sub-agent-\(item.offset + 1)",
            profileID: item.profile.id,
            profileName: item.profile.name,
            profileRole: item.profile.role,
            workingDirectory: item.workingDirectory,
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

    /// Reserves `tasklessCount` taskless delegations of the root session.
    func reserveTasklessDelegationReservations(
        count tasklessCount: Int,
        parentAllowedToolNames: Set<String>?,
        rootSessionID: String
    ) async throws -> [UUID] {
        guard tasklessCount > 0,
              let taskOrchestrator else {
            return []
        }

        do {
            return try await taskOrchestrator.reserveTasklessDelegations(
                sessionID: rootSessionID,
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
