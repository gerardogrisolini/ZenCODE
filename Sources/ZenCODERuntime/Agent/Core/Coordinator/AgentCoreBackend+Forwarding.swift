//
//  AgentCoreBackend+Forwarding.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Requests that resolve or forward to the active runtime backend: prompts,
//  model preload, sub-agents, shared chat, and background jobs.
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension AgentCoreBackend {
    public func preloadModel(
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> String {
        let backend = try await resolveBackend(onEvent: onEvent)
        return try await backend.preloadModel(onEvent: onEvent)
    }

    public func activeToolDescriptors(
        sessionID: String?
    ) async -> [DirectToolDescriptor] {
        if let backend = activeBackend {
            return await backend.activeToolDescriptors(sessionID: sessionID)
        }
        return []
    }

    /// Forwards the known descriptors of the active backend: a read that
    /// never resolves a backend nor starts a tool discovery. No descriptors
    /// while no backend is resolved.
    public func knownToolDescriptors(
        sessionID: String?
    ) async -> [DirectToolDescriptor] {
        if let backend = activeBackend {
            return await backend.knownToolDescriptors(sessionID: sessionID)
        }
        return []
    }

    public func closeSubAgent(id: String) async -> Bool {
        guard let activeBackend else { return false }
        return await activeBackend.closeSubAgent(id: id)
    }

    public func closeSubAgentIfWorking(id: String, rootSessionID: String) async -> Bool {
        guard let activeBackend else { return false }
        return await activeBackend.closeSubAgentIfWorking(id: id, rootSessionID: rootSessionID)
    }

    public func cancelSubAgentTurn(id: String, rootSessionID: String) async -> UInt64? {
        guard let activeBackend else { return nil }
        return await activeBackend.cancelSubAgentTurn(id: id, rootSessionID: rootSessionID)
    }

    public func interruptSubAgents(rootSessionID: String) async -> Int {
        guard let activeBackend else { return 0 }
        return await activeBackend.interruptSubAgents(rootSessionID: rootSessionID)
    }

    public func interruptBackgroundJobs() async -> Int {
        guard let activeBackend else { return 0 }
        return await activeBackend.interruptBackgroundJobs()
    }

    public func subAgentSnapshots() async -> [DirectSubAgentRuntime.AgentSnapshot] {
        if let backend = activeBackend {
            return await backend.subAgentSnapshots()
        }
        return []
    }

    public func sharedChatParticipants(
        rootSessionID: String
    ) async -> [AgentSharedChat.Participant] {
        guard let activeBackend else { return [] }
        return await activeBackend.sharedChatParticipants(rootSessionID: rootSessionID)
    }

    public func sendSharedChatMessage(
        text: String,
        destination: AgentSharedChat.Destination,
        rootSessionID: String,
        messageID: UUID = UUID()
    ) async throws -> AgentSharedChat.Delivery {
        guard let activeBackend else {
            throw AgentSharedChat.Error.unavailable
        }
        return try await activeBackend.sendSharedChatMessage(
            text: text,
            destination: destination,
            rootSessionID: rootSessionID,
            messageID: messageID
        )
    }

    /// See ``AgentRuntimeBackend/sendSharedChatTurnMessage(text:instruction:rootSessionID:messageID:)``.
    func sendSharedChatTurnMessage(
        text: String,
        instruction: String,
        rootSessionID: String,
        messageID: UUID
    ) async throws -> AgentSharedChat.Delivery {
        guard let activeBackend else {
            throw AgentSharedChat.Error.unavailable
        }
        return try await activeBackend.sendSharedChatTurnMessage(
            text: text,
            instruction: instruction,
            rootSessionID: rootSessionID,
            messageID: messageID
        )
    }

    /// See ``AgentRuntimeBackend/takeBackSharedChatTurnMessage(id:rootSessionID:)``.
    /// Without a backend nothing was read.
    func takeBackSharedChatTurnMessage(id: UUID, rootSessionID: String) async -> Bool {
        await activeBackend?.takeBackSharedChatTurnMessage(id: id, rootSessionID: rootSessionID) ?? true
    }

    /// Resolves the backend, whose runtime holds the rooms, for a message that
    /// comes before the first prompt. It does not load the model, and does
    /// nothing once a backend is resolved.
    func prepareSharedChat() async throws {
        _ = try await resolveBackend(onEvent: { _ in })
    }

    public func drainCoordinatorSharedChatMessages(
        rootSessionID: String
    ) async -> [AgentSharedChat.Message] {
        guard let activeBackend else { return [] }
        return await activeBackend.drainCoordinatorSharedChatMessages(
            rootSessionID: rootSessionID
        )
    }

    public func sharedChatTranscriptMessages(
        rootSessionID: String
    ) async -> [AgentSharedChat.Message] {
        guard let activeBackend else { return [] }
        return await activeBackend.sharedChatTranscriptMessages(
            rootSessionID: rootSessionID
        )
    }

    public func sendPrompt(
        sessionID: String,
        prompt: String,
        attachments: [AgentRuntimeAttachment] = [],
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> DirectAgentResponse {
        // In a `defer`: completion, failure and cancellation all hand the turn's
        // statistics to the background writer, which the turn never waits for.
        defer { UsageStatisticsRecorder.current.scheduleFlush() }
        let backend = try await resolveBackend(onEvent: onEvent)
        if sessions[sessionID] == nil {
            sessions[sessionID] = SessionSeed(
                cwd: configuration.workingDirectory.path,
                systemPrompt: nil,
                dynamicContext: nil,
                history: [],
                cacheKey: nil,
                allowedToolNames: normalizedAllowedToolNames(nil),
                thinkingSelection: nil,
                preserveThinking: false
            )
        }
        try await ensureSessionExists(sessionID: sessionID, backend: backend)

        return try await backend.sendPrompt(
            sessionID: sessionID,
            prompt: prompt,
            attachments: attachments,
            onEvent: onEvent
        )
    }

    /// Attaches a live voice link to `sessionID`, or returns `nil` while the
    /// resolved backend is not a live client. The caller owns the returned
    /// link: it outlives its own authorization turn until it is closed.
    /// `onToolWillExecute` is awaited with each voice tool call before it runs.
    public func attachRealtimeVoice(
        sessionID: String,
        authorizationTurnID: UUID,
        onToolWillExecute: (@Sendable (DirectAgentToolCall) async -> Void)? = nil
    ) async throws -> RealtimeVoiceLink? {
        guard let client = try await resolveBackend(onEvent: { _ in }) as? RealtimeGenerationClient else {
            return nil
        }
        return try await client.attachVoice(
            sessionID: sessionID,
            authorizationTurnID: authorizationTurnID,
            onToolWillExecute: onToolWillExecute
        )
    }

    /// Whether the resolved backend runs the conversation live. Resolving it
    /// opens no connection.
    public func supportsRealtimeVoice() async -> Bool {
        guard let backend = try? await resolveBackend(onEvent: { _ in }) else {
            return false
        }
        return backend is RealtimeGenerationClient
    }

    /// Whether the active backend is a live client that holds the session
    /// `id`. Unlike ``supportsRealtimeVoice()`` it never resolves a backend, so
    /// a turn that ends during a shutdown or a model change creates none.
    func holdsLiveSession(id: String) async -> Bool {
        await (activeBackend as? RealtimeGenerationClient)?.snapshotSession(id: id) != nil
    }

    private func ensureSessionExists(
        sessionID: String,
        backend: any AgentRuntimeBackend
    ) async throws {
        guard let seed = sessions[sessionID] else {
            return
        }
        await backend.createSessionIfNeeded(
            id: sessionID,
            cwd: seed.cwd,
            systemPrompt: seed.systemPrompt,
            history: runtimeHistory(for: seed),
            cacheKey: seed.cacheKey,
            allowedToolNames: seed.allowedToolNames,
            thinkingSelection: seed.thinkingSelection,
            preserveThinking: seed.preserveThinking
        )
    }
}

extension AgentCoreBackend {
    func existingSubAgentSnapshotEvents(rootSessionID: String) async -> AsyncStream<[DirectSubAgentRuntime.AgentSnapshot]>? {
        guard let activeBackend else { return nil }
        return await activeBackend.subAgentSnapshotEvents(rootSessionID: rootSessionID)
    }

    public func subAgentSnapshotEvents(rootSessionID: String) async -> AsyncStream<[DirectSubAgentRuntime.AgentSnapshot]> {
        guard let activeBackend else { return AsyncStream { $0.finish() } }
        return await activeBackend.subAgentSnapshotEvents(rootSessionID: rootSessionID)
    }

    /// Forwards to the active backend; `nil` while none is resolved (a
    /// transcript read never builds a backend).
    public func subAgentTranscript(
        agentID: String,
        rootSessionID: String
    ) async -> ChatSubAgentTranscript? {
        guard let activeBackend else { return nil }
        return await activeBackend.subAgentTranscript(agentID: agentID, rootSessionID: rootSessionID)
    }
}
