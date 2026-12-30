//
//  RealtimeGenerationClient.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The live generation backend and its leased runtime sessions.
//

import Foundation
import ToolCore

/// The deadlines of the live client, separate from the socket upgrade timeout.
package struct RealtimeClientTiming: Sendable {
    package let readyTimeout: Duration = .seconds(20)
    package let activeResponseTimeout: Duration = .seconds(30)
    package let turnIdleTimeout: Duration = .seconds(120)
    /// How often the client looks for a new screen frame, and the shortest
    /// time between two frames on one connection: one second, the most
    /// Gemini Live takes.
    package let screenFrameInterval: Duration

    package init(screenFrameInterval: Duration = .seconds(1)) {
        self.screenFrameInterval = screenFrameInterval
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
        var dynamicContext: String?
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
    private let transport = RemoteTransportCore()
    private var didEmitLoadedModel = false
    private(set) var didShutDown = false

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
    /// Looks for new screen frames every ``RealtimeClientTiming/screenFrameInterval``
    /// (see `RealtimeGenerationClient+ScreenFrames.swift`).
    var screenFrameTimer: Task<Void, Never>?
    /// How many times the screen frame timer looked for frames: a test knows
    /// from it that the timer ran.
    var screenFrameTicks = 0

    package init(
        configuration: AgentRuntimeConfiguration,
        match: RealtimeModelMatch,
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
        self.socketFactory = socketFactory ?? RealtimeSockets.production(transport: transport, match: match)
        self.timing = timing
        dialect = RealtimeDialects.make(match.entry.dialect, sampleRate: match.entry.sampleRate)
        let executor = DirectToolExecutor(
            authorizationHandler: configuration.toolAuthorizationHandler,
            mcpRuntime: mcpRuntime,
            swiftFeatureRuntime: swiftFeatureRuntime ?? SwiftFeatureRuntime(),
            preferredWorkspaceRootURL: configuration.workingDirectory,
            sharedChat: sharedChat,
            sharedChatSenderID: sharedChatSenderID,
            sharedChatRootSessionID: sharedChatRootSessionID,
            toolCallHistory: configuration.toolCallHistory,
            execJobRegistry: configuration.execJobRegistry,
            sessionToolHost: configuration.sessionToolHost,
            toolExecutionContext: configuration.toolExecutionContext(
                modelID: match.modelID,
                isSubAgent: sharedChatSenderID != nil
            ),
            subAgentContextualBackendFactory: subAgentContextualBackendFactory
                ?? DirectSubAgentRuntime.unavailableContextualBackendFactory
        )
        toolExecutor = executor
        // The tools that open a screen share learn from it how this model
        // takes the frames; `shutdown()` forgets it.
        executor.swiftFeatureRuntime.screenShare.declare(
            match.entry.screenFrameDelivery,
            executorID: executor.screenShareOwnerID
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
        updateSessionOptions(
            id: id,
            systemPrompt: systemPrompt,
            dynamicContext: sessions[id]?.dynamicContext,
            allowedToolNames: allowedToolNames,
            thinkingSelection: thinkingSelection,
            preserveThinking: preserveThinking
        )
    }

    /// Also replaces the context that goes with the system prompt. Another
    /// backend starts a new session for that, which here would close the voice.
    func updateSessionOptions(
        id: String,
        systemPrompt: String?,
        dynamicContext: String?,
        allowedToolNames: Set<String>?,
        thinkingSelection: AgentThinkingSelection?,
        preserveThinking: Bool
    ) {
        guard let lease = sessionLease(for: id), var session = sessions[id] else { return }
        let mayChangeFingerprint = session.systemPrompt?.nilIfBlank != systemPrompt?.nilIfBlank
            || session.dynamicContext?.nilIfBlank != dynamicContext?.nilIfBlank
            || session.allowedToolNames != allowedToolNames
            || dialect.thinkingLevel(for: session.thinkingSelection) != dialect.thinkingLevel(for: thinkingSelection)
        session.systemPrompt = systemPrompt
        session.dynamicContext = dynamicContext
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
        stopScreenFrames()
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
        try? await transport.shutdown()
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
