//
//  ZenCODEACPBridge+AgentProfiles.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The agent profile of a session, chosen when it is opened. No prompt changes
//  it: an `@name` in a prompt addresses the live chat
//  (`ZenCODEACPBridge+SharedChatMention.swift`).
//

import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODEACPBridge {
    func availableACPAgentProfiles() throws -> [AgentProfile] {
        if let hostedAgentProfiles = configuration.hostedAgentProfiles {
            return hostedAgentProfiles
        }
        return try AgentProfileStore.loadRequired()
    }

    /// Resolves the agent for a session. An explicit `agentId`/`agentName` in
    /// `params` selects any profile. Without one, the agent a restored
    /// session was saved with is kept while its profile still exists, found
    /// by `savedAgentID` and then by `savedAgentName`, as a saved session
    /// loaded from `/sessions` finds it. Otherwise a launch-time default
    /// developer is re-resolved for the session's `workingDirectory` so each
    /// project gets its own default; an agent requested at launch
    /// (`--agent`) is kept as is. A failure to read the project's selection
    /// never breaks session creation: the launch agent is used instead.
    func resolvedACPAgentProfile(
        from params: [String: Any],
        workingDirectory: URL,
        savedAgentID: String? = nil,
        savedAgentName: String? = nil
    ) throws -> AgentProfile? {
        let rawAgentReference = (params["agentId"] as? String)?.nilIfBlank
            ?? (params["agentID"] as? String)?.nilIfBlank
            ?? (params["agent_id"] as? String)?.nilIfBlank
            ?? (params["agentName"] as? String)?.nilIfBlank
            ?? (params["agent_name"] as? String)?.nilIfBlank
        guard let rawAgentReference else {
            if let savedAgent = savedACPAgentProfile(id: savedAgentID, name: savedAgentName) {
                return savedAgent
            }
            if configuration.requestedAgentName != nil || configuration.selectedAgent == nil {
                return configuration.selectedAgent
            }
            return (try? AgentProfileStore.developerProfile(
                in: availableACPAgentProfiles(),
                workspaceRootURL: workingDirectory
            )) ?? configuration.selectedAgent
        }

        let lookupKey = Self.acpAgentLookupKey(rawAgentReference)
        guard let agent = try availableACPAgentProfiles().first(where: {
            Self.acpAgentLookupKeys(for: $0).contains(lookupKey)
        }) else {
            throw ACPError.invalidParams("Unknown agent: \(rawAgentReference).")
        }
        return agent
    }

    /// The profile of the agent a saved session was saved with: by `id`, then
    /// by `name` (``ChatSessionController/agentSelectionKey(_:)``), as
    /// ``ChatSessionController/restoredAgent(for:)`` finds it; `nil` when
    /// the session was saved without one, the profile no longer exists, or the
    /// profiles cannot be read.
    private func savedACPAgentProfile(id: String?, name: String?) -> AgentProfile? {
        guard id != nil || name != nil,
              let agents = try? availableACPAgentProfiles() else {
            return nil
        }
        if let id, let agent = agents.first(where: { $0.id == id }) {
            return agent
        }
        if let name {
            let key = ChatSessionController.agentSelectionKey(name)
            if let agent = agents.first(where: { ChatSessionController.agentSelectionKey($0.name) == key }) {
                return agent
            }
        }
        return nil
    }

    private static func acpAgentLookupKeys(for agent: AgentProfile) -> Set<String> {
        Set([
            acpAgentLookupKey(agent.id),
            acpAgentLookupKey(agent.name),
            acpAgentLookupKey(agent.displayName)
        ].filter { !$0.isEmpty })
    }

    private static func acpAgentLookupKey(_ value: String) -> String {
        value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init)
            .joined()
            .lowercased()
    }
}
