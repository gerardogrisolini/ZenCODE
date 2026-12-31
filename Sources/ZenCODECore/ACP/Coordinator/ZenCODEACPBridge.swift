//
//  ZenCODEACPBridge.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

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
        /// reconstruction (refresh, model change) keeps it. Never part of the
        /// system prompt, the allowlist, or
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
        /// The delegated tool calls with a row of their own
        /// (`acp:tool:<agent>:<call>`) the client was announced with a
        /// `tool_call`, by a delegated agent's tool event or by a permission
        /// request, and whether each still owes the client its final state
        /// (see `ACPDelegatedToolPresentation.swift`). The
        /// incarnation's, not a prompt's: a delegated agent keeps working, asks
        /// permissions, and completes its tools outside the prompt that was
        /// running.
        var delegatedToolCalls = ACPDelegatedToolCallLedger()
        /// The live shared-chat messages of the session's room already
        /// presented to the client, by id, with their send instant (see
        /// `ACPSharedChatPresentation.swift`). Presentation only: the room's
        /// mailboxes are never drained for it.
        var presentedSharedChatMessages: [UUID: Date] = [:]
        /// The messages an ACP v2 prompt is sending to the live chat, by id: the
        /// client shows them already. Recorded before the room has the message,
        /// which a reader can meet at once, and only until it has its place.
        var promptedSharedChatMessageIDs: Set<UUID> = []
        /// The delivery of the latest of those prompts: the next one waits for
        /// it, so the messages keep the order the prompts arrived in.
        var sharedChatMentionDelivery: Task<ACPSharedChatDelivery, Never>?
        /// The instant the incarnation started presenting the room: an older
        /// message (one a previous incarnation of the same session id may have
        /// seen) is never presented.
        var sharedChatPresentationStart = Date()
        /// The rows of the session's sub-agents, one per execution, and what
        /// they owe the client (see `ACPSubAgentRowPresentation.swift`). The
        /// incarnation's, like the observer and the writer below.
        var subAgentRows = ACPSubAgentRowPresentation()
        /// The child sessions that show those sub-agents to a client that reads
        /// them, and what they owe it (see `ZenCODEACPBridge+ChildSessions.swift`).
        /// The incarnation's; empty while the client is not told of any.
        var childSessions: ACPChildSessions
        /// The one way out of each child session, by its id.
        var childPipelines: [String: ACPPromptUpdatePipeline] = [:]
        /// Follows the sub-agent snapshots of the current backend, inside a
        /// prompt and outside one (see `ACPSubAgentObserver.swift`).
        var subAgentObserver: ACPSubAgentObserver?
        /// The latest write of ``subAgentRows`` and ``childSessions``: the next
        /// one waits for it.
        var subAgentWriter: Task<Void, Never>?
        /// The incarnation's observer of the session's task-graph events: it
        /// publishes the plan of a graph that changes while no prompt owns the
        /// presentation (see `ACPTaskGraphObserver.swift`).
        var taskGraphObserver: Task<Void, Never>?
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
        /// What the session is doing, as an ACP v2 client is told
        /// (`state_update`). The incarnation's: a same-epoch reconstruction
        /// keeps it. Nothing of it is written on a v1 connection.
        var activity = ACPSessionActivity()
        /// The latest write of ``activity``, or of something a state can name:
        /// the next one waits for it, so the client receives the states in the
        /// order they changed.
        var activityWriter: Task<Void, Never>?
        /// The background processes of the session an ACP v2 client is told of
        /// (see `ZenCODEACPBridge+SessionTerminals.swift`). The incarnation's.
        var terminals = ACPSessionTerminals()
        /// The user messages the session inserted for ACP v2 prompts, with the
        /// ids and the idempotency keys the client knows them by.
        var userMessages = ACPUserMessageLedger()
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
    /// The ACP version `initialize` selected for the connection.
    var protocolVersion = ACPProtocolVersion.v1
    /// Whether the client reads the work of the delegated agents in child
    /// sessions (``ACPChildSessions``): on ACP v2 always, and on v1 when it
    /// declared `clientCapabilities.subagents`. Any other v1 client is told of
    /// them in the rows of the session alone.
    var exposesChildSessions = false
    /// Whether the client sent a request other than `initialize`: from then on
    /// the connection neither selects nor leaves ACP v2.
    var didReceiveOtherRequest = false
    /// Latches on `auth/logout` (see `ensureConfigured()`).
    var didLogOut = false
    /// Explicit form elicitation support advertised by initialize.
    var clientSupportsFormElicitation = false
    /// Whether the client shows a live `notice`: on ACP v2 always, and on v1 when
    /// it declared `clientCapabilities.session.notices`.
    var clientReadsNotices = false
    /// Whether the client shows a `compaction_update`: on ACP v2 always, and on
    /// v1 when it declared `clientCapabilities.session.compaction`.
    var clientReadsCompactions = false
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
    /// suspension, when the session closes (on ACP v2, once the work the close
    /// cancelled has ended), so the bridge checks its own liveness
    /// synchronously (`liveSession`, `updateLiveSession`) and asks the host
    /// only what the host owns, the prompt reservation.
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
    var didShutDown = false
    /// Authentication method IDs advertised by the most recent `initialize`.
    /// `authenticate` must only acknowledge one of these methods; keeping the
    /// values here avoids accepting a method that was never offered to this
    /// client (or one offered to a different initialization request).
    var advertisedAuthenticationMethodIDs: Set<String> = []
    /// Tokens of lifecycle operations (`session/new`, `load`, `resume`,
    /// `set_model`, `set_config_option`) that are currently suspended. Cleared
    /// wholesale by `shutdown()`, which turns every later re-check into a
    /// `ACPShutdownFenceError` (see `lifecycleOperationFenceError()`).
    var lifecycleOperations: Set<UInt64> = []
    /// Session incarnation a lifecycle operation acts on, for the handlers that
    /// mutate an existing session. `session/close` invalidates exactly the
    /// operations bound to the incarnation it closes, and nothing else.
    var lifecycleOperationBindings: [UInt64: SessionBinding] = [:]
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
    var sessionRestores: [String: UInt64] = [:]
    /// `session/prompt` handlers currently running, by session id. This tracks
    /// the *ACP wrapper* — the task that flushes buffered updates, refreshes
    /// session state and writes the final `stopReason` reply. A
    /// `session/close` that cancelled the backend turn must also wait for this
    /// handler to finish, or its unwind can reach the wire after the close
    /// reply. On an ACP v2 connection it also tracks the other requests that
    /// write for an active session (a resume, a config option).
    var promptHandlersInFlight: [String: Set<UUID>] = [:]

    /// Returns the in-flight prompt tokens for the current session incarnation.
    /// Callers that will suspend during teardown use this snapshot to avoid
    /// draining handlers registered by a later session with the same ID.
    func promptHandlerTokensSnapshot(sessionID: String) -> Set<UUID> {
        promptHandlersInFlight[sessionID] ?? []
    }
    /// Closes currently draining a specific set of prompt handlers. The set is
    /// captured when the close starts, so a session re-created with the same
    /// id mid-drain cannot extend the close's wait with an unrelated prompt.
    var promptHandlerDrainWaiters: [String: [(tokens: Set<UUID>, continuation: CheckedContinuation<Void, Never>)]] = [:]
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
    /// The prompts of an ACP v2 connection whose message is not inserted yet.
    var promptQueue = ACPPromptQueue()
    /// The sessions of an ACP v2 connection that are ending, by session id.
    var sessionClosings: [String: ACPSessionClosing] = [:]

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
        let subAgentObservers = sessions.values.compactMap(\.subAgentObserver?.task)
        for observer in subAgentObservers { observer.cancel() }
        let subAgentWriters = sessions.values.compactMap(\.subAgentWriter)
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
        dropQueuedPrompts()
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
        for observer in subAgentObservers { await observer.value }
        for writer in subAgentWriters { await writer.value }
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

    /// Fence for the handlers that need a configured ZenCODE, and a connection
    /// that did not log out: `session/new`, `session/load`, `session/resume`,
    /// `session/prompt` and `_zencode/model/preload`.
    ///
    /// The shutdown fence is checked first, so a request that reaches a bridge
    /// that already shut down is still abandoned silently instead of being
    /// answered with `auth_required` on a closed transport. It must be the
    /// first statement of the handler, before any lifecycle operation is
    /// registered or session state is touched.
    func ensureConfigured() throws {
        try ensureNotShutDown()
        guard !setupRequired else {
            throw ACPError.authRequired(setupRequiredMessage)
        }
        guard !didLogOut else {
            throw ACPError.authRequired(Self.loggedOutMessage)
        }
    }

    /// What the client is told while ``setupRequired``: the reason, when ZenCODE
    /// is configured and only its secrets cannot be read.
    private var setupRequiredMessage: String {
        do {
            _ = try AgentSettingsManifestStore.loadRequired()
        } catch let error as AgentSettingsSecretsError {
            return "Authentication required: \(error.localizedDescription)"
        } catch {}
        return Self.setupRequiredMessage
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
}
