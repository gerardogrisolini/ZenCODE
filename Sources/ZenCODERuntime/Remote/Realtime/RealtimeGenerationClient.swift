//
//  RealtimeGenerationClient.swift
//  ZenCODE
//
//  The live generation backend and its leased runtime sessions.
//

import Foundation
import ToolCore

/// The deadlines of the live client, separate from the socket upgrade timeout.
package struct RealtimeClientTiming: Sendable {
    package let readyTimeout: Duration
    package let activeResponseTimeout: Duration
    package let turnIdleTimeout: Duration

    package init(
        readyTimeout: Duration = .seconds(20),
        activeResponseTimeout: Duration = .seconds(30),
        turnIdleTimeout: Duration = .seconds(120)
    ) {
        self.readyTimeout = readyTimeout
        self.activeResponseTimeout = activeResponseTimeout
        self.turnIdleTimeout = turnIdleTimeout
    }

    package static let production = Self()
}

/// Errors raised locally before a live prompt can be submitted.
public enum RealtimeGenerationClientError: LocalizedError {
    case attachmentsUnsupported
    case turnAlreadyInProgress
    case missingSession
    /// A live voice answer kept running past the wait of a text prompt.
    case voiceResponseInProgress

    public var errorDescription: String? {
        switch self {
        case .attachmentsUnsupported: "Live models do not accept attachments."
        case .turnAlreadyInProgress: "A live text turn is already in progress for this session."
        case .missingSession: "The live session is no longer available."
        case .voiceResponseInProgress: "The live voice answer is still running; send the prompt again when it ends."
        }
    }
}

public actor RealtimeGenerationClient: LeasedSessionRuntimeBackend {
    struct Session: LeasedRuntimeSession {
        let id: String
        let cwd: URL
        let cacheKey: String?
        let dynamicContext: String?
        var systemPrompt: String?
        var history: [AgentRuntimeMessage]
        var allowedToolNames: Set<String>?
        var thinkingSelection: AgentThinkingSelection?
        var preserveThinking: Bool

        var workingDirectoryURL: URL { cwd }
    }

    package let match: RealtimeModelMatch
    public nonisolated var providerDisplayName: String { match.providerDisplayName }
    public nonisolated var modelID: String { match.modelID }

    let configuration: AgentRuntimeConfiguration
    let toolExecutor: DirectToolExecutor
    let dialect: any RealtimeDialect
    let socketFactory: RealtimeSocketFactory
    let timing: RealtimeClientTiming
    private let transport: RemoteTransportCore
    private let ownsTransport: Bool
    private var didEmitLoadedModel = false
    private var didShutDown = false

    var sessions: [String: Session] = [:]
    private(set) var sessionGenerations: [String: UInt64] = [:]
    private var nextSessionGeneration: UInt64 = 0

    var liveConnections: [String: LiveConnection] = [:]
    var connectionTransitions: [String: UInt64] = [:]
    var resumptionHandles: [String: Resumption] = [:]
    var nextConnectionGeneration: UInt64 = 0
    var textTurns: [String: TextTurn] = [:]
    var voiceLinks: [String: VoiceAttachment] = [:]
    var voiceToolQueues: [String: VoiceToolQueue] = [:]

    package init(
        configuration: AgentRuntimeConfiguration,
        match: RealtimeModelMatch,
        transport: RemoteTransportCore? = nil,
        mcpRuntime: DirectMCPToolRuntime = DirectMCPToolRuntime(),
        swiftFeatureRuntime: SwiftFeatureRuntime? = nil,
        sharedChat: AgentSharedChat? = nil,
        sharedChatSenderID: String? = nil,
        sharedChatRootSessionID: String? = nil,
        subAgentContextualBackendFactory: DirectSubAgentContextualBackendFactory? = nil,
        socketFactory: RealtimeSocketFactory? = nil,
        timing: RealtimeClientTiming = .production
    ) {
        self.configuration = configuration
        self.match = match
        let resolvedTransport = transport ?? RemoteTransportCore()
        self.transport = resolvedTransport
        ownsTransport = transport == nil
        self.socketFactory = socketFactory ?? RealtimeSockets.production(transport: resolvedTransport, match: match)
        self.timing = timing
        dialect = RealtimeDialects.make(match.entry.dialect, sampleRate: match.entry.sampleRate)
        toolExecutor = DirectToolExecutor(
            authorizationHandler: configuration.toolAuthorizationHandler,
            mcpRuntime: mcpRuntime,
            swiftFeatureRuntime: swiftFeatureRuntime ?? SwiftFeatureRuntime(),
            preferredWorkspaceRootURL: configuration.workingDirectory,
            sharedChat: sharedChat,
            sharedChatSenderID: sharedChatSenderID,
            sharedChatRootSessionID: sharedChatRootSessionID,
            toolExecutionContext: ToolExecutionContext(
                agentID: configuration.agentID,
                agentName: configuration.agentName,
                profileID: configuration.profileID,
                profileName: configuration.profileName,
                profileRole: configuration.profileRole,
                modelID: match.modelID,
                isSubAgent: sharedChatSenderID != nil,
                delegatingSessionID: configuration.delegatingSessionID,
                inheritsFeatureExposures: configuration.inheritsFeatureExposures
            ),
            subAgentContextualBackendFactory: subAgentContextualBackendFactory
                ?? DirectSubAgentRuntime.unavailableContextualBackendFactory
        )
    }

    public func createSession(
        id: String,
        cwd: String,
        systemPrompt: String? = nil,
        history: [AgentRuntimeMessage] = [],
        cacheKey: String? = nil,
        allowedToolNames: Set<String>? = nil,
        thinkingSelection: AgentThinkingSelection? = nil,
        preserveThinking: Bool = false
    ) {
        guard !didShutDown else { return }
        let split = AgentRuntimeDynamicContext.separating(from: history)
        installSession(Session(
            id: id,
            cwd: URL(fileURLWithPath: cwd).standardizedFileURL,
            cacheKey: cacheKey,
            dynamicContext: split.context,
            systemPrompt: systemPrompt,
            history: split.history,
            allowedToolNames: allowedToolNames,
            thinkingSelection: thinkingSelection,
            preserveThinking: preserveThinking
        ))
    }

    public func updateSessionOptions(
        id: String,
        systemPrompt: String?,
        allowedToolNames: Set<String>?,
        thinkingSelection: AgentThinkingSelection?,
        preserveThinking: Bool
    ) {
        guard let lease = sessionLease(for: id), var session = sessions[id] else { return }
        let mayChangeFingerprint = session.systemPrompt?.nilIfBlank != systemPrompt?.nilIfBlank
            || session.allowedToolNames != allowedToolNames
        session.systemPrompt = systemPrompt
        session.allowedToolNames = allowedToolNames
        session.thinkingSelection = thinkingSelection
        session.preserveThinking = preserveThinking
        sessions[id] = session
        if mayChangeFingerprint, hasOpenVoiceLink(sessionID: id) { alignVoiceConnection(lease: lease) }
    }

    public func snapshotSession(id: String) -> AgentRuntimeSessionSnapshot? {
        guard let session = sessions[id] else { return nil }
        return AgentRuntimeSessionSnapshot(
            sessionID: id,
            modelID: modelID,
            workingDirectoryPath: session.cwd.path,
            systemPrompt: session.systemPrompt,
            dynamicContext: session.dynamicContext,
            cacheKey: session.cacheKey,
            history: session.history,
            allowedToolNames: session.allowedToolNames,
            thinkingSelection: session.thinkingSelection,
            preserveThinking: session.preserveThinking
        )
    }

    public func compactSession(id: String, force: Bool) async -> AgentRuntimeSessionCompactionResult? {
        nil
    }

    public func preloadModel(
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> String {
        if !didEmitLoadedModel {
            didEmitLoadedModel = true
            await onEvent(.modelLoaded(modelID))
        }
        return modelID
    }

    public func closeSession(id: String) async {
        let connection = invalidateSession(id: id)
        await toolExecutor.removeToolProviders(sessionID: id)
        await connection?.close()
    }

    public func shutdown() async {
        guard !didShutDown else { return }
        didShutDown = true
        for id in Array(voiceLinks.keys) { finishVoiceLink(sessionID: id, reason: .sessionEnded) }
        for queue in voiceToolQueues.values { queue.stop() }
        voiceToolQueues.removeAll()
        let connections = liveConnections.keys.map { removeConnection(sessionID: $0) }
        for turn in textTurns.values { turn.continuation.finish() }
        textTurns.removeAll()
        sessions.removeAll()
        sessionGenerations.removeAll()
        connectionTransitions.removeAll()
        resumptionHandles.removeAll()
        for connection in connections { await connection?.close() }
        await toolExecutor.shutdown()
        if ownsTransport { try? await transport.shutdown() }
    }

    private func installSession(_ session: Session) {
        if let old = invalidateSession(id: session.id) {
            Task(name: "Close replaced live session") { await old.close() }
        }
        sessions[session.id] = session
    }

    private func invalidateSession(id: String) -> RealtimeConnection? {
        finishVoiceLink(sessionID: id, reason: .sessionEnded)
        voiceToolQueues.removeValue(forKey: id)?.stop()
        nextSessionGeneration += 1
        sessionGenerations[id] = nextSessionGeneration
        sessions[id] = nil
        textTurns.removeValue(forKey: id)?.continuation.finish()
        resumptionHandles[id] = nil
        connectionTransitions[id] = nil
        return removeConnection(sessionID: id)
    }

    func attributedFailure(_ error: any Error) -> RealtimeFailure {
        RealtimeFailure.transportFailure(error).attributed(to: providerDisplayName)
    }
}
