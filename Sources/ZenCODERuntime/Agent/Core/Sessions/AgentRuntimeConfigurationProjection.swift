//
//  AgentRuntimeConfigurationProjection.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation

extension AgentCoreSessionConfiguration {
    /// Projects the runtime fields of the session identity onto a backend
    /// configuration (``AgentRuntimeConfiguration``). The two configuration
    /// types intentionally stay distinct: this only maps the common fields.
    ///
    /// Normalization and clamping live in ``AgentRuntimeConfiguration``'s
    /// initializer and are deliberately not repeated here. The model-scoped
    /// settings stay caller-supplied so a source that does not own them keeps
    /// the runtime defaults instead of inventing values.
    func projectedRuntimeConfiguration(
        configuredContextWindowLimit: Int? = nil,
        generationParameterOverrides: AgentGenerationParameterOverrides = AgentGenerationParameterOverrides(),
        agentID: String? = nil,
        agentName: String? = nil,
        profileID: String? = nil,
        profileName: String? = nil,
        profileRole: AgentProfileRole? = nil
    ) -> AgentRuntimeConfiguration {
        AgentRuntimeConfiguration(
            modelID: modelID,
            workingDirectory: workingDirectory,
            configuredContextWindowLimit: configuredContextWindowLimit,
            generationParameterOverrides: generationParameterOverrides,
            maxToolRounds: maxToolRounds,
            maxOutputTokens: maxOutputTokens,
            appMode: appMode,
            locksModelToSession: false,
            toolAuthorizationHandler: nil,
            agentID: agentID,
            agentName: agentName,
            profileID: profileID,
            profileName: profileName,
            profileRole: profileRole
        )
    }
}
