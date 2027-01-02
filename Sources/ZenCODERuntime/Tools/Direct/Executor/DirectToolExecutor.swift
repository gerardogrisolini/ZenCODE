//
//  DirectToolExecutor.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import ToolCore

public actor DirectToolExecutor {
    public static let defaultModelOutputLimit = 12_000

    public enum DirectToolExecutorError: LocalizedError {
        case toolNotAllowed(String)
        case authorizationDenied(String)

        public var errorDescription: String? {
            switch self {
            case let .toolNotAllowed(toolName):
                return "The tool '\(toolName)' is not enabled for this agent session."
            case let .authorizationDenied(output):
                return output
            }
        }
    }

    public struct ProcessResult: Sendable {
        public let status: Int32
        public let stdout: String
        public let stderr: String
        public let timedOut: Bool
    }

    public let outputLimit: Int
    public let authorizationHandler: AgentToolAuthorizationHandler?
    public let subAgentRuntime: DirectSubAgentRuntime
    public let mcpRuntime: DirectMCPToolRuntime
    public let swiftFeatureRuntime: SwiftFeatureRuntime
    /// The identity of this executor in the screen share of its
    /// ``swiftFeatureRuntime`` (``SwiftFeatureScreenShare/Owner/executorID`` and
    /// the key of ``SwiftFeatureScreenShare/declare(_:executorID:)``): new for
    /// every executor, so two executors that share a runtime never share an owner.
    package nonisolated let screenShareOwnerID = UUID()
    /// The transient coordinator/agent bus; never part of session snapshots.
    public let sharedChat: AgentSharedChat
    public let sharedChatSenderID: String?
    public let sharedChatRootSessionID: String?
    /// The in-memory history every call of this executor is recorded in,
    /// under the session that owns it (``ToolCallHistory``): the one its
    /// owner gave it, or none, in which case the executor records nothing and
    /// never creates a history of its own. Only the terminal's runner
    /// activates one, through
    /// ``AgentRuntimeConfiguration/toolCallHistory``; the executors of its
    /// delegated agents get it from the configuration of their backend, which
    /// descends from this executor's.
    nonisolated let toolCallHistory: ToolCallHistory?
    /// Takes the secrets of ZenCODE out of every result this executor builds.
    nonisolated let secretFilter: ToolOutputSecretFilter
    /// The host of the `sessions.*` tools this executor was built with, `nil`
    /// without one. What it offers is ``offeredSessionToolHost``, never this.
    nonisolated let sessionToolHost: SessionToolHost?
    /// Delegation identity stamped onto every authorization request this
    /// executor raises, or nil for the coordinator's own executor.
    ///
    /// Both halves must be present: the agent id says *who* is asking and the
    /// root session says *which* operator has to be asked. Only a child
    /// executor carries both, so the coordinator keeps producing plain
    /// turn-scoped requests. The value is derived from executor state the
    /// runtime set when the sub-agent was created — never from model output —
    /// because the runner grants delegated requests on the strength of it.
    var delegatedAuthorizationIdentity: AgentToolAuthorizationRequest.DelegatedIdentity? {
        guard let sharedChatSenderID, let sharedChatRootSessionID else {
            return nil
        }
        return AgentToolAuthorizationRequest.DelegatedIdentity(
            agentID: sharedChatSenderID,
            rootSessionID: sharedChatRootSessionID
        )
    }
    public let todoRuntime = DirectTodoRuntime()
    public let taskToolAdapter = DirectTaskToolAdapter()
    public let execJobRuntime: DirectExecJobRuntime
    /// The sandboxes of the commands of `local.exec`, in the foreground or not.
    var execSandboxes: DirectExecSandboxes
    public let preferredWorkspaceRootURL: URL?
    public let toolExecutionContext: ToolExecutionContext
    /// The agent-runtime executor a sub-agent session borrows from its parent.
    ///
    /// A non-`nil` value makes this executor *delegated*
    /// (`isDelegatedExecutor`): it neither offers nor runs the tools reserved
    /// to the root session (`agent.create`, `agent.wait`, `agent.close`,
    /// `tasks.create`, `tasks.retry`, `tasks.cancel`), whatever its grant, and,
    /// for a session with no task, not even the `tasks.list`, `tasks.get`, and
    /// `tasks.update` reporting tools. Set it only for the session of a
    /// sub-agent, never for a root session. A delegated executor has no
    /// `sessions.*` tools either (``offeredSessionToolHost``).
    public var borrowedSubAgentToolExecutor: AgentBorrowedToolExecutor?
    /// Legacy/global providers used by runtimes that do not identify a session.
    public var toolProviderRegistry = AgentToolProviderRegistry()
    private var toolProviderRegistriesBySessionID: [String: AgentToolProviderRegistry] = [:]

    /// Creates an executor whose sub-agents resolve their profiles with the
    /// live profile resolver.
    ///
    /// - Parameter borrowedSubAgentToolExecutor: The parent's agent-runtime
    ///   executor, for the session of a sub-agent only. A non-`nil` value makes
    ///   the executor delegated (see ``borrowedSubAgentToolExecutor``): it
    ///   neither offers nor runs the tools reserved to the root session and,
    ///   with no task, not even the `tasks.*` reporting tools. Leave it `nil`
    ///   for a root session.
    public init(
        outputLimit: Int = 48_000,
        authorizationHandler: AgentToolAuthorizationHandler? = nil,
        mcpRuntime: DirectMCPToolRuntime = DirectMCPToolRuntime(),
        swiftFeatureRuntime: SwiftFeatureRuntime = SwiftFeatureRuntime(),
        preferredWorkspaceRootURL: URL? = nil,
        borrowedSubAgentToolExecutor: AgentBorrowedToolExecutor? = nil,
        sharedChat: AgentSharedChat? = nil,
        sharedChatSenderID: String? = nil,
        sharedChatRootSessionID: String? = nil,
        toolExecutionContext: ToolExecutionContext = ToolExecutionContext(),
        subAgentContextualBackendFactory: @escaping DirectSubAgentContextualBackendFactory
    ) {
        self.init(
            outputLimit: outputLimit,
            authorizationHandler: authorizationHandler,
            mcpRuntime: mcpRuntime,
            swiftFeatureRuntime: swiftFeatureRuntime,
            preferredWorkspaceRootURL: preferredWorkspaceRootURL,
            borrowedSubAgentToolExecutor: borrowedSubAgentToolExecutor,
            sharedChat: sharedChat,
            sharedChatSenderID: sharedChatSenderID,
            sharedChatRootSessionID: sharedChatRootSessionID,
            toolCallHistory: nil,
            toolExecutionContext: toolExecutionContext,
            subAgentContextualBackendFactory: subAgentContextualBackendFactory
        )
    }

    /// The executor of the initializer above that records its calls in
    /// `toolCallHistory` (``toolCallHistory``), and its background jobs in
    /// `execJobRegistry`; `nil` records nothing. `sessionToolHost` runs its
    /// `sessions.*` tools (``offeredSessionToolHost``). `secretFilter` is another
    /// than the one of the settings, and `sandboxHelperExecutable`
    /// (``DirectExecSandboxes``) is given, only in tests.
    init(
        outputLimit: Int = 48_000,
        authorizationHandler: AgentToolAuthorizationHandler? = nil,
        mcpRuntime: DirectMCPToolRuntime = DirectMCPToolRuntime(),
        swiftFeatureRuntime: SwiftFeatureRuntime = SwiftFeatureRuntime(),
        preferredWorkspaceRootURL: URL? = nil,
        borrowedSubAgentToolExecutor: AgentBorrowedToolExecutor? = nil,
        sharedChat: AgentSharedChat? = nil,
        sharedChatSenderID: String? = nil,
        sharedChatRootSessionID: String? = nil,
        toolCallHistory: ToolCallHistory?,
        execJobRegistry: DirectExecJobRegistry? = nil,
        sessionToolHost: SessionToolHost? = nil,
        secretFilter: ToolOutputSecretFilter = .live,
        sandboxHelperExecutable: URL? = nil,
        toolExecutionContext: ToolExecutionContext = ToolExecutionContext(),
        subAgentContextualBackendFactory: @escaping DirectSubAgentContextualBackendFactory
    ) {
        self.init(
            outputLimit: outputLimit,
            authorizationHandler: authorizationHandler,
            mcpRuntime: mcpRuntime,
            swiftFeatureRuntime: swiftFeatureRuntime,
            preferredWorkspaceRootURL: preferredWorkspaceRootURL,
            borrowedSubAgentToolExecutor: borrowedSubAgentToolExecutor,
            subAgentContextualBackendFactory: subAgentContextualBackendFactory,
            subAgentProfileResolver: DirectSubAgentRuntime.liveProfileResolver,
            coordinatesLiveManifestReads: true,
            sharedChat: sharedChat,
            sharedChatSenderID: sharedChatSenderID,
            sharedChatRootSessionID: sharedChatRootSessionID,
            toolCallHistory: toolCallHistory,
            execJobRegistry: execJobRegistry,
            sessionToolHost: sessionToolHost,
            secretFilter: secretFilter,
            sandboxHelperExecutable: sandboxHelperExecutable,
            toolExecutionContext: toolExecutionContext
        )
    }

    /// Creates an executor whose sub-agents resolve their profiles with
    /// `subAgentProfileResolver`.
    ///
    /// - Parameter borrowedSubAgentToolExecutor: The parent's agent-runtime
    ///   executor, for the session of a sub-agent only. A non-`nil` value makes
    ///   the executor delegated (see ``borrowedSubAgentToolExecutor``): it
    ///   neither offers nor runs the tools reserved to the root session and,
    ///   with no task, not even the `tasks.*` reporting tools. Leave it `nil`
    ///   for a root session.
    public init(
        outputLimit: Int = 48_000,
        authorizationHandler: AgentToolAuthorizationHandler? = nil,
        mcpRuntime: DirectMCPToolRuntime = DirectMCPToolRuntime(),
        swiftFeatureRuntime: SwiftFeatureRuntime = SwiftFeatureRuntime(),
        preferredWorkspaceRootURL: URL? = nil,
        borrowedSubAgentToolExecutor: AgentBorrowedToolExecutor? = nil,
        toolExecutionContext: ToolExecutionContext = ToolExecutionContext(),
        subAgentContextualBackendFactory: @escaping DirectSubAgentContextualBackendFactory,
        subAgentProfileResolver: @escaping DirectSubAgentProfileResolver
    ) {
        self.init(
            outputLimit: outputLimit,
            authorizationHandler: authorizationHandler,
            mcpRuntime: mcpRuntime,
            swiftFeatureRuntime: swiftFeatureRuntime,
            preferredWorkspaceRootURL: preferredWorkspaceRootURL,
            borrowedSubAgentToolExecutor: borrowedSubAgentToolExecutor,
            subAgentContextualBackendFactory: subAgentContextualBackendFactory,
            subAgentProfileResolver: subAgentProfileResolver,
            coordinatesLiveManifestReads: false,
            toolExecutionContext: toolExecutionContext
        )
    }

    private init(
        outputLimit: Int,
        authorizationHandler: AgentToolAuthorizationHandler?,
        mcpRuntime: DirectMCPToolRuntime,
        swiftFeatureRuntime: SwiftFeatureRuntime,
        preferredWorkspaceRootURL: URL?,
        borrowedSubAgentToolExecutor: AgentBorrowedToolExecutor?,
        subAgentContextualBackendFactory: @escaping DirectSubAgentContextualBackendFactory,
        subAgentProfileResolver: @escaping DirectSubAgentProfileResolver,
        coordinatesLiveManifestReads: Bool,
        sharedChat: AgentSharedChat? = nil,
        sharedChatSenderID: String? = nil,
        sharedChatRootSessionID: String? = nil,
        toolCallHistory: ToolCallHistory? = nil,
        execJobRegistry: DirectExecJobRegistry? = nil,
        sessionToolHost: SessionToolHost? = nil,
        secretFilter: ToolOutputSecretFilter = .live,
        sandboxHelperExecutable: URL? = nil,
        toolExecutionContext: ToolExecutionContext
    ) {
        self.outputLimit = outputLimit
        self.authorizationHandler = authorizationHandler
        self.mcpRuntime = mcpRuntime
        self.swiftFeatureRuntime = swiftFeatureRuntime
        self.sharedChat = sharedChat ?? AgentSharedChat()
        self.sharedChatSenderID = sharedChatSenderID?.nilIfBlank
        self.sharedChatRootSessionID = sharedChatRootSessionID?.nilIfBlank
        self.toolCallHistory = toolCallHistory
        self.sessionToolHost = sessionToolHost
        self.secretFilter = secretFilter
        self.execJobRuntime = DirectExecJobRuntime(registry: execJobRegistry, secretFilter: secretFilter)
        self.execSandboxes = DirectExecSandboxes(helperExecutable: sandboxHelperExecutable)
        self.toolExecutionContext = toolExecutionContext.resolved(
            fallbackAgentID: self.sharedChatSenderID
        )
        self.preferredWorkspaceRootURL = preferredWorkspaceRootURL?
            .standardizedFileURL
            .resolvingSymlinksInPath()
        self.borrowedSubAgentToolExecutor = borrowedSubAgentToolExecutor
        // Propagate this executor's SwiftFeatureRuntime to subagent backends so
        // they share the same discovery cache (consent, --list-tools results)
        // rather than each getting a fresh runtime.
        let parentSwiftFeatureRuntime = swiftFeatureRuntime
        self.subAgentRuntime = DirectSubAgentRuntime(
            contextualBackendFactory: { context in
                try subAgentContextualBackendFactory(
                    context.injecting(swiftFeatureRuntime: parentSwiftFeatureRuntime)
                )
            },
            profileResolver: subAgentProfileResolver,
            modelCatalogProvider: DirectSubAgentRuntime.liveModelCatalogProvider,
            coordinatesLiveManifestReads: coordinatesLiveManifestReads,
            sharedChat: self.sharedChat,
            sharedChatSenderID: self.sharedChatSenderID,
            sharedChatRootSessionID: self.sharedChatRootSessionID,
            parentProfileID: toolExecutionContext.profileID,
            parentProfileName: toolExecutionContext.profileName
        )
    }

    public func installTaskOrchestrator(
        _ orchestrator: SessionTaskOrchestrator
    ) async {
        await taskToolAdapter.installTaskOrchestrator(orchestrator)
        await subAgentRuntime.installTaskOrchestrator(orchestrator)
    }

    public func updateBorrowedSubAgentToolExecutor(
        _ executor: AgentBorrowedToolExecutor?
    ) {
        borrowedSubAgentToolExecutor = executor
    }

    public func updateSharedChatMessageAvailableHandler(
        _ handler: (@Sendable (String) -> Void)?
    ) async {
        await subAgentRuntime.updateSharedChatMessageAvailableHandler(handler)
    }

    public func updateSubAgentToolEventHandler(
        _ handler: DirectSubAgentToolEventHandler?
    ) async {
        await subAgentRuntime.updateSubAgentToolEventHandler(handler)
    }

    public func updateSubAgentStreamEventHandler(
        _ handler: DirectSubAgentStreamEventHandler?
    ) async {
        await subAgentRuntime.updateSubAgentStreamEventHandler(handler)
    }

    public func updateSubAgentResponseLanguageSectionProvider(
        _ provider: DirectSubAgentResponseLanguageSectionProvider?
    ) async {
        await subAgentRuntime.updateResponseLanguageSectionProvider(provider)
    }

    public func updateToolProviders(
        _ providers: [AgentToolProvider],
        sessionID: String? = nil
    ) async {
        guard let sessionID = sessionID?.nilIfBlank else {
            toolProviderRegistry.update(providers)
            return
        }

        var registry = toolProviderRegistriesBySessionID[sessionID]
            ?? AgentToolProviderRegistry()
        registry.update(providers)
        toolProviderRegistriesBySessionID[sessionID] = registry
    }

    public func removeToolProviders(sessionID: String) {
        toolProviderRegistriesBySessionID.removeValue(forKey: sessionID)
        execSandboxes.remove(sessionID: sessionID)
        // The session that owns the screen share ends it: the clients pass the
        // same session ID they run their tool calls with.
        releaseScreenShare(sessionID: sessionID)
    }

    func toolProviderRegistry(forSessionID sessionID: String?) -> AgentToolProviderRegistry {
        guard let sessionID = sessionID?.nilIfBlank else {
            return toolProviderRegistry
        }
        return toolProviderRegistriesBySessionID[sessionID] ?? toolProviderRegistry
    }

    public func shutdown() async {
        // The backend this executor served is gone, because the runtime closed
        // or because the model or the agent changed: its screen share goes too.
        releaseAllScreenShares()
        toolProviderRegistriesBySessionID.removeAll()
        execSandboxes.removeAll()
        await subAgentRuntime.shutdown()
        await execJobRuntime.shutdown()
    }

    public func closeSubAgent(id: String) async -> Bool {
        await subAgentRuntime.closeAgent(id: id)
    }

    public func closeSubAgentIfWorking(id: String, rootSessionID: String) async -> Bool {
        await subAgentRuntime.closeAgentIfWorking(id: id, rootSessionID: rootSessionID)
    }

    public func cancelSubAgentTurn(id: String, rootSessionID: String) async -> UInt64? {
        await subAgentRuntime.cancelAgentTurn(id: id, rootSessionID: rootSessionID)
    }

    public func interruptSubAgents(rootSessionID: String) async -> Int {
        await subAgentRuntime.interruptAgents(rootSessionID: rootSessionID)
    }

    /// Terminates every running `local.exec` background job owned by this
    /// executor, without waiting for them to exit. The exit monitor reaps each
    /// process; final transcripts stay pollable.
    public func interruptBackgroundJobs() async -> Int {
        await execJobRuntime.interruptRunningJobs()
    }

    public func subAgentSnapshots() async -> [DirectSubAgentRuntime.AgentSnapshot] {
        await subAgentRuntime.overviewSnapshots()
    }

    public func sharedChatParticipants(
        rootSessionID: String
    ) async -> [AgentSharedChat.Participant] {
        await subAgentRuntime.sharedChatParticipants(rootSessionID: rootSessionID)
    }

    public func sendSharedChatMessage(
        text: String,
        destination: AgentSharedChat.Destination,
        rootSessionID: String,
        messageID: UUID = UUID()
    ) async throws -> AgentSharedChat.Delivery {
        try await subAgentRuntime.sendSharedChatMessage(
            text: text,
            destination: destination,
            rootSessionID: rootSessionID,
            messageID: messageID
        )
    }

    func sendSharedChatTurnMessage(
        text: String,
        instruction: String,
        rootSessionID: String,
        messageID: UUID
    ) async throws -> AgentSharedChat.Delivery {
        try await subAgentRuntime.sendSharedChatTurnMessage(
            text: text,
            instruction: instruction,
            rootSessionID: rootSessionID,
            messageID: messageID
        )
    }

    func takeBackSharedChatTurnMessage(id: UUID, rootSessionID: String) async -> Bool {
        await subAgentRuntime.takeBackSharedChatTurnMessage(id: id, rootSessionID: rootSessionID)
    }

    public func drainCoordinatorSharedChatMessages(
        rootSessionID: String
    ) async -> [AgentSharedChat.Message] {
        await subAgentRuntime.drainCoordinatorSharedChatMessages(rootSessionID: rootSessionID)
    }

    public func sharedChatTranscriptMessages(
        rootSessionID: String
    ) async -> [AgentSharedChat.Message] {
        await subAgentRuntime.sharedChatTranscriptMessages(rootSessionID: rootSessionID)
    }
}

extension DirectToolExecutor {
    public func subAgentSnapshotEvents(rootSessionID: String) async -> AsyncStream<[DirectSubAgentRuntime.AgentSnapshot]> {
        await subAgentRuntime.snapshotEvents(rootSessionID: rootSessionID)
    }

    public func subAgentTranscript(
        agentID: String,
        rootSessionID: String
    ) async -> ChatSubAgentTranscript? {
        await subAgentRuntime.transcript(agentID: agentID, rootSessionID: rootSessionID)
    }
}
