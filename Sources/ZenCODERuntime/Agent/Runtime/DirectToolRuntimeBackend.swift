//  Created by Gerardo Grisolini on 30/05/26.
//
import Foundation

/// Opt-in forwarding for backends that already own a direct-tool executor.
/// Keep provider/session lifecycle outside this adapter; in particular, providers
/// may override catalogue updates to invalidate their request-budget caches.
/// The base backend defaults remain available to external implementations that
/// do not use direct tools. Public methods preserve concrete client access.
protocol DirectToolRuntimeBackend: AgentRuntimeBackend {
    var toolExecutor: DirectToolExecutor { get }
}

extension DirectToolRuntimeBackend {
    public func activeToolDescriptors() async -> [DirectToolDescriptor] {
        await activeToolDescriptors(sessionID: nil)
    }

    public func installTaskOrchestrator(
        _ orchestrator: SessionTaskOrchestrator
    ) async {
        await toolExecutor.installTaskOrchestrator(orchestrator)
    }

    public func closeSubAgent(id: String) async -> Bool {
        await toolExecutor.closeSubAgent(id: id)
    }

    public func closeSubAgentIfWorking(id: String, rootSessionID: String) async -> Bool {
        await toolExecutor.closeSubAgentIfWorking(id: id, rootSessionID: rootSessionID)
    }

    public func cancelSubAgentTurn(id: String, rootSessionID: String) async -> UInt64? {
        await toolExecutor.cancelSubAgentTurn(id: id, rootSessionID: rootSessionID)
    }

    public func interruptSubAgents(rootSessionID: String) async -> Int {
        await toolExecutor.interruptSubAgents(rootSessionID: rootSessionID)
    }

    public func interruptBackgroundJobs() async -> Int {
        await toolExecutor.interruptBackgroundJobs()
    }

    public func sharedChatParticipants(rootSessionID: String) async -> [AgentSharedChat.Participant] {
        await toolExecutor.sharedChatParticipants(rootSessionID: rootSessionID)
    }

    public func sendSharedChatMessage(
        text: String,
        destination: AgentSharedChat.Destination,
        rootSessionID: String
    ) async throws -> AgentSharedChat.Delivery {
        try await sendSharedChatMessage(
            text: text,
            destination: destination,
            rootSessionID: rootSessionID,
            messageID: UUID()
        )
    }

    public func sendSharedChatMessage(
        text: String,
        destination: AgentSharedChat.Destination,
        rootSessionID: String,
        messageID: UUID
    ) async throws -> AgentSharedChat.Delivery {
        try await toolExecutor.sendSharedChatMessage(
            text: text,
            destination: destination,
            rootSessionID: rootSessionID,
            messageID: messageID
        )
    }

    public func sendSharedChatTurnMessage(
        text: String,
        instruction: String,
        rootSessionID: String,
        messageID: UUID
    ) async throws -> AgentSharedChat.Delivery {
        try await toolExecutor.sendSharedChatTurnMessage(
            text: text,
            instruction: instruction,
            rootSessionID: rootSessionID,
            messageID: messageID
        )
    }

    public func takeBackSharedChatTurnMessage(id: UUID, rootSessionID: String) async -> Bool {
        await toolExecutor.takeBackSharedChatTurnMessage(id: id, rootSessionID: rootSessionID)
    }

    public func drainCoordinatorSharedChatMessages(
        rootSessionID: String
    ) async -> [AgentSharedChat.Message] {
        await toolExecutor.drainCoordinatorSharedChatMessages(rootSessionID: rootSessionID)
    }

    public func sharedChatTranscriptMessages(
        rootSessionID: String
    ) async -> [AgentSharedChat.Message] {
        await toolExecutor.sharedChatTranscriptMessages(rootSessionID: rootSessionID)
    }

    public func updateBorrowedSubAgentToolExecutor(
        _ executor: AgentBorrowedToolExecutor?
    ) async {
        await toolExecutor.updateBorrowedSubAgentToolExecutor(executor)
    }

    public func updateSharedChatMessageAvailableHandler(
        _ handler: (@Sendable (String) -> Void)?
    ) async {
        await toolExecutor.updateSharedChatMessageAvailableHandler(handler)
    }

    public func updateToolProviders(
        _ providers: [AgentToolProvider],
        sessionID: String? = nil
    ) async {
        await toolExecutor.updateToolProviders(providers, sessionID: sessionID)
    }

    public func subAgentSnapshots() async -> [DirectSubAgentRuntime.AgentSnapshot] {
        await toolExecutor.subAgentSnapshots()
    }

    public func updateSubAgentToolEventHandler(
        _ handler: DirectSubAgentToolEventHandler?
    ) async {
        await toolExecutor.updateSubAgentToolEventHandler(handler)
    }

    public func updateSubAgentStreamEventHandler(
        _ handler: DirectSubAgentStreamEventHandler?
    ) async {
        await toolExecutor.updateSubAgentStreamEventHandler(handler)
    }

    public func updateSubAgentResponseLanguageSectionProvider(
        _ provider: DirectSubAgentResponseLanguageSectionProvider?
    ) async {
        await toolExecutor.updateSubAgentResponseLanguageSectionProvider(provider)
    }
}

extension DirectToolRuntimeBackend {
    public func subAgentSnapshotEvents(rootSessionID: String) async -> AsyncStream<[DirectSubAgentRuntime.AgentSnapshot]> {
        await toolExecutor.subAgentSnapshotEvents(rootSessionID: rootSessionID)
    }

    public func subAgentTranscript(
        agentID: String,
        rootSessionID: String
    ) async -> ChatSubAgentTranscript? {
        await toolExecutor.subAgentTranscript(agentID: agentID, rootSessionID: rootSessionID)
    }
}
