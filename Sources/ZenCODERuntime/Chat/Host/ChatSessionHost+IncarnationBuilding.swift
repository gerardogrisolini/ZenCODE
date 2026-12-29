//
//  ChatSessionHost+IncarnationBuilding.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 01/11/26.
//

import Foundation

extension ChatSessionHost {
    // MARK: - Incarnations

    func makeSessionEpoch() -> UInt64 {
        let epoch = nextSessionEpochValue
        nextSessionEpochValue &+= 1
        return epoch
    }

    /// The slot whose session may be replaced now.
    func replaceableSlot(_ slotID: ChatSlotID) throws(ChatSessionHostError) -> ChatSlot {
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
    func makeIncarnation(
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
        case let .host(channelHost) where slot.mirrorsRequests:
            // `openSlot` refused this descriptor without a reducer.
            let mirror = ChatPendingRequestHost(
                reducer: reducer!,
                capabilities: channelHost.capabilities,
                gatesWorkspaceAccess: true,
                openExternal: { try await channelHost.openExternal($0) }
            )
            mirror.channelHost = channelHost
            pendingRequestHost = mirror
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
    func endIncarnation(of slot: ChatSlot) -> ChatSessionIncarnation? {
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
        servePromptWaiters(in: slot.id)
        return incarnation
    }

    /// Applies `disposition` to the runner session of an ended incarnation,
    /// on the incarnation's runner, unless another slot on that runner still
    /// runs a session with the same id, which then owns the runner session.
    /// The incarnation's own slot does not count: a
    /// new or loaded session with the same id in that slot (`/sessions
    /// restore`, the reload of the active saved session) replaces the runner
    /// session as the in-place operations do.
    func disposeRuntimeSession(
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
}
