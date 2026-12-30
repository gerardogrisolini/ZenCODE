//
//  AgentCoreSessionRunner.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation

public actor AgentCoreSessionRunner {
    /// Thrown internally when a backend creation is fenced out by a concurrent
    /// reset or shutdown, so `ensureBackend` retries instead of installing a
    /// backend that no longer belongs to the current runtime generation.
    typealias BackendInvalidatedError = AgentCoreBackendManager.InvalidatedError

    /// Identifies one incarnation of a session. Every `createSession` starts a
    /// new generation and every close/reset drops it, so work that started
    /// before the change cannot cache or restore state afterwards.
    public typealias SessionGeneration = AgentCoreSessionSnapshotStore.Generation

    var memoryLearningPermits: [String: MemoryLearningPermit] = [:]
    /// Memory work a turn leaves running after it has returned: the automatic
    /// consolidation of each session and, in headless runs, the recall
    /// maintenance flush (see `AgentCoreSessionRunner+BackgroundMemoryWork`).
    var backgroundMemoryWork = AgentCoreBackgroundMemoryWork()
    /// Set by the headless runner only: each turn flushes the recall
    /// maintenance in the background once its recall has completed.
    var flushesRecallMaintenanceAfterRecall = false
    var backendManager = AgentCoreBackendManager()
    var backend: AgentCoreBackend? {
        get { backendManager.backend }
        set { backendManager.backend = newValue }
    }
    /// Single-flight guard: concurrent `ensureBackend` callers join this task
    /// instead of each building their own `AgentCoreBackend`.
    var backendPreparation: Task<AgentCoreBackend, Error>? {
        get { backendManager.preparation }
        set { backendManager.preparation = newValue }
    }
    /// Bumped by every reset/shutdown so an in-flight backend creation that
    /// started earlier is discarded instead of overwriting newer state.
    var backendGeneration: UInt64 { backendManager.generation }
    /// Bumped only by shutdown (never by an ordinary backend reset). Work that
    /// entered before a shutdown compares against it and gives up instead of
    /// building a fresh backend for a runtime nobody is driving anymore.
    var shutdownGeneration: UInt64 { backendManager.shutdownGeneration }
    var activeRuntimeConfiguration: AgentCoreSessionConfiguration? {
        get { backendManager.activeConfiguration }
        set { backendManager.activeConfiguration = newValue }
    }
    var snapshotStore = AgentCoreSessionSnapshotStore()
    var sessions: [String: AgentCoreSessionConfiguration] {
        get { snapshotStore.configurations }
        set { snapshotStore.configurations = newValue }
    }
    var lastKnownSessionSnapshots: [String: AgentRuntimeSessionSnapshot] {
        get { snapshotStore.snapshots }
        set { snapshotStore.snapshots = newValue }
    }
    /// Session-scoped, mutable prompt-skill providers. Owned here so changing
    /// the skill selection updates only this snapshot and never the system
    /// prompt, allowlist, cache key, or remote session identity.
    var promptSkillProvidersBySessionID: [String: PromptSkillSessionProvider] = [:]
    /// Profile identity each session was last created or updated with, used
    /// to revoke the session's Builder feature exposures when its agent
    /// profile changes. Deliberately kept across a backend reset (model or
    /// agent switch), so the switch can be detected when the session is
    /// created again; dropped with the session by reset, close, and shutdown.
    var featureExposureProfileIdentities: [String: FeatureExposureProfileIdentity] = [:]
    /// Serializes complete prompt turns per session without coupling unrelated
    /// sessions. It is deliberately outside backend state so a turn remains
    /// ordered across backend creation, recovery, and finalisation.
    let sessionTurnLease: AgentSessionTurnLease
    /// Lifecycle-owned memory durability barrier. The public runner always
    /// uses the process registry; the internal initializer permits isolated
    /// lifecycle tests without mutating that shared actor.
    let memoryGraphStoreRegistry: MemoryGraphStoreRegistry
    /// Serializes session creation/recreation with history replacement for the
    /// same logical id. Close remains deliberately preemptive: it invalidates the
    /// generation while a suspended mutation unwinds, and a replacement checks
    /// that generation before every commit.
    let sessionMutationLease = AgentSessionTurnLease()
    /// Core-side owner of coordinator-mailbox monitoring, batching and the
    /// single-flight auto-trigger decision. Built lazily so its message source
    /// can capture this runner weakly and never form a reference cycle.
    var sharedChatCoordinatorStorage: AgentSharedChatCoordinator?
    /// Actor-isolated catalogue of readable `@mention` handles. Built lazily and
    /// reset alongside the shared-chat coordinator so aliases are never recycled
    /// within a session but start clean on a new one.
    var sharedChatMentionCatalogStorage: SharedChatMentionCatalog?
    /// Presentation-only tool lifecycle sink retained across backend rebuilds so
    /// delegated work that outlives its spawning turn keeps the same renderer.
    var subAgentToolEventHandler: DirectSubAgentToolEventHandler?
    /// The sink of the delegated agents' live turns, retained the same way.
    var subAgentStreamEventHandler: DirectSubAgentStreamEventHandler?
    var authorizationRouter = AgentCoreAuthorizationRouter()
    /// Session-scoped copy of the same handler, kept alive across turns.
    ///
    /// Delegated sub-agents keep executing tools after the turn that spawned
    /// them has returned, so their consent cannot hang off a turn-scoped entry.
    /// Keying by session (not by turn) also preserves per-origin routing: a
    /// session driven from Telegram keeps asking its own operator there. Only
    /// reset/shutdown clears this map; the per-prompt `defer` must not.
    let defaultToolAuthorizationHandler: AgentToolAuthorizationHandler?
    let mcpRuntime: DirectMCPToolRuntime
    /// Session-scoped feature runtime shared with the UI and remote tool
    /// executors. Its persistent-feature registry owns the connections of the
    /// features, so it must not be recreated for a live backend.
    public nonisolated let swiftFeatureRuntime: SwiftFeatureRuntime
    public let taskOrchestrator: SessionTaskOrchestrator
    /// The in-memory history of the tool calls of this runner's sessions
    /// (``ToolCallHistory``), read by ``toolCallHistory(sessionID:)``; `nil`
    /// when the runner does not record, which is every runner but the
    /// terminal's, the only one with a reader (`/tools logs`). It lasts as
    /// long as the runner, which is the process for the terminal: a backend
    /// rebuilt for a model, agent, or working-directory change keeps
    /// recording in it (``AgentRuntimeConfiguration/toolCallHistory``), and so
    /// do the executors of the delegated agents. Never persisted; a sibling
    /// runner (``makeSiblingRunner(sessionToolHost:)``) of a recording runner has its own.
    nonisolated let toolCallHistoryStore: ToolCallHistory?
    /// The background jobs (`local.exec` with `background: true`) of this
    /// runner's sessions, their delegated agents' included: one session's can
    /// be followed and stopped apart from the others', across every backend the
    /// runner builds.
    package nonisolated let execJobRegistry = DirectExecJobRegistry()
    /// Who runs the `sessions.*` tools of this runner's sessions, `nil` when
    /// nothing hosts them. It reaches every backend the runner builds
    /// (``AgentRuntimeConfiguration/sessionToolHost``); a sibling runner
    /// (``makeSiblingRunner(sessionToolHost:)``) has the same one unless it is
    /// given its own.
    nonisolated let sessionToolHost: SessionToolHost?
    /// The descriptors of the tools of ``sessionToolHost``, empty without one.
    public nonisolated var sessionToolDescriptors: [DirectToolDescriptor] {
        sessionToolHost?.descriptors ?? []
    }
    /// The instructions of ``sessionToolHost``, `nil` without them.
    public nonisolated var sessionToolInstructions: String? {
        sessionToolHost?.instructions
    }
    let backendFactory: AgentRuntimeBackendFactory?
    /// Process-wide DS4 engine owner, closed by `shutdown()` once no DS4
    /// session is live. The public initializer always uses the shared registry.
    let ds4EngineRegistry: DS4EngineRegistry

    public init(
        defaultToolAuthorizationHandler: AgentToolAuthorizationHandler? = nil,
        mcpRuntime: DirectMCPToolRuntime = DirectMCPToolRuntime(),
        swiftFeatureRuntime: SwiftFeatureRuntime = SwiftFeatureRuntime(),
        backendFactory: AgentRuntimeBackendFactory? = nil,
        taskOrchestrator: SessionTaskOrchestrator? = nil,
        taskGraphStore: SessionTaskGraphStore? = SessionTaskGraphStore()
    ) {
        self.init(
            defaultToolAuthorizationHandler: defaultToolAuthorizationHandler,
            mcpRuntime: mcpRuntime,
            swiftFeatureRuntime: swiftFeatureRuntime,
            backendFactory: backendFactory,
            taskOrchestrator: taskOrchestrator,
            taskGraphStore: taskGraphStore,
            sessionTurnLease: AgentSessionTurnLease(),
            memoryGraphStoreRegistry: .shared
        )
    }

    init(
        defaultToolAuthorizationHandler: AgentToolAuthorizationHandler? = nil,
        mcpRuntime: DirectMCPToolRuntime = DirectMCPToolRuntime(),
        swiftFeatureRuntime: SwiftFeatureRuntime = SwiftFeatureRuntime(),
        backendFactory: AgentRuntimeBackendFactory? = nil,
        taskOrchestrator: SessionTaskOrchestrator? = nil,
        taskGraphStore: SessionTaskGraphStore? = SessionTaskGraphStore(),
        sessionTurnLease: AgentSessionTurnLease,
        memoryGraphStoreRegistry: MemoryGraphStoreRegistry = .shared,
        ds4EngineRegistry: DS4EngineRegistry = .shared,
        toolCallHistory: ToolCallHistory? = nil,
        sessionToolHost: SessionToolHost? = nil
    ) {
        self.defaultToolAuthorizationHandler = defaultToolAuthorizationHandler
        self.mcpRuntime = mcpRuntime
        self.swiftFeatureRuntime = swiftFeatureRuntime
        self.backendFactory = backendFactory
        self.taskOrchestrator = taskOrchestrator
            ?? SessionTaskOrchestrator(store: taskGraphStore)
        self.sessionTurnLease = sessionTurnLease
        self.memoryGraphStoreRegistry = memoryGraphStoreRegistry
        self.ds4EngineRegistry = ds4EngineRegistry
        self.toolCallHistoryStore = toolCallHistory
        self.sessionToolHost = sessionToolHost
    }

    /// The runner's current access mode for gated tools.
    ///
    /// The mode is runner-wide: it applies to every session this runner
    /// serves. It is transient and never persisted, so a new runner starts in
    /// ``AgentLocalExecAccessMode/standard``. While it is
    /// ``AgentLocalExecAccessMode/fullAccess``, `local.exec` and every other
    /// gated tool call are admitted without asking the tool authorization
    /// handler.
    public func localExecAccessMode() -> AgentLocalExecAccessMode {
        authorizationRouter.localExecAccessMode
    }

    /// Switches the runner-wide access mode to the other value
    /// (``AgentLocalExecAccessMode/next``) and returns the new mode.
    ///
    /// The change applies to every session of this runner, including a turn
    /// that is running, from its next gated tool call. It is transient and
    /// never persisted. In ``AgentLocalExecAccessMode/fullAccess`` the tool
    /// authorization handler is not asked for `local.exec` or any other gated
    /// tool; back in ``AgentLocalExecAccessMode/standard`` it is asked again.
    @discardableResult
    public func toggleLocalExecAccessMode() -> AgentLocalExecAccessMode {
        authorizationRouter.toggleLocalExecAccessMode()
    }

    /// Sets the runner-wide access mode to `mode`, with the same scope as
    /// ``toggleLocalExecAccessMode()``: every session of this runner, from
    /// its next gated tool call, transient and never persisted. Setting the
    /// mode the runner already has changes nothing.
    public func setLocalExecAccessMode(_ mode: AgentLocalExecAccessMode) {
        authorizationRouter.setLocalExecAccessMode(mode)
    }

    /// A new runner that shares with this one what is process-wide: the
    /// default tool authorization handler, the MCP runtime with its connected
    /// external servers, the feature runtime, the backend factory, the
    /// task-graph store, and the memory and DS4 registries. Everything else
    /// is its own: backend, sessions, turn and mutation leases, the
    /// authorization router (starting in ``AgentLocalExecAccessMode/standard``),
    /// shared chat, tool-call history (its own, and only when this runner
    /// records one), and task orchestrator (with this one's limits). A model,
    /// agent, or working-directory change on one runner never resets the
    /// backend or the sessions of the other.
    /// The `sessions.*` tools of its sessions are run by `sessionToolHost`, or
    /// by the host of this runner's when `nil`.
    ///
    /// Shut a sibling down with ``shutdown(keepingExternalTools:)`` and
    /// `true`: its owner still runs on the shared MCP runtime.
    nonisolated func makeSiblingRunner(sessionToolHost: SessionToolHost? = nil) -> AgentCoreSessionRunner {
        AgentCoreSessionRunner(
            defaultToolAuthorizationHandler: defaultToolAuthorizationHandler,
            mcpRuntime: mcpRuntime,
            swiftFeatureRuntime: swiftFeatureRuntime,
            backendFactory: backendFactory,
            taskOrchestrator: SessionTaskOrchestrator(
                limits: taskOrchestrator.limits,
                store: taskOrchestrator.store
            ),
            taskGraphStore: nil,
            sessionTurnLease: AgentSessionTurnLease(),
            memoryGraphStoreRegistry: memoryGraphStoreRegistry,
            ds4EngineRegistry: ds4EngineRegistry,
            toolCallHistory: toolCallHistoryStore == nil ? nil : ToolCallHistory(),
            sessionToolHost: sessionToolHost ?? self.sessionToolHost
        )
    }

    func createBackendSession(
        _ backend: AgentCoreBackend,
        configuration: AgentCoreSessionConfiguration
    ) async {
        await backend.createSession(
            id: configuration.sessionID,
            cwd: configuration.workingDirectoryPath,
            systemPrompt: configuration.systemPrompt,
            dynamicContext: configuration.dynamicContext,
            history: configuration.history,
            cacheKey: configuration.cacheKey,
            allowedToolNames: configuration.allowedToolNames,
            thinkingSelection: configuration.thinkingSelection,
            preserveThinking: configuration.preserveThinking,
            responseLanguageSection: configuration.responseLanguageSection
        )
    }

    public func createSession(
        configuration: AgentCoreSessionConfiguration
    ) async throws {
        try await sessionMutationLease.withLease(
            sessionID: configuration.sessionID
        ) { [self] in
            try await createSessionUsingMutationLease(configuration: configuration)
        }
    }

    private func createSessionUsingMutationLease(
        configuration: AgentCoreSessionConfiguration
    ) async throws {
        // Before the session can run a round: a profile change, or a session
        // created again after its reset or close, starts without exposures.
        await reconcileFeatureExposures(with: configuration)
        try await taskOrchestrator.registerSession(
            id: configuration.sessionID,
            workingDirectory: URL(fileURLWithPath: configuration.workingDirectoryPath)
        )
        _ = ensurePromptSkillProvider(sessionID: configuration.sessionID)
        let backend = try await ensureBackend(configuration: configuration)
        let generation = backendGeneration
        await createBackendSession(backend, configuration: configuration)
        try verifyBackendGeneration(generation)
        sessions[configuration.sessionID] = configuration
        beginSessionGeneration(for: configuration.sessionID)
        ZenLogger.debug(
            .viewModelRuntime,
            "agent core session runner created session id=\(configuration.sessionID) history=\(configuration.history.count) tools=\(configuration.allowedToolNames?.count ?? 0)."
        )
    }

    public func updateSessionOptions(
        configuration: AgentCoreSessionConfiguration
    ) async throws {
        await reconcileFeatureExposures(with: configuration)
        let backend = try await ensureBackend(configuration: configuration)
        let generation = backendGeneration
        await backend.updateSessionOptions(
            id: configuration.sessionID,
            systemPrompt: configuration.systemPrompt,
            dynamicContext: configuration.dynamicContext,
            allowedToolNames: configuration.allowedToolNames,
            thinkingSelection: configuration.thinkingSelection,
            preserveThinking: configuration.preserveThinking,
            responseLanguageSection: configuration.responseLanguageSection
        )
        try verifyBackendGeneration(generation)
        sessions[configuration.sessionID] = configuration
    }

    /// Updates only the session-scoped prompt-skill selection. This mutates the
    /// provider snapshot in place and never changes the system prompt,
    /// allowlist, cache key, history, or remote session identity, so the
    /// KV-cache prefix and any remote continuation stay valid across selection
    /// changes.
    public func updatePromptSkillSelection(
        _ skills: [PromptSkill],
        sessionID: String
    ) async {
        let provider = ensurePromptSkillProvider(sessionID: sessionID)
        await provider.update(skills)
    }

    private func ensurePromptSkillProvider(sessionID: String) -> PromptSkillSessionProvider {
        if let existing = promptSkillProvidersBySessionID[sessionID] {
            return existing
        }
        let provider = PromptSkillSessionProvider()
        promptSkillProvidersBySessionID[sessionID] = provider
        return provider
    }

    public func preloadModel(
        configuration: AgentCoreSessionConfiguration,
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> String {
        let backend = try await ensureBackend(configuration: configuration)
        let generation = backendGeneration
        let modelID = try await backend.preloadModel(onEvent: onEvent)
        try verifyBackendGeneration(generation)
        return modelID
    }

}
