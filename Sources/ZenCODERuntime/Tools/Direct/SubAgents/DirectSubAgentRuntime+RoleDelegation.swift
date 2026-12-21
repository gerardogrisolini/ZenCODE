//
//  DirectSubAgentRuntime+RoleDelegation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Role-based delegation: the `agent.create` item of the Assistant that names
//  the `profileRole` of its delegated coordinator instead of a profile.
//

import Foundation

/// Supplies the configured agent profiles that role-based delegation
/// (`agent.create` with `profileRole`) chooses from.
public typealias DirectSubAgentProfileCatalogProvider = @Sendable () -> [AgentProfile]

extension DirectSubAgentRuntime {
    /// Production catalog: the persisted profiles. Missing or invalid profiles
    /// fail closed (no candidate). `loadRequired` takes no manifest lock, so it
    /// is safe inside `SensitiveManifestCoordination.withExclusiveLock`.
    public static func liveProfileCatalogProvider() -> [AgentProfile] {
        (try? AgentProfileStore.loadRequired()) ?? []
    }

    /// Resolves `role` to a profile visible to the project and to the model
    /// that profile opens with, as `zen` chooses it at launch
    /// (``AgentDelegationCatalogSnapshot/launchModelBinding(for:)``): its
    /// default binding, otherwise the last used model, otherwise the only
    /// configured model. It never fails on the model: when none of them can be
    /// routed, the delegated coordinator inherits the main session model.
    ///
    /// Among several profiles of the role, the role's system profile wins,
    /// then manifest order; the Assistant is never a candidate.
    ///
    /// Pure: every input, including the catalog snapshot, is supplied by the
    /// caller so the result is bound to the batch's authoritative snapshot.
    static func resolvingProfileRole(
        for payload: RequestedAgentPayload,
        role: AgentProfileRole,
        profiles: [AgentProfile],
        projectSelection: Set<String>?,
        projectPath: String,
        snapshot: AgentDelegationCatalogSnapshot
    ) throws -> (payload: RequestedAgentPayload, profile: AgentProfile, note: String) {
        // The Assistant is never delegated to: a `generic` role resolves
        // among the custom `generic` profiles only.
        let candidates = AgentProfileStore.roleDelegationCandidates(
            role,
            in: profiles,
            projectSelection: projectSelection
        ).filter { !$0.isAssistant }
        guard let profile = candidates.first(where: \.isSystemProfile) ?? candidates.first else {
            throw DirectSubAgentRuntimeError.agentProfileRoleNotAvailableForProject(
                role,
                projectPath
            )
        }
        let notePrefix = "Resolved profileRole \"\(role.rawValue)\" for agent "
            + "\"\(payload.name)\" to profile \"\(profile.displayName)\""

        guard let launch = snapshot.launchModelBinding(for: profile),
              let modelSelection = snapshot.modelSelection(for: launch.binding) else {
            return (
                payload: payload.applying(
                    profileReference: profile.id,
                    modelBinding: nil,
                    modelSelection: nil
                ),
                profile: profile,
                note: "\(notePrefix) inheriting the main session model: neither its default "
                    + "model nor the last used model can be routed."
            )
        }

        let model = launch.isProfileDefault
            ? "its default model \(launch.binding.selectionReference)"
            : "the last used model \(launch.binding.canonicalModelID)"
        let capability = launch.binding.capability.map { " (capability \($0)/10)" } ?? ""
        return (
            payload: payload.applying(
                profileReference: profile.id,
                modelBinding: launch.binding.routingBinding,
                modelSelection: modelSelection
            ),
            profile: profile,
            note: "\(notePrefix) with \(model)\(capability)."
        )
    }
}
