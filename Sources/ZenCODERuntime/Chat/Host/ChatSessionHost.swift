//
//  ChatSessionHost.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 01/11/26.
//

import Foundation

/// The container of the chat sessions of one process: the slots a channel
/// opens (``ChatSlotDescriptor``), the session each slot runs now
/// (``ChatSessionIncarnation``), and what every session shares: the
/// ``AgentCoreSessionRunner``, the Telegram route authority and poller, the
/// sleep assertion held while a session exists, and the epoch counter.
///
/// A slot runs one incarnation at a time. A new or loaded session is a new
/// incarnation with a new controller and reducer, built from the slot's
/// bindings and the defaults a launch in the slot's folder starts from
/// (``ChatSessionController/initialSelection(for:workingDirectory:)``):
/// selection, plan, workflow, and transcript
/// never carry over, and the previous incarnation is fenced, its pending
/// requests refused, before the new one exists. A hosted controller's own
/// session replacements (`/sessions new`, a saved-session load) come back
/// here as new incarnations (see ``ChatSessionHostBinding``). One prompt runs
/// per incarnation: ``reservePrompt(in:)`` checks and reserves in one step, and
/// every check followed by a write is one call of the host
/// (``withReservedIncarnation(_:_:)``, ``withLiveIncarnation(_:epoch:_:)``), so
/// a channel in another isolation domain never splits them across a
/// suspension.
///
/// The task graphs stay with the runner's orchestrator; the host owns only
/// the incarnations. It is isolated to ``ChatSessionActor``, the isolation of
/// the controllers and reducers it creates, so it reaches them without
/// hopping.
@ChatSessionActor
public final class ChatSessionHost {
    /// What happens to the runner's session when its incarnation ends.
    public enum RuntimeSessionDisposition: Sendable {
        /// Close it, keeping its persisted task graph: a channel's close.
        case close
        /// Discard it, with its persisted task graph: a new or loaded session
        /// replacing it.
        case discard
        /// Leave it to the caller.
        case keep
    }

    /// The runtime every session runs on, except those of the slots that run
    /// on a dedicated runner (``ChatSlotDescriptor/usesDedicatedRunner``, see
    /// ``runner(in:)``).
    public nonisolated let runner: AgentCoreSessionRunner
    /// The launch facts every controller reads.
    public nonisolated let environment: ChatSessionEnvironment
    nonisolated let sleepAssertionReason: String
    /// `true` once ``shutdown()`` ran: every later operation fails or is a
    /// no-op, and late work finds no live incarnation.
    public private(set) var isShutDown = false
    private(set) var slots: [ChatSlotID: ChatSlot] = [:]
    /// Saved IDs claimed before a load's first suspension.
    private var savedSessionLoadSlots: [String: ChatSlotID] = [:]
    private var nextSessionEpochValue: UInt64 = 1
    private var sleepAssertion: ZenSleepAssertion?
    /// The Telegram route authority shared by the Telegram channels of every
    /// slot, created on first use (see `ChatSessionHost+Telegram.swift`).
    var telegramRouterStorage: TerminalTelegramSessionRouter?
    /// The Bot API poller shared by them, created with the router.
    var telegramDispatcherStorage: TerminalTelegramBotDispatcher?
    /// The transport of the control service of every Telegram channel this
    /// host creates; `nil` uses the production transport. A test installs a
    /// fake transport here before the first `/telegram on`.
    package var telegramTransportFactory: (@Sendable () -> any TelegramHTTPTransport)?
    /// The slot host that answers the consent requests of each session this
    /// host runs, read by the consent authorizers of the slots (see
    /// ``ChatToolConsentAuthorizer/setConsentHostResolver(_:)``).
    nonisolated let consentHostRoutes = ChatConsentHostRoutes()
    /// The slots a channel retired before it closes them, and the shutdown
    /// a channel announced before it shuts the host down: read by every new
    /// reservation, written without suspending from any isolation domain
    /// (see ``retireIncarnation(in:controller:)`` and ``beginShutdown()``).
    nonisolated let retirement = ChatSlotRetirement()
    /// What a shell shows about every session of the host, as of now; see
    /// ``shellSnapshots()`` and `ChatSessionHost+Shell.swift`.
    public internal(set) var shellSnapshot = ChatShellSnapshot()
    /// The streams of ``shellSnapshots()`` still open, by token.
    var shellStreams: [UUID: AsyncStream<ChatShellSnapshot>.Continuation] = [:]
    /// `true` while a shell observes the host: from the first
    /// ``shellSnapshots()`` or ``refreshShellSnapshot()`` until the last open
    /// stream ends. Meanwhile the shell reads the saved sessions and the
    /// Telegram state, which nobody reads otherwise.
    var isShellObserved = false
    /// The latest read of each workspace's saved sessions, so that an older
    /// read finishing later is dropped.
    var shellSavedSessionsReads: [URL: UInt64] = [:]
    /// The latest read of the Telegram settings and of the poller.
    var shellTelegramRead: UInt64 = 0
    /// The counter of the reads above.
    var nextShellReadValue: UInt64 = 1
    /// Reads the saved sessions of a workspace for the shell; `nil` reads the
    /// session store. A test installs a reader here to order the reads.
    var shellSavedSessionsReader: (@Sendable (URL) async -> [ChatSavedSessionSummary]?)?
    /// `true` once the host's router of the delegated tool events is the
    /// handler of the host's runner (see `ChatSessionHost+SubAgentToolEvents.swift`).
    var isRoutingSubAgentToolEvents = false
    /// The dedicated runners not shut down yet, by the slot that owns each
    /// (``ChatSlotDescriptor/usesDedicatedRunner``): the slot's close or the
    /// host's shutdown takes one out and shuts it down, whichever comes first.
    var dedicatedRunners: [ChatSlotID: AgentCoreSessionRunner] = [:]
    /// The owners of the dedicated runners whose handler of the delegated
    /// tool events is the host's router.
    var subAgentToolEventRoutingSlots: Set<ChatSlotID> = []

    /// A host over `runner`, which it shuts down with itself.
    ///
    /// - Parameters:
    ///   - environment: The launch facts of every controller.
    ///   - sleepAssertionReason: The reason of the assertion that keeps the
    ///     machine awake while a slot runs a session.
    public nonisolated init(
        runner: AgentCoreSessionRunner,
        environment: ChatSessionEnvironment,
        sleepAssertionReason: String = "ZenCODE chat session active"
    ) {
        self.runner = runner
        self.environment = environment
        self.sleepAssertionReason = sleepAssertionReason
    }

    /// A host released without ``shutdown()`` ends the
    /// streams of its shell snapshots, which would otherwise never end.
    deinit {
        for continuation in shellStreams.values {
            continuation.finish()
        }
    }

    // MARK: - Slots

    /// Opens a slot without a session. Throws `.shutDown` after
    /// ``shutdown()`` and `.statePublishingRequired` when the descriptor asks
    /// with pending requests but publishes no state. The descriptor's
    /// authorizer asks its consent, from now on, on the slot that runs the
    /// request's session (see ``ChatSlotInteractionHost``). A descriptor that
    /// asks for a dedicated runner (``ChatSlotDescriptor/usesDedicatedRunner``)
    /// gets it here, created in the same step.
    public func openSlot(_ descriptor: ChatSlotDescriptor) throws(ChatSessionHostError) -> ChatSlotID {
        guard !isShutDown else { throw .shutDown }
        if case .pendingRequests = descriptor.interaction, !descriptor.publishesState {
            throw .statePublishingRequired
        }
        let id = ChatSlotID()
        let slotRunner: AgentCoreSessionRunner
        if descriptor.usesDedicatedRunner {
            slotRunner = runner.makeSiblingRunner()
            dedicatedRunners[id] = slotRunner
        } else {
            slotRunner = runner
        }
        let slot = ChatSlot(id: id, descriptor: descriptor, runner: slotRunner)
        slots[id] = slot
        installConsentHostResolver(on: descriptor.authorizer)
        shellSlotDidOpen(slot)
        return id
    }

    /// The runner the sessions of `slotID` run on: the slot's dedicated
    /// runner when it asked for one (``ChatSlotDescriptor/usesDedicatedRunner``),
    /// the host's ``runner`` otherwise; `nil` for a slot that is not open.
    public func runner(in slotID: ChatSlotID) -> AgentCoreSessionRunner? {
        slots[slotID]?.runner
    }

    /// Opens a slot and starts its first session, with the id `sessionID`, in
    /// one step without suspending: for a channel that must run a session
    /// from the moment it exists (the terminal, whose session is read before
    /// it runs). Same failures as ``openSlot(_:)``, and nothing is open after
    /// one. As with ``newSession(in:sessionID:)``, the runner session is not
    /// created here.
    public func openSlot(
        _ descriptor: ChatSlotDescriptor,
        sessionID: String
    ) throws(ChatSessionHostError) -> ChatSessionIncarnation {
        let slotID = try openSlot(descriptor)
        guard let slot = slots[slotID] else { throw .unknownSlot }
        let incarnation = makeIncarnation(in: slot, sessionID: sessionID)
        slot.setIncarnation(incarnation)
        registerConsentHost(of: slot)
        updateSleepAssertion()
        return incarnation
    }

    /// Closes the slot: ends its session like ``closeSession(in:runtimeSession:)``
    /// and forgets the slot, so its id is unknown from now on; then shuts its
    /// Telegram channel down and, when the slot runs on a dedicated runner,
    /// that runner too, keeping the external tools the host's runner shares
    /// with it. Nothing happens for an unknown slot.
    public func closeSlot(
        _ slotID: ChatSlotID,
        runtimeSession: RuntimeSessionDisposition = .close
    ) async {
        guard let slot = slots.removeValue(forKey: slotID) else { return }
        retirement.forget(slotID)
        let previous = endIncarnation(of: slot)
        slot.endObservation()
        updateSleepAssertion()
        shellSlotDidClose(slot)
        if let previous {
            await disposeRuntimeSession(of: previous, runtimeSession)
        }
        await slot.telegramChannel?.shutdown()
        await shutDownDedicatedRunner(ownedBy: slotID)
        scheduleShellTelegramRead()
    }

    // MARK: - Sessions

    /// Ends the session the slot runs, if any, and starts a new one with the
    /// id `sessionID`: a controller with the slot's bindings, starting from
    /// the defaults a launch in the slot's folder starts from (the default
    /// agent of that folder's project unless the launch requested one, see
    /// ``ChatSessionEnvironment/startingAgent(forWorkingDirectory:)``), and
    /// its reducer when the slot publishes state. A slot that
    /// keeps the selection (``ChatSlotDescriptor/keepsSelectionOnNewSession``)
    /// starts the controller and its reducer from the selection of the
    /// session it replaces instead, when there is one. The runner
    /// session of the previous incarnation is discarded, as `/sessions new`
    /// does; its runner session for `sessionID` is not created here: the
    /// channel composes and creates it as it needs.
    ///
    /// Throws `.sessionBusy` while the current session has a prompt or a
    /// reconfiguration reserved: cancel it first.
    @discardableResult
    public func newSession(
        in slotID: ChatSlotID,
        sessionID: String
    ) async throws(ChatSessionHostError) -> ChatSessionIncarnation {
        let slot = try replaceableSlot(slotID)
        let (previous, incarnation) = holdingShellFacts(of: slot) {
            // Read before the controller is fenced.
            let keptSelection = slot.keepsSelectionOnNewSession
                ? slot.incarnation?.controller.selection
                : nil
            let previous = endIncarnation(of: slot)
            let incarnation = makeIncarnation(in: slot, sessionID: sessionID, selection: keptSelection)
            slot.setIncarnation(incarnation)
            return (previous, incarnation)
        }
        registerConsentHost(of: slot)
        updateSleepAssertion()
        if let previous {
            await disposeRuntimeSession(of: previous, .discard)
        }
        return incarnation
    }

    /// Ends the session the slot runs, if any, and loads the saved session
    /// `name` of the slot's project into a new incarnation.
    ///
    /// The sequence is the one of
    /// ``ChatSessionController/loadSavedSession(_:checkpointEntryID:)``, split
    /// across the two controllers: the channel's first step
    /// (``ChatIncarnationChange/savedSessionWillLoad``) and the end of the
    /// planning discussion run on the controller being replaced, before the
    /// switch, where the in-place load runs them before it discards the
    /// session; the saved session is then installed into the new controller,
    /// with the remaining hooks and notices in their order.
    ///
    /// What the slot runs afterwards: when the saved session does not exist,
    /// the current session is busy, or another slot already owns the saved
    /// session's ID, the slot keeps its incarnation; once the new incarnation
    /// exists, the slot runs it even when the load then fails, as the controller
    /// stays on the session it already switched to.
    @discardableResult
    public func loadSavedSession(
        in slotID: ChatSlotID,
        name: String,
        checkpointEntryID: String? = nil
    ) async throws -> ChatSessionOperationOutcome {
        let slot = try replaceableSlot(slotID)
        let savedSessions = try TerminalSessionStore.savedSessions(for: slot.workingDirectory)
        guard let savedSession = savedSessions.first(where: { $0.name == name }) else {
            throw ChatSessionHostError.savedSessionNotFound(name)
        }
        return try await loadSavedSession(in: slotID, savedSession, checkpointEntryID: checkpointEntryID)
    }

    /// ``loadSavedSession(in:name:checkpointEntryID:)`` with the saved session
    /// itself. `controller`, when given, is the hosted controller delegating
    /// its own load: `.noSession` when the slot no longer runs it, as a
    /// replaced controller replaces nothing.
    func loadSavedSession(
        in slotID: ChatSlotID,
        _ savedSession: TerminalSavedSession,
        checkpointEntryID: String?,
        requestedBy controller: ChatSessionController? = nil
    ) async throws -> ChatSessionOperationOutcome {
        var slot = try replaceableSlot(slotID)
        if let controller, slot.incarnation?.controller !== controller {
            throw ChatSessionHostError.noSession
        }
        let sessionID = savedSession.sessionID
        guard !isSessionRunning(sessionID, outside: slotID) else {
            throw SavedSessionOpenInAnotherSlot()
        }
        if let loadingSlotID = savedSessionLoadSlots[sessionID] {
            if loadingSlotID == slotID { throw ChatSessionHostError.sessionBusy }
            throw SavedSessionOpenInAnotherSlot()
        }
        // A competing load must not run the preparation hooks, which can
        // abandon the current planning discussion before the switch.
        savedSessionLoadSlots[sessionID] = slotID
        defer { savedSessionLoadSlots.removeValue(forKey: sessionID) }
        if let current = slot.incarnation {
            await current.controller.prepareForSavedSessionLoad()
            // Reserved or replaced while the channel's step ran: the switch is
            // refused, and only that step happened.
            slot = try replaceableSlot(slotID)
            guard slot.incarnation?.epoch == current.epoch else {
                throw ChatSessionHostError.noSession
            }
        }
        // Other host channels can assign an ID without loading a saved session.
        guard !isSessionRunning(sessionID, outside: slotID) else {
            throw SavedSessionOpenInAnotherSlot()
        }
        let (previous, incarnation) = holdingShellFacts(of: slot) {
            let previous = endIncarnation(of: slot)
            let incarnation = makeIncarnation(in: slot, sessionID: sessionID)
            slot.setIncarnation(incarnation)
            return (previous, incarnation)
        }
        registerConsentHost(of: slot)
        updateSleepAssertion()
        if let previous {
            await disposeRuntimeSession(of: previous, .discard)
        }
        return try await incarnation.controller.installSavedSession(
            savedSession,
            checkpointEntryID: checkpointEntryID
        )
    }

    /// The next incarnation of `slotID` for the hosted `controller` that
    /// delegates its `/sessions new`: ``newSession(in:sessionID:)``, refused
    /// with `.noSession` when the slot no longer runs `controller`, as a
    /// replaced controller replaces nothing.
    func replaceIncarnation(
        of controller: ChatSessionController,
        in slotID: ChatSlotID,
        sessionID: String
    ) async throws(ChatSessionHostError) -> ChatSessionIncarnation {
        guard !isShutDown else { throw .shutDown }
        guard let slot = slots[slotID] else { throw .unknownSlot }
        guard slot.incarnation?.controller === controller else { throw .noSession }
        return try await newSession(in: slotID, sessionID: sessionID)
    }

    /// The id of a new session of `slotID`, which a hosted controller's
    /// `/sessions new` starts: the slot's prefix, a dash, and a new lowercased
    /// UUID (``ChatSlotDescriptor/sessionIDPrefix``); `nil` for an unknown
    /// slot.
    func mintSessionID(in slotID: ChatSlotID) -> String? {
        guard let slot = slots[slotID] else { return nil }
        return ChatSessionController.mintedSessionID(prefix: slot.sessionIDPrefix)
    }

    /// Gives the session `slotID` runs now the id `sessionID`, in place: the
    /// controller, its epoch, selection, plan, and transcript stay, the
    /// controller and the incarnation take the id, the observers are told
    /// with the same epoch, and the reducer, when the slot publishes state,
    /// starts its log over under the new id (``ChatSessionStateReducer/sessionDidChange(sessionID:)``,
    /// which keeps the epoch). Nothing happens for the id the session has.
    ///
    /// For a channel that continues persisted work under the id it was
    /// persisted with before the runtime session exists: the runner is not
    /// told, so a session it already created keeps its id there, and from
    /// then on a new session is the way. Startup task-graph recovery does not
    /// need it: it moves the graph into the session instead
    /// (``ChatSessionController/offerResumableTaskGraphs(choiceHost:)``).
    /// Throws `.sessionBusy` while a prompt or a
    /// reconfiguration is reserved, and `.noSession`, `.unknownSlot`, and
    /// `.shutDown` as ``reservePrompt(in:)`` does.
    public func adoptSessionID(
        _ sessionID: String,
        in slotID: ChatSlotID
    ) throws(ChatSessionHostError) {
        guard !isShutDown else { throw .shutDown }
        guard let slot = slots[slotID] else { throw .unknownSlot }
        guard var incarnation = slot.incarnation else { throw .noSession }
        guard incarnation.activePromptID == nil, incarnation.operationState == .idle else {
            throw .sessionBusy
        }
        guard incarnation.sessionID != sessionID else { return }
        unregisterConsentHost(of: slot, sessionID: incarnation.sessionID)
        incarnation.controller.sessionID = sessionID
        slot.slotPresenter.discardLiveVoiceTurn()
        incarnation.sessionID = sessionID
        slot.setIncarnation(incarnation)
        registerConsentHost(of: slot)
        incarnation.reducer?.resetForSession(sessionID)
    }

    /// Ends the session the slot runs: fences its controller, drops its
    /// reservation, refuses its pending requests, detaches its reducer, and
    /// leaves the slot without session; then disposes of the runner session
    /// as `runtimeSession` says, unless another slot still runs a session
    /// with the same id. Nothing happens for an unknown slot or a slot
    /// without session.
    public func closeSession(
        in slotID: ChatSlotID,
        runtimeSession: RuntimeSessionDisposition = .close
    ) async {
        guard let slot = slots[slotID] else { return }
        let previous = holdingShellFacts(of: slot) {
            let previous = endIncarnation(of: slot)
            if previous != nil {
                slot.setIncarnation(nil)
            }
            return previous
        }
        guard let previous else { return }
        updateSleepAssertion()
        await disposeRuntimeSession(of: previous, runtimeSession)
    }

    /// Ends every session and slot, before the first suspension, so that no
    /// late work finds a live incarnation, shuts the Telegram channels down,
    /// then the dedicated runners, keeping the external tools, and last the
    /// host's runner: all of it. A second call is a no-op.
    public func shutdown() async {
        guard !isShutDown else { return }
        isShutDown = true
        let closingSlots = slots.values
        slots.removeAll()
        for slot in closingSlots {
            _ = endIncarnation(of: slot)
            slot.endObservation()
        }
        updateSleepAssertion()
        endShellObservation()
        for slot in closingSlots {
            await slot.telegramChannel?.shutdown()
        }
        // Taken out before the first suspension: a slot closing meanwhile
        // finds its runner gone and leaves it to this shutdown.
        let closingRunners = dedicatedRunners.values
        dedicatedRunners.removeAll()
        subAgentToolEventRoutingSlots.removeAll()
        for dedicatedRunner in closingRunners {
            await dedicatedRunner.shutdown(keepingExternalTools: true)
        }
        await runner.shutdown()
    }

    /// Shuts down the dedicated runner `slotID` owns, keeping the external
    /// tools, once no open slot runs on it; nothing happens when the slot
    /// owns none or the host's shutdown took it already.
    private func shutDownDedicatedRunner(ownedBy slotID: ChatSlotID) async {
        guard let dedicatedRunner = dedicatedRunners[slotID],
              !slots.values.contains(where: { $0.runner === dedicatedRunner }) else { return }
        dedicatedRunners.removeValue(forKey: slotID)
        subAgentToolEventRoutingSlots.remove(slotID)
        await dedicatedRunner.shutdown(keepingExternalTools: true)
    }

    // MARK: - Incarnations

    func makeSessionEpoch() -> UInt64 {
        let epoch = nextSessionEpochValue
        nextSessionEpochValue &+= 1
        return epoch
    }

    /// The slot whose session may be replaced now.
    private func replaceableSlot(_ slotID: ChatSlotID) throws(ChatSessionHostError) -> ChatSlot {
        guard !isShutDown, !retirement.isShuttingDown else { throw .shutDown }
        guard let slot = slots[slotID] else { throw .unknownSlot }
        guard !retirement.isRetired(slotID) else { throw .noSession }
        if let current = slot.incarnation,
           current.activePromptID != nil || current.operationState != .idle {
            throw .sessionBusy
        }
        return slot
    }

    /// A new incarnation of `slot` for the session `sessionID`: its epoch,
    /// its reducer and pending-request host when the slot publishes state
    /// (and its reducer on demand while Telegram drives the slot, see
    /// ``activateTelegram(in:)``), and its controller with the slot's
    /// bindings, presenting through the slot's presenter and asking through
    /// the slot's host, the reducer observing it before anything can be
    /// presented, bound to this host so that its own session replacements
    /// come back here. The controller starts from `selection`, or without
    /// one from the selection a launch in the slot's folder starts from
    /// (``ChatSessionController/initialSelection(for:workingDirectory:)``),
    /// read once for the reducer and the controller, and runs on the slot's
    /// runner.
    private func makeIncarnation(
        in slot: ChatSlot,
        sessionID: String,
        selection: ChatSessionSelection? = nil
    ) -> ChatSessionIncarnation {
        let epoch = makeSessionEpoch()
        let startingSelection = selection ?? ChatSessionController.initialSelection(
            for: environment,
            workingDirectory: slot.workingDirectory
        )
        // The reducer is seeded with the selection the controller starts
        // from, as it is created first.
        let reducerIsOnDemand = !slot.publishesState && slot.activeChannel == .telegram
        let reducer: ChatSessionStateReducer? = slot.publishesState || reducerIsOnDemand
            ? makeReducer(for: slot, sessionID: sessionID, epoch: epoch, selection: startingSelection)
            : nil
        slot.reducerIsOnDemand = reducerIsOnDemand
        let pendingRequestHost: ChatPendingRequestHost?
        switch slot.interaction {
        case .host:
            pendingRequestHost = nil
        case let .pendingRequests(capabilities, gatesWorkspaceAccess, openExternal):
            // `openSlot` refused this interaction without a reducer.
            pendingRequestHost = ChatPendingRequestHost(
                reducer: reducer!,
                capabilities: capabilities,
                gatesWorkspaceAccess: gatesWorkspaceAccess,
                openExternal: openExternal
            )
        }
        let controller = ChatSessionController(
            sessionID: sessionID,
            managementRuntime: slot.runner,
            environment: environment,
            workingDirectory: slot.workingDirectory,
            selection: startingSelection,
            presenter: slot.slotPresenter,
            host: slot.slotInteractionHost,
            authorizer: slot.authorizer,
            retainsTranscript: slot.retainsTranscript,
            retainsFileArtifactHistory: slot.retainsFileArtifactHistory
        )
        controller.channelHooks = slot.channelHooks
        if let commandRegistry = slot.commandRegistry {
            controller.commandRegistry = commandRegistry
        }
        if let reducer {
            controller.addObserver(reducer)
            reducer.summaryDidChange = shellSummaryObserver(for: slot)
        }
        controller.hostBinding = ChatSessionHostBinding(host: self, slotID: slot.id)
        return ChatSessionIncarnation(
            slotID: slot.id,
            sessionID: sessionID,
            epoch: epoch,
            controller: controller,
            reducer: reducer,
            pendingRequestHost: pendingRequestHost,
            runner: slot.runner
        )
    }

    /// A reducer for the incarnation `epoch` of `slot`, seeded with
    /// `selection`, or without one with the selection a new controller in
    /// the slot's folder starts from
    /// (``ChatSessionController/initialSelection(for:workingDirectory:)``).
    func makeReducer(
        for slot: ChatSlot,
        sessionID: String,
        epoch: UInt64,
        selection: ChatSessionSelection? = nil
    ) -> ChatSessionStateReducer {
        ChatSessionStateReducer(
            sessionID: sessionID,
            workingDirectory: slot.workingDirectory,
            defaultOrigin: slot.defaultOrigin,
            state: ChatSessionState(
                selection: selection ?? ChatSessionController.initialSelection(
                    for: environment,
                    workingDirectory: slot.workingDirectory
                )
            ),
            epoch: epoch,
            maximumLogBytes: ChatSessionController.maximumTranscriptBytes,
            keepsEpochOnSessionChange: true
        )
    }

    /// Ends the incarnation of `slot` without suspending: the controller is
    /// fenced, so a turn still running cannot write session state back, the
    /// reservation is dropped, the pending requests are refused, and the
    /// reducer stops observing the controller and ends its streams after the
    /// last snapshot. Returns it for the runner disposal; the caller installs
    /// what follows it.
    private func endIncarnation(of slot: ChatSlot) -> ChatSessionIncarnation? {
        guard var incarnation = slot.incarnation else { return nil }
        incarnation.controller.invalidateRealtimeVoicePresentation()
        slot.slotPresenter.discardLiveVoiceTurn()
        incarnation.controller.cancelActiveTurn()
        incarnation.pendingRequestHost?.cancelPendingRequests()
        if let reducer = incarnation.reducer {
            incarnation.controller.removeObserver(reducer)
            reducer.summaryDidChange = nil
            reducer.finishSnapshots()
        }
        incarnation.activePromptID = nil
        incarnation.operationState = .idle
        slot.incarnation = nil
        slot.reducerIsOnDemand = false
        unregisterConsentHost(of: slot, sessionID: incarnation.sessionID)
        return incarnation
    }

    /// Applies `disposition` to the runner session of an ended incarnation,
    /// on the incarnation's runner, unless another slot on that runner still
    /// runs a session with the same id, which then owns the runner session.
    /// The incarnation's own slot does not count: a
    /// new or loaded session with the same id in that slot (`/sessions
    /// restore`, the reload of the active saved session) replaces the runner
    /// session as the in-place operations do.
    private func disposeRuntimeSession(
        of incarnation: ChatSessionIncarnation,
        _ disposition: RuntimeSessionDisposition
    ) async {
        guard !isShutDown,
              !isSessionRunning(
                  incarnation.sessionID,
                  outside: incarnation.slotID,
                  on: incarnation.runner
              ) else { return }
        switch disposition {
        case .close:
            await incarnation.runner.closeSession(id: incarnation.sessionID)
        case .discard:
            await incarnation.runner.resetSession(id: incarnation.sessionID)
        case .keep:
            return
        }
    }

    /// Whether a slot other than `excludedSlotID` runs a session with the id
    /// `sessionID` now; with `runner`, only a slot that runs on that runner.
    func isSessionRunning(
        _ sessionID: String,
        outside excludedSlotID: ChatSlotID,
        on runner: AgentCoreSessionRunner? = nil
    ) -> Bool {
        slots.values.contains { slot in
            slot.id != excludedSlotID
                && slot.incarnation?.sessionID == sessionID
                && (runner == nil || slot.runner === runner)
        }
    }

    /// The ids of the sessions the open slots run now, one per slot with a
    /// session. Startup recovery leaves their task graphs out of its offer
    /// (``ChatSessionController/offerResumableTaskGraphs(choiceHost:)``): a
    /// graph another window or channel of this process is running is not
    /// left over by an earlier session, and two slots must never adopt it.
    package func liveSessionIDs() -> Set<String> {
        Set(slots.values.compactMap { $0.incarnation?.sessionID })
    }

    // MARK: - Sleep assertion

    /// Keeps the machine awake while any slot runs a session.
    private func updateSleepAssertion() {
        let hasSession = slots.values.contains { $0.incarnation != nil }
        if hasSession {
            if sleepAssertion == nil {
                sleepAssertion = ZenSleepAssertion(reason: sleepAssertionReason)
            }
        } else {
            sleepAssertion?.invalidate()
            sleepAssertion = nil
        }
    }
}

private struct SavedSessionOpenInAnotherSlot: LocalizedError {
    var errorDescription: String? {
        "This session is already open elsewhere. Close it there before loading it here."
    }
}
