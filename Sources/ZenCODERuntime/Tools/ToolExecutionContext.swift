//
//  ToolExecutionContext.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore

/// Immutable identity attached to every tool execution log record.
///
/// A child backend receives its own context when it is created, so tools run by
/// delegated agents are attributed to the child rather than to the coordinator.
public struct ToolExecutionContext: Sendable, Equatable {
    public let agentID: String?
    public let agentName: String?
    public let profileID: String?
    public let profileName: String?
    /// Role of the executing agent's profile; `nil` when the agent has no
    /// profile.
    public let profileRole: AgentProfileRole?
    public let modelID: String?
    public let isSubAgent: Bool
    /// ID of the session that delegated this sub-agent with `agent.create`:
    /// the session that executed it; `nil` for a coordinator. A Builder
    /// sub-agent exposes the features it builds to that session.
    public let delegatingSessionID: String?
    /// Whether this sub-agent reads the feature exposures of
    /// `delegatingSessionID` as its own: true only for a child created with
    /// the coordinator's own profile under a restricted grant, which inherits
    /// that grant. Set by the runtime when the sub-agent is created.
    public let inheritsFeatureExposures: Bool
    /// Whether this sub-agent is the delegated coordinator of its root session
    /// (`coordinator: true` of `agent.create`): its executor keeps the `agent.*`
    /// and `tasks.*` tools of its grant, which an ordinary sub-agent's executor
    /// hides and refuses. Set by the runtime when the sub-agent is created.
    public let isDelegatedCoordinator: Bool

    /// Whether the executing agent's profile is the Assistant (see
    /// ``AgentProfileStore/isAssistant(profileID:role:)``). As a root session
    /// it sees its own `agent.create` and no `tasks.*` tool.
    public var isAssistant: Bool {
        AgentProfileStore.isAssistant(profileID: profileID, role: profileRole)
    }

    public init(
        agentID: String? = nil,
        agentName: String? = nil,
        profileID: String? = nil,
        profileName: String? = nil,
        profileRole: AgentProfileRole? = nil,
        modelID: String? = nil,
        isSubAgent: Bool = false,
        delegatingSessionID: String? = nil,
        inheritsFeatureExposures: Bool = false,
        isDelegatedCoordinator: Bool = false
    ) {
        self.agentID = agentID?.nilIfBlank
        self.agentName = agentName?.nilIfBlank
        self.profileID = profileID?.nilIfBlank
        self.profileName = profileName?.nilIfBlank
        self.profileRole = profileRole
        self.modelID = modelID?.nilIfBlank
        self.isSubAgent = isSubAgent
        self.delegatingSessionID = delegatingSessionID?.nilIfBlank
        self.inheritsFeatureExposures = inheritsFeatureExposures
        self.isDelegatedCoordinator = isDelegatedCoordinator
    }

    func resolved(fallbackAgentID: String?) -> ToolExecutionContext {
        let fallbackAgentID = fallbackAgentID?.nilIfBlank
        let isSubAgent = isSubAgent || fallbackAgentID != nil
        return ToolExecutionContext(
            agentID: agentID ?? fallbackAgentID ?? (isSubAgent ? nil : "coordinator"),
            agentName: agentName ?? (isSubAgent ? nil : "coordinator"),
            profileID: self.profileID,
            profileName: self.profileName,
            profileRole: profileRole,
            modelID: modelID,
            isSubAgent: isSubAgent,
            delegatingSessionID: delegatingSessionID,
            inheritsFeatureExposures: inheritsFeatureExposures,
            isDelegatedCoordinator: isDelegatedCoordinator
        )
    }
}
