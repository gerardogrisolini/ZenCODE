//
//  ZenCODEACPBridge.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import FeatureMCPBridgeKit
import Foundation
import ToolCore
import ZenCODERuntime

/// Thrown once `shutdown()` latched: by `ensureNotShutDown()`, by a host that
/// shut down, and by `lifecycleOperationFenceError()` for an operation fenced
/// by the shutdown.
///
/// It is deliberately *not* an `ACPError`: the transport is closing, so the
/// request is abandoned without writing a JSON-RPC response. It means
/// "shutdown" and nothing else: a lifecycle operation whose incarnation ended
/// while the transport is still open (`session/close`, or a replacement of the
/// same id) fails with an `ACPError` instead, because JSON-RPC requires a
/// response (see `lifecycleOperationFenceError()`). Wire format for every
/// other outcome is unchanged.
struct ACPShutdownFenceError: Error {}

public actor ZenCODEACPBridge {
    /// The ACP side of one session incarnation: the writer-facing state the
    /// bridge keeps next to the incarnation the ``ChatSessionHost`` runs for
    /// it (its controller, its prompt reservation, and its epoch). The
    /// incarnation binding (`slotID`, `epoch`, `controller`) never changes:
    /// a same-epoch reconstruction (refresh, mention, reconfiguration)
    /// inherits it with the presentation state, and a new epoch is a new
    /// entry.
    public struct SessionState {
        public let id: String
        public let cwd: String
        public let allowedToolNames: Set<String>?
        /// The session's own tool grant before the selected agent narrowed it:
        /// the client request's grant (or the agent's, without one), the tools
        /// of the MCP servers the client provided (or, for a server a loaded
        /// feature of the same name replaced, the tools of that feature), and
        /// the prompt-skill tools (see `sessionBaseAllowedToolNames`). An agent
        /// mention recomposes the grant from it, so routing the session to
        /// another agent keeps the servers, the replacing features, and the
        /// request's restriction. `nil` is a session whose own
        /// grant is not a restriction.
        var baseAllowedToolNames: Set<String>?
        public let configuration: AgentCoreSessionConfiguration
        /// Identifies this incarnation of the session. `session/close` and
        /// `shutdown` drop it, so work started under an older epoch can never
        /// write state back into a newer session with the same id.
        public let epoch: UInt64
        /// The slot of the host that runs this incarnation: one per ACP
        /// session, closed with it.
        let slotID: ChatSlotID
        public var selectedAgent: AgentProfile?
        /// The prompt skills the session's `/skills` set, in catalog order;
        /// `nil` until one does, and then the ones `selectedAgent` declares
        /// apply. The selection belongs to this incarnation: a same-epoch
        /// reconstruction (refresh, model change) keeps it, and an agent
        /// mention drops it, because the profile the session is routed to
        /// brings its own. Never part of the system prompt, the allowlist, or
        /// the cache key: only the runner's session-scoped skill provider
        /// reads it.
        var skillOverride: [PromptSkill]?
        /// The text the client appended to the system prompt with the standard
        /// `systemPrompt` of `session/new`, `session/load`, or `session/resume`
        /// (see `ZenCODEACPBridge+ClientSystemPrompt.swift`). ACP presentation
        /// of the client: never persisted, and never restored from a saved
        /// session. It belongs to this incarnation: every recomposition of the
        /// session's prompt appends it again, and a same-epoch reconstruction
        /// keeps it.
        var clientSystemPrompt: String?
        /// The directories the client added to the workspace of the session
        /// with the standard `additionalDirectories` of `session/new`,
        /// `session/load`, or `session/resume` (see
        /// `ZenCODEACPBridge+AdditionalDirectories.swift`): standardized,
        /// absolute, without duplicates and without `cwd`, which stays the
        /// main directory. ACP presentation of the client, like
        /// ``clientSystemPrompt``: never persisted, and never restored from a
        /// saved session. It belongs to this incarnation: every recomposition
        /// of the session's prompt names the roots again, every turn binds
        /// them to the tool layer (`SessionWorkspaceRoots`), and a same-epoch
        /// reconstruction keeps them.
        var additionalDirectories: [URL] = []
        var presentedCommands: JSONValue?
        var promptUpdatePipeline: ACPPromptUpdatePipeline?
        /// The tool calls of the session's own agent the prompt now running
        /// showed the client, by id (`ACPPresentedToolCalls`): presentation
        /// only, so a permission request that arrives while that prompt runs
        /// knows whether the client already shows the call
        /// (`clientKnowsPermissionToolCall(_:)`). Set and cleared with
        /// ``promptUpdatePipeline``: `nil` while no prompt presents the
        /// session, and then no root call is known.
        var promptPresentedToolCalls: ACPPresentedToolCalls?
        /// The delegated tool calls (`acp:tool:<agent>:<call>`) the client was
        /// announced with a `tool_call`, by a delegated agent's tool event or
        /// by a permission request, and whether each still owes the client its
        /// final state (see `ACPDelegatedToolPresentation.swift`). The
        /// incarnation's, not a prompt's: a delegated agent keeps working, asks
        /// permissions, and completes its tools outside the prompt that was
        /// running.
        var delegatedToolCalls = ACPDelegatedToolCallLedger()
        /// The live shared-chat messages of the session's room already
        /// presented to the client, by id, with their send instant (see
        /// `ACPSharedChatPresentation.swift`). Presentation only: the room's
        /// mailboxes are never drained for it.
        var presentedSharedChatMessages: [UUID: Date] = [:]
        /// The instant the incarnation started presenting the room: an older
        /// message (one a previous incarnation of the same session id may have
        /// seen) is never presented.
        var sharedChatPresentationStart = Date()
        var tasklessObserver: Task<Void, Never>?
        /// The incarnation's observer of the session's task-graph events: it
        /// publishes the plan of a graph that changes while no prompt owns the
        /// presentation (see `ACPTaskGraphObserver.swift`).
        var taskGraphObserver: Task<Void, Never>?
        var tasklessPresentation = ACPTasklessPresentation()
        var taskPresentation = ACPTaskPresentation()
        /// Transient fence: only cancellation of this workflow prompt may arm recovery.
        var activeWorkflowPromptID: UUID? = nil
        /// The task of the prompt that holds the reservation, registered
        /// under it (`activePromptTaskID` is the prompt's id), so a cancel
        /// and a release touch only the task of their own prompt.
        public var activePromptTask: Task<PromptCompletion, Error>?
        var activePromptTaskID: UUID? = nil
        /// The saved session this incarnation is saved as, once it was saved
        /// or when it was restored from one (see
        /// `ZenCODEACPBridge+SessionPersistence.swift`).
        var savedSessionLink: ACPSavedSessionLink? = nil
        /// What a saved session presents of a user message the turn sent the
        /// model with the context Xcode added: the operator's text alone, by
        /// the model's prompt (trimmed, as the history records it). Only
        /// presentation: the model and the history keep the whole prompt (see
        /// `ZenCODEACPBridge+SessionPersistence.swift`).
        var promptDisplayTexts: [String: String] = [:]
        /// The title the client holds for the session (`session_info_update`):
        /// `nil` until the session has one. It is born once: from the first
        /// prompt of the conversation, or, in a restored session, from the saved
        /// name or the first prompt of its history. It never changes after that
        /// (see ``ZenCODEACPBridge/presentSessionTitleIfNeeded(fromPrompt:sessionID:epoch:)``).
        var sessionTitle: String? = nil
        /// The session's shared chat controller: it runs the prompt turns and
        /// owns the `/plan` and `/goal` command state of this incarnation. A
        /// same-epoch reconstruction keeps it; a new epoch gets a fresh one
        /// from the host. Its command state is read and written through it,
        /// under its lock, inside the fenced `updateLiveSession` closures.
        let controller: ChatSessionController

        /// The prompt reservation of this incarnation for `promptID`, as the
        /// host identifies it.
        func promptReservation(_ promptID: UUID) -> ChatPromptReservation {
            ChatPromptReservation(slotID: slotID, sessionID: id, epoch: epoch, promptID: promptID)
        }
    }

    public struct PromptCompletion: Sendable {
        public let text: String
        /// Final assistant block delimited by tool calls, rather than the
        /// runtime's aggregate response text.
        public let finalAssistantBlock: String?
        public let stopReason: String
        public let modelID: String
        /// The files the turn changed, presented with the turn's ending.
        let fileChangeSummary: TurnFileChangeSummary?
    }

    /// Identifies the session incarnation a lifecycle operation acts on, so a
    /// `session/close` can invalidate that operation without touching lifecycle
    /// work belonging to other sessions or to a newer incarnation.
    struct SessionBinding: Hashable {
        let sessionID: String
        let epoch: UInt64
    }

    public let configuration: AgentConfiguration
    public let writer: ACPWriter
    public let permissionBroker: ACPPermissionBroker
    /// `true` when ZenCODE has no usable configuration yet. `initialize` and
    /// `authenticate` still answer so the client can offer the terminal setup
    /// method, which runs `zen --setup`; every handler that would build a
    /// session or a backend answers with the ACP `auth_required` error instead
    /// (see `ensureConfigured()`). The bridge never reloads the configuration:
    /// after the setup the client reconnects to a fresh process.
    let setupRequired: Bool
    var clientFileSystem: ACPClientFileSystem?
    /// Explicit form elicitation support advertised by initialize.
    var clientSupportsFormElicitation = false
    /// The container every ACP session runs in: one slot per session, whose
    /// incarnation owns the controller, the epoch, and the prompt
    /// reservation (see ``ChatSessionHost``). The host also owns the runner,
    /// the Telegram router and dispatcher the slots' channels share, and the
    /// sleep assertion.
    let host: ChatSessionHost
    /// The host's runner.
    public let sessionRunner: AgentCoreSessionRunner
    /// The ACP state of every live session, by session id. An entry is the
    /// bridge's own view of the incarnation its `epoch` names: it is published
    /// after the host runs the incarnation and removed, before any
    /// suspension, when the session closes, so the bridge checks its own
    /// liveness synchronously (`liveSession`, `updateLiveSession`) and asks
    /// the host only what the host owns, the prompt reservation.
    public var sessions: [String: SessionState] = [:]
    /// What the MCP servers of every live incarnation were composed from, by
    /// session id: the session's own grant before the servers, and the list
    /// of servers it was last provided with (see
    /// `ZenCODEACPBridge+LiveSessionMCPServers.swift`). Published and dropped
    /// with the entry in ``sessions`` it names by epoch, so the restore of a
    /// live session applies a new list without keeping the old servers'
    /// tools in the grant.
    var sessionMCPCompositions: [String: ACPSessionMCPComposition] = [:]
    /// The channel hooks of every slot the bridge opens (see
    /// ``ACPSessionChannelHooks``): the slots and their controllers hold them
    /// weakly, the bridge owns them.
    let slotChannelHooks = ACPSessionChannelHooks()
    /// Latches on `shutdown()` so late prompt completions and new requests
    /// cannot repopulate session state after the transport closed.
    ///
    /// The bridge's own copy of the fence, latched before its first
    /// suspension: every handler checks it synchronously before it looks a
    /// session up. The host latches its own in the same step
    /// (`host.beginShutdown()`, which refuses every new reservation) and ends
    /// its slots in `host.shutdown()`, which the bridge's `shutdown()` calls
    /// last.
    private var didShutDown = false
    /// Authentication method IDs advertised by the most recent `initialize`.
    /// `authenticate` must only acknowledge one of these methods; keeping the
    /// values here avoids accepting a method that was never offered to this
    /// client (or one offered to a different initialization request).
    var advertisedAuthenticationMethodIDs: Set<String> = []
    /// Tokens of lifecycle operations (`session/new`, `load`, `resume`,
    /// `set_model`, `set_config_option`) that are currently suspended. Cleared
    /// wholesale by `shutdown()`, which turns every later re-check into a
    /// `ACPShutdownFenceError` (see `lifecycleOperationFenceError()`).
    private var lifecycleOperations: Set<UInt64> = []
    /// Session incarnation a lifecycle operation acts on, for the handlers that
    /// mutate an existing session. `session/close` invalidates exactly the
    /// operations bound to the incarnation it closes, and nothing else.
    private var lifecycleOperationBindings: [UInt64: SessionBinding] = [:]
    private var nextLifecycleOperationToken: UInt64 = 1
    /// The lifecycle operation opening a session id that the process does not
    /// hold yet, by session id.
    ///
    /// `session/load` and `session/resume` claim the id in the same synchronous
    /// step that finds it not live, before their first suspension: two of them
    /// for one id would each open an incarnation, and the one that publishes
    /// last would replace the other's entry, leaving its host slot, its MCP
    /// servers, and its task-graph observer behind. The claim is released by the
    /// restore that holds it (`releaseSessionRestore`), and invalidated — not
    /// removed — by `session/close` and `session/delete`, so the restore answers
    /// with an error and still holds the id until it unwinds.
    private var sessionRestores: [String: UInt64] = [:]
    /// `session/prompt` handlers currently running, by session id. This tracks
    /// the *ACP wrapper* — the task that flushes buffered updates, refreshes
    /// session state and writes the final `stopReason` reply. A
    /// `session/close` that cancelled the backend turn must also wait for this
    /// handler to finish, or its unwind can reach the wire after the close
    /// reply.
    private var promptHandlersInFlight: [String: Set<UUID>] = [:]

    /// Returns the in-flight prompt tokens for the current session incarnation.
    /// Callers that will suspend during teardown use this snapshot to avoid
    /// draining handlers registered by a later session with the same ID.
    func promptHandlerTokensSnapshot(sessionID: String) -> Set<UUID> {
        promptHandlersInFlight[sessionID] ?? []
    }
    /// Closes currently draining a specific set of prompt handlers. The set is
    /// captured when the close starts, so a session re-created with the same
    /// id mid-drain cannot extend the close's wait with an unrelated prompt.
    private var promptHandlerDrainWaiters: [String: [(tokens: Set<UUID>, continuation: CheckedContinuation<Void, Never>)]] = [:]
    /// The startup offers of the task graphs earlier sessions left
    /// incomplete, by session id: at most one per `session/new`
    /// incarnation, registered only when there is something to offer, and
    /// removed when its task ends, when `session/close` cancels it, or by
    /// `shutdown()`. Transient: nothing of it is persisted (see
    /// `ZenCODEACPBridge+ResumeTaskGraph.swift`).
    var resumableTaskGraphOffers: [String: ResumableTaskGraphOffer] = [:]
    /// The `session/prompt` handlers waiting for their session's offer to
    /// end, by prompt-handler token: a `session/cancel` of that incarnation
    /// marks them, so they end as `cancelled` without starting a turn.
    var promptsAwaitingResumableTaskGraphOffer: [UUID: ResumableTaskGraphOfferWait] = [:]

    public init(
        configuration: AgentConfiguration,
        writer: ACPWriter,
        backendFactory: AgentRuntimeBackendFactory? = nil,
        mcpRuntime: DirectMCPToolRuntime = DirectMCPToolRuntime(),
        swiftFeatureRuntime: SwiftFeatureRuntime = SwiftFeatureRuntime(),
        setupRequired: Bool = false
    ) {
        self.configuration = configuration
        self.writer = writer
        self.setupRequired = setupRequired
        let permissionBroker = ACPPermissionBroker(writer: writer)
        self.permissionBroker = permissionBroker
        let sessionRunner = AgentCoreSessionRunner(
            defaultToolAuthorizationHandler: { request in
                await permissionBroker.authorize(request)
            },
            mcpRuntime: mcpRuntime,
            swiftFeatureRuntime: swiftFeatureRuntime,
            backendFactory: backendFactory
        )
        self.sessionRunner = sessionRunner
        self.host = ChatSessionHost(
            runner: sessionRunner,
            environment: ChatSessionEnvironment(
                configuration: configuration,
                featureRuntime: sessionRunner.swiftFeatureRuntime,
                userHomeDirectoryURL: UserHomeDirectory.current()
            ),
            sleepAssertionReason: "ZenCODE ACP session active"
        )
        slotChannelHooks.bind(to: self)
    }

    public func shutdown() async {
        guard !didShutDown else {
            return
        }
        // Fence first, without suspending: every prompt still winding down is
        // now cancelled and forbidden from writing session state back.
        didShutDown = true
        // The host's copy of the fence, latched in the same step: nothing more
        // is reserved on any slot (no turn the slots' Telegram channels read
        // meanwhile), until `host.shutdown()` below ends them.
        host.beginShutdown()
        // Every lifecycle handler suspended right now is fenced: its next
        // re-check fails, so it cannot create a session, build a backend, or
        // answer on the closing transport.
        lifecycleOperations.removeAll()
        lifecycleOperationBindings.removeAll()
        sessionRestores.removeAll()
        // Unblock every close currently draining a prompt handler: its prompt
        // is cancelled below (and its late writes are already fenced by the
        // writer), so the close must be free to proceed to its own fenced
        // unwind instead of parking on a drain that will never resume it.
        let drainWaiters = promptHandlerDrainWaiters
        promptHandlerDrainWaiters.removeAll()
        // Withdraw every startup offer of old task graphs: its pending
        // `elicitation/create` returns (cancelled), so the offer ends
        // as Start fresh and the prompts waiting for it wake up fenced.
        let taskGraphOffers = cancelAllResumableTaskGraphOffers()
        let sessionIDs = Array(sessions.keys)
        let tasklessObservers = sessions.values.compactMap(\.tasklessObserver)
        for observer in tasklessObservers { observer.cancel() }
        let taskGraphObservers = sessions.values.compactMap(\.taskGraphObserver)
        for observer in taskGraphObservers { observer.cancel() }
        for sessionID in sessionIDs {
            // Fence the controller first: the cancelled turn must not write
            // command state back while it unwinds.
            sessions[sessionID]?.controller.cancelActiveTurn()
            sessions[sessionID]?.activePromptTask?.cancel()
            sessions[sessionID]?.activePromptTask = nil
            sessions[sessionID]?.activePromptTaskID = nil
        }
        for waiter in drainWaiters.flatMap(\.value) {
            waiter.continuation.resume()
        }
        // No snapshot refresh here: the fence above already makes every
        // `refreshSessionStateIfAvailable` a no-op, and `sessions` is dropped
        // immediately below, so awaiting the runner would only widen the
        // window in which late requests still observe live session entries.
        sessions.removeAll()
        sessionMCPCompositions.removeAll()
        // Close the transport before the first suspension. Everything the
        // bridge can still emit (a prompt that is unwinding, its buffered
        // updates, its final result, a late error response) goes through this
        // writer, so latching it here is what makes "nothing is written after
        // shutdown" true regardless of where in-flight work was parked.
        await writer.close()
        for observer in tasklessObservers { await observer.value }
        for observer in taskGraphObservers { await observer.value }
        for offer in taskGraphOffers { await offer.value }
        await permissionBroker.removeAllCachedDecisions()
        // The host ends every incarnation (its reservations are dead already:
        // no bridge entry names them) and shuts the runner down. Every
        // bridge-side check is fenced by its own latch and by the empty
        // `sessions`, so nothing awaited above could have reached the host.
        await host.shutdown()
    }

    /// `true` once `shutdown()` ran.
    var isShutDown: Bool {
        didShutDown
    }

    /// Re-checkable fence for lifecycle handlers.
    ///
    /// `newSession` and `restoreSession` suspend several times (MCP server
    /// registration, external-tool discovery) before they
    /// mutate `sessions`, call the runner, or write to the transport. Calling
    /// this after every such suspension guarantees a request that was already
    /// in flight when `shutdown()` latched can no longer create a session, spin
    /// up a backend, or emit a response on a closing transport.
    func ensureNotShutDown() throws {
        guard !didShutDown else {
            throw ACPShutdownFenceError()
        }
    }

    /// Fence for the handlers that need a configured ZenCODE: `session/new`,
    /// `session/load`, `session/resume`, `session/prompt` and
    /// `_zencode/model/preload`.
    ///
    /// The shutdown fence is checked first, so a request that reaches a bridge
    /// that already shut down is still abandoned silently instead of being
    /// answered with `auth_required` on a closed transport. It must be the
    /// first statement of the handler, before any lifecycle operation is
    /// registered or session state is touched.
    func ensureConfigured() throws {
        try ensureNotShutDown()
        guard !setupRequired else {
            throw ACPError.authRequired(Self.setupRequiredMessage)
        }
    }

    static let setupRequiredMessage =
        "Authentication required: ZenCODE is not configured. "
        + "Use the \"Set up ZenCODE\" terminal authentication method, or run `zen --setup` in a terminal."

    /// Registers a lifecycle operation and returns its cancellation token.
    ///
    /// `shutdown()` cancels every registered operation, so a handler blocked in
    /// a long `await` (an unreachable MCP server, a slow runner) is unblocked
    /// instead of completing its work against a dead transport.
    func registerLifecycleOperation() throws -> UInt64 {
        try ensureNotShutDown()
        let token = nextLifecycleOperationToken
        nextLifecycleOperationToken &+= 1
        lifecycleOperations.insert(token)
        return token
    }

    /// Binds an already-registered operation to one session incarnation.
    ///
    /// Handlers that mutate an existing session (`set_model`,
    /// `set_config_option`, the restore fast path) claim their token before the
    /// first `await`, but only learn which session they act on afterwards.
    /// Binding makes `session/close` on that session invalidate them, so a set
    /// or restore that was suspended in the runner cannot report success for a
    /// session that no longer exists.
    func bindLifecycleOperation(_ token: UInt64, sessionID: String, epoch: UInt64) {
        guard lifecycleOperations.contains(token) else {
            return
        }
        lifecycleOperationBindings[token] = SessionBinding(
            sessionID: sessionID,
            epoch: epoch
        )
    }

    /// Invalidates every lifecycle operation bound to this exact incarnation.
    /// Used by `session/close`, which must not disturb other sessions.
    func invalidateLifecycleOperations(sessionID: String, epoch: UInt64) {
        let binding = SessionBinding(sessionID: sessionID, epoch: epoch)
        let staleTokens = lifecycleOperationBindings
            .filter { $0.value == binding }
            .map(\.key)
        for token in staleTokens {
            lifecycleOperations.remove(token)
            lifecycleOperationBindings.removeValue(forKey: token)
        }
    }

    func finishLifecycleOperation(_ token: UInt64) {
        lifecycleOperations.remove(token)
        lifecycleOperationBindings.removeValue(forKey: token)
    }

    /// Fences one lifecycle operation without touching the others, as
    /// `session/close` fences the operations bound to the incarnation it ends.
    func invalidateLifecycleOperation(_ token: UInt64) {
        lifecycleOperations.remove(token)
        lifecycleOperationBindings.removeValue(forKey: token)
    }

    // MARK: - Restore claims

    /// Claims `sessionID` for the restore `operation` is opening, in one
    /// synchronous step: `false` when another restore already holds it.
    func reserveSessionRestore(_ sessionID: String, operation: UInt64) -> Bool {
        guard sessionRestores[sessionID] == nil else {
            return false
        }
        sessionRestores[sessionID] = operation
        return true
    }

    /// Releases the claim of `sessionID` when `operation` still holds it: a late
    /// release never frees the claim of a newer restore.
    func releaseSessionRestore(_ sessionID: String, operation: UInt64) {
        guard sessionRestores[sessionID] == operation else {
            return
        }
        sessionRestores.removeValue(forKey: sessionID)
    }

    /// Fences the restore of `sessionID` that is opening right now, if any: it
    /// answers the error of a closed session and cleans its own incarnation up,
    /// while the id stays claimed until it unwinds.
    func invalidateSessionRestore(_ sessionID: String) {
        guard let operation = sessionRestores[sessionID] else {
            return
        }
        invalidateLifecycleOperation(operation)
    }

    /// `true` while a restore of `sessionID` is opening it.
    func isSessionRestoreClaimed(_ sessionID: String) -> Bool {
        sessionRestores[sessionID] != nil
    }

    /// The answer to a restore of a session another request is opening.
    static func sessionRestoreBusyMessage(_ sessionID: String) -> String {
        "Session \(sessionID) is already being loaded or resumed. Retry after that request completes."
    }

    /// `true` while the operation is still registered, i.e. not fenced by a
    /// `shutdown()` or by a `session/close` of the incarnation it is bound to.
    ///
    /// It does not tell the two apart: the caller that fails the request
    /// takes the error from `lifecycleOperationFenceError()`, which answers a
    /// close and stays silent for a shutdown.
    func isLifecycleOperationLive(_ token: UInt64) -> Bool {
        guard !didShutDown, lifecycleOperations.contains(token) else {
            return false
        }
        guard let binding = lifecycleOperationBindings[token] else {
            return true
        }
        // Bound operations additionally require their incarnation to still be
        // the live one: a close followed by a new session with the same id must
        // not let stale work write into the newcomer.
        return sessions[binding.sessionID]?.epoch == binding.epoch
    }

    /// Combined re-check for a lifecycle operation after a suspension point.
    ///
    /// A fenced operation throws `lifecycleOperationFenceError()`: the
    /// `ACPShutdownFenceError` of a `shutdown()` (no response is written), or
    /// an `ACPError` the dispatcher answers when a `session/close` or a
    /// replacement of the same id ended the incarnation under the request.
    func ensureLifecycleOperationLive(_ token: UInt64) throws {
        guard isLifecycleOperationLive(token) else {
            throw lifecycleOperationFenceError()
        }
    }

    /// The failure of a lifecycle operation whose incarnation ended while it
    /// was suspended: a `session/close` (or a replacement of the same id)
    /// answers the request with a JSON-RPC error, because the transport is
    /// still open and JSON-RPC requires a response. A `shutdown()`, whose
    /// transport is closing, stays silent.
    func lifecycleOperationFenceError() -> Error {
        guard !didShutDown else {
            return ACPShutdownFenceError()
        }
        return ACPError.invalidParams(
            "The session was closed or replaced before this request completed."
        )
    }

    /// Opens, in the host, the slot and the incarnation of a new ACP session
    /// `sessionID` in `cwd`, before anything else of the session exists: its
    /// epoch stamps the MCP registrations and the lifecycle binding of the
    /// handler that publishes it. ACP presents each prompt through a presenter
    /// bound to that prompt, so the controller's default presenter presents
    /// only what happens while no prompt does, ACP never reads the transcript,
    /// and the slot publishes no
    /// state; the slot's hooks compose the turns of its Telegram channel as
    /// the editor's prompts (``ACPSessionChannelHooks``). A host that shut
    /// down meanwhile fences the handler.
    ///
    /// The session's consent host announces the delegated tool calls it asks
    /// a permission for, and its default presenter, which presents what
    /// happens while no prompt does, presents the delegated agents' tool
    /// calls and the workflow notices then (see
    /// `ACPDelegatedToolPresentation.swift`).
    func openACPSession(sessionID: String, cwd: String) async throws -> ChatSessionIncarnation {
        let descriptor = ChatSlotDescriptor(
            identity: .acpSession(sessionID),
            workingDirectory: URL(fileURLWithPath: cwd),
            presenter: ACPSilentPresenter(
                presentDelegatedToolEvent: { [weak self] event in
                    await self?.presentDelegatedToolEvent(event, sessionID: sessionID)
                },
                presentSessionUpdate: { [weak self] update in
                    await self?.writeSessionPresentation([update], sessionID: sessionID)
                }
            ),
            interaction: .host(ACPConsentHost(
                writer: writer,
                presentation: permissionPresentation()
            )),
            authorizer: permissionBroker.consentAuthorizer,
            channelHooks: slotChannelHooks,
            retainsTranscript: false,
            retainsFileArtifactHistory: false,
            defaultOrigin: .acp,
            publishesState: false
        )
        do {
            let slotID = try await host.openSlot(descriptor)
            do {
                return try await host.newSession(in: slotID, sessionID: sessionID)
            } catch {
                await host.closeSlot(slotID, runtimeSession: .keep)
                throw error
            }
        } catch ChatSessionHostError.shutDown {
            throw ACPShutdownFenceError()
        }
    }

    /// Closes the host slot of an incarnation that never became live, or is
    /// no longer: its runner session is the caller's (the creation path
    /// releases what it created, the close path closes it).
    func closeACPSlot(of incarnation: ChatSessionIncarnation) async {
        await host.closeSlot(incarnation.slotID, runtimeSession: .keep)
    }

    /// Maps a host refusal to the ACP answer the bridge always gave: a session
    /// that is busy, unknown, or gone, or a transport that is closing.
    func acpError(
        for error: ChatSessionHostError,
        busyMessage: String
    ) -> Error {
        switch error {
        case .sessionBusy:
            return ACPError.invalidParams(busyMessage)
        case .shutDown:
            return ACPShutdownFenceError()
        case .unknownSlot, .noSession, .savedSessionNotFound, .statePublishingRequired:
            return ACPError.invalidParams("Unknown or missing sessionId.")
        }
    }

    /// Registers a running `session/prompt` handler for one session id and
    /// returns its token.
    ///
    /// The registry is per session id rather than per incarnation on purpose:
    /// the drain must not miss a handler because the incarnation was already
    /// replaced underneath it. Tokens are removed by `defer`, so the set
    /// empties even when the handler throws or is fenced by a shutdown.
    func enterPromptHandler(sessionID: String) -> UUID {
        let token = UUID()
        promptHandlersInFlight[sessionID, default: []].insert(token)
        return token
    }

    /// Removes a registered handler and wakes every close whose awaited set no
    /// longer contains any live handler.
    func leavePromptHandler(sessionID: String, token: UUID) {
        guard var tokens = promptHandlersInFlight[sessionID] else {
            return
        }
        tokens.remove(token)
        if tokens.isEmpty {
            promptHandlersInFlight.removeValue(forKey: sessionID)
        } else {
            promptHandlersInFlight[sessionID] = tokens
        }
        let liveTokens = promptHandlersInFlight[sessionID] ?? []
        var remainingWaiters: [(tokens: Set<UUID>, continuation: CheckedContinuation<Void, Never>)] = []
        for waiter in promptHandlerDrainWaiters.removeValue(forKey: sessionID) ?? [] {
            if waiter.tokens.intersection(liveTokens).isEmpty {
                waiter.continuation.resume()
            } else {
                remainingWaiters.append(waiter)
            }
        }
        if !remainingWaiters.isEmpty {
            promptHandlerDrainWaiters[sessionID] = remainingWaiters
        }
    }

    /// Waits until precisely `tokens`, captured by the closing incarnation,
    /// have all finished.
    ///
    /// The close calls this *after* cancelling the backend turn: with the
    /// cancellation already delivered the handler is guaranteed to unwind (its
    /// awaits either finish or throw `CancellationError`), so this await
    /// terminates. Awaiting from the actor is safe: the handler's unwind does
    /// enter the actor, but a reentrant call never blocks on another actor —
    /// `sendResultIfRequest` hops to the writer, `flushPromptUpdates` awaits
    /// the writer, and `refreshSessionStateIfAvailable` hops to the runner —
    /// none of which waits back on the bridge while the close is suspended.
    /// Supplying the snapshot explicitly is important: `session/close` has
    /// suspending teardown work after it removes the session. A replacement
    /// session with the same id may start a prompt during that work, but it is a
    /// new incarnation and must not become part of the older close's drain.
    func waitForPromptHandlersToDrain(sessionID: String, tokens: Set<UUID>) async {
        guard !tokens.isEmpty else {
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            // A captured handler may have completed while the close performed
            // its teardown awaits. In that case it cannot wake a newly-added
            // waiter, so complete the drain immediately rather than parking it.
            guard !tokens.intersection(promptHandlersInFlight[sessionID] ?? []).isEmpty else {
                continuation.resume()
                return
            }
            promptHandlerDrainWaiters[sessionID, default: []].append(
                (tokens: tokens, continuation: continuation)
            )
        }
    }

    /// Delivery ownership outlives admission during close/cancel so accepted
    /// buffered content drains, but never crosses into a replacement prompt.
    func canDeliverPresentation(sessionID: String, epoch: UInt64, promptID: UUID) async -> Bool {
        guard !didShutDown else { return false }
        guard let session = sessions[sessionID] else { return true }
        guard session.epoch == epoch else { return false }
        // The reservation is the host's: ask it in one step with its own
        // liveness check, then apply the bridge's own rules again after the hop.
        let reservationAllows = await host.withLiveIncarnation(session.slotID, epoch: epoch) { incarnation in
            incarnation.activePromptID == nil || incarnation.activePromptID == promptID
        } ?? false
        guard !didShutDown else { return false }
        guard let current = sessions[sessionID] else { return true }
        return current.epoch == epoch && reservationAllows
    }

    /// Returns the session only when it is still the same incarnation, so a
    /// caller that suspended cannot resurrect a closed or replaced session.
    func liveSession(id sessionID: String, epoch: UInt64) -> SessionState? {
        guard !didShutDown,
              let session = sessions[sessionID],
              session.epoch == epoch else {
            return nil
        }
        return session
    }

    /// Writes the session back only when the epoch still matches.
    @discardableResult
    func updateLiveSession(
        id sessionID: String,
        epoch: UInt64,
        _ mutate: (inout SessionState) -> Void
    ) -> Bool {
        guard var session = liveSession(id: sessionID, epoch: epoch) else {
            return false
        }
        mutate(&session)
        sessions[sessionID] = session
        return true
    }

    /// Removes the session only when it is still the incarnation the caller
    /// created, so a rollback never deletes a newer session with the same id.
    /// The removal happens before any suspension; its host slot is then
    /// closed, with the Telegram channel the slot had, leaving the runner
    /// session to the caller.
    func discardSessionIfCurrent(id sessionID: String, epoch: UInt64) async {
        guard sessions[sessionID]?.epoch == epoch else {
            return
        }
        sessions[sessionID]?.tasklessObserver?.cancel()
        sessions[sessionID]?.taskGraphObserver?.cancel()
        guard let discarded = sessions.removeValue(forKey: sessionID) else {
            return
        }
        dropMCPComposition(sessionID: sessionID, epoch: epoch)
        await host.closeSlot(discarded.slotID, runtimeSession: .keep)
    }
}
