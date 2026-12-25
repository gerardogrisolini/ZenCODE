//
//  AgentCoreSessionRunner+RealtimeVoice.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The live voice attachment of a session: the same preparation a prompt turn
//  performs, the authorization entry of the link's own turn, and the read that
//  says whether the session runs on a live model.
//

import Foundation

extension AgentCoreSessionRunner {
    /// Attaches a live voice link to the session of `configuration`, or
    /// returns `nil` when its model is not live.
    ///
    /// The preparation runs under the session turn lease, so it never races a
    /// prompt that is starting: the backend, the sub-agent event handler, the
    /// skill providers, and the session exist exactly as a prompt turn would
    /// leave them. The link itself outlives the lease, so its tool calls carry
    /// their own authorization turn — the link id — for as long as it is open.
    /// `onToolWillExecute` is awaited with each voice tool call before it
    /// runs, as the hook of the same name is for a prompt turn.
    public func attachRealtimeVoice(
        configuration: AgentCoreSessionConfiguration,
        authorizeTool: AgentToolAuthorizationHandler?,
        onToolWillExecute: (@Sendable (DirectAgentToolCall) async -> Void)? = nil
    ) async throws -> RealtimeVoiceLink? {
        try await sessionTurnLease.withLease(sessionID: configuration.sessionID) { [self] in
            try await attachRealtimeVoiceUsingLease(
                configuration: configuration,
                authorizeTool: authorizeTool,
                onToolWillExecute: onToolWillExecute
            )
        }
    }

    private func attachRealtimeVoiceUsingLease(
        configuration: AgentCoreSessionConfiguration,
        authorizeTool: AgentToolAuthorizationHandler?,
        onToolWillExecute: (@Sendable (DirectAgentToolCall) async -> Void)?
    ) async throws -> RealtimeVoiceLink? {
        let backend = try await ensureBackend(configuration: configuration)
        let generation = backendGeneration
        await backend.updateSubAgentToolEventHandler(
            subAgentToolEventHandler
        )
        try verifyBackendGeneration(generation)
        await backend.updateSubAgentStreamEventHandler(
            subAgentStreamEventHandler
        )
        try verifyBackendGeneration(generation)
        // Voice tools resolve against the session's own providers: a live turn
        // has no per-turn providers to pass, so the skill provider is all the
        // session contributes.
        let ownedSkillProvider = promptSkillProvidersBySessionID[configuration.sessionID]?.asToolProvider()
        await backend.updateToolProviders(
            ownedSkillProvider.map { [$0] } ?? [],
            sessionID: configuration.sessionID
        )
        try verifyBackendGeneration(generation)
        try await ensureSession(
            configuration: configuration,
            backend: backend,
            backendGeneration: generation
        )
        try verifyBackendGeneration(generation)

        guard let link = try await backend.attachRealtimeVoice(
            sessionID: configuration.sessionID,
            authorizationTurnID: UUID(),
            onToolWillExecute: onToolWillExecute
        ) else {
            return nil
        }
        // Without a handler the entry stays unregistered and a gated voice
        // call fails closed, exactly like a turn without one.
        if let authorizationHandler = authorizeTool ?? defaultToolAuthorizationHandler {
            let promptID = link.id
            authorizationRouter.register(
                promptID: promptID,
                sessionID: configuration.sessionID,
                handler: authorizationHandler
            )
            link.onClose { [weak self] _ in
                Task(name: "Live voice authorization cleanup") {
                    await self?.clearRealtimeVoiceAuthorization(promptID: promptID)
                }
            }
        }
        return link
    }

    /// Whether the session of `configuration` runs on a live model.
    ///
    /// It only resolves the backend: no session is created and no connection
    /// is opened, and every failure reads as `false`.
    public func supportsRealtimeVoice(
        configuration: AgentCoreSessionConfiguration
    ) async -> Bool {
        guard let backend = try? await ensureBackend(configuration: configuration) else {
            return false
        }
        return await backend.supportsRealtimeVoice()
    }

    /// Drops the authorization entry of a closed live voice link.
    private func clearRealtimeVoiceAuthorization(promptID: UUID) {
        authorizationRouter.clear(promptID: promptID)
    }
}
