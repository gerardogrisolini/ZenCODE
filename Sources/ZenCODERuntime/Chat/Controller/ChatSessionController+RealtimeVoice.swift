//
//  ChatSessionController+RealtimeVoice.swift
//  ZenCODE
//
//  The live voice attachment of the session: whether the selected model runs
//  live, and the link a channel keeps open beside its text turns.
//

import Foundation

extension ChatSessionController {
    /// Whether the selected model runs the conversation live.
    public func usesRealtimeVoiceModel() async -> Bool {
        guard let managementRuntime else {
            return false
        }
        let configuration = await composedSessionConfiguration(discoverExternalTools: false)
        return await managementRuntime.supportsRealtimeVoice(configuration: configuration)
    }

    /// Attaches a live voice link to the running session, or returns `nil` when
    /// the selected model is not live.
    ///
    /// The link outlives the call and is closed by the channel that keeps it.
    /// Its gated tool calls ask the session's consent policy, exactly as the
    /// calls of a text turn do.
    public func attachRealtimeVoice() async throws -> RealtimeVoiceLink? {
        guard let managementRuntime else {
            return nil
        }
        let configuration = await composedSessionConfiguration(discoverExternalTools: false)
        let authorizer = self.authorizer
        return try await managementRuntime.attachRealtimeVoice(
            configuration: configuration,
            authorizeTool: { request in await authorizer.authorize(request) }
        )
    }
}
