//
//  ChatSessionHost+ChannelSupport.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 02/11/26.
//

import Foundation

extension ChatSessionHost {
    // MARK: - Reducer on demand

    /// The reducer of `incarnation`, created for the handover when the slot
    /// publishes none: seeded with the controller's transcript, or with the
    /// runtime history when the controller keeps no transcript, and with the
    /// turn in progress (its prompt and the block streaming so far), then
    /// added to the controller as an observer, so it sees the rest of that
    /// turn.
    func ensureReducer(
        for incarnation: inout ChatSessionIncarnation,
        in slot: ChatSlot
    ) async -> ChatSessionStateReducer {
        if let reducer = incarnation.reducer {
            return reducer
        }
        let controller = incarnation.controller
        let reducer = makeReducer(for: slot, sessionID: incarnation.sessionID, epoch: incarnation.epoch)
        await reducer.presentSessionStateChanged(controller.sessionState)
        let transcript: [AgentRuntimeMessage]
        if controller.retainsTranscript {
            transcript = controller.transcript
        } else {
            transcript = await controller.runtime.snapshotSession(id: incarnation.sessionID)?.history ?? []
        }
        await reducer.presentRestoredLog(ChatTurnEntry.kinds(fromTranscript: transcript))
        if let turn = slot.slotPresenter.movedTurn {
            await reducer.turnWillStart(turn.request)
            await reducer.presentThought(turn.liveThought)
            await reducer.presentAssistantContent(turn.liveAssistantText)
        }
        controller.addObserver(reducer)
        incarnation.reducer = reducer
        if slot.incarnation?.epoch == incarnation.epoch {
            slot.incarnation?.reducer = reducer
        }
        reducer.summaryDidChange = shellSummaryObserver(for: slot)
        slot.reducerIsOnDemand = true
        return reducer
    }

    /// Detaches the reducer created for the handover, once the catch-up is
    /// read; a reducer the slot publishes stays.
    func detachOnDemandReducer(of slot: ChatSlot) {
        guard slot.reducerIsOnDemand, var incarnation = slot.incarnation else {
            slot.reducerIsOnDemand = false
            return
        }
        if let reducer = incarnation.reducer {
            incarnation.controller.removeObserver(reducer)
            reducer.summaryDidChange = nil
        }
        incarnation.reducer = nil
        slot.incarnation = incarnation
        slot.reducerIsOnDemand = false
    }

    /// What the primary channel catches up with when it takes `slot` back.
    func telegramCatchUp(of slot: ChatSlot) -> ChatTelegramCatchUp? {
        guard let incarnation = slot.incarnation, let reducer = incarnation.reducer else { return nil }
        let incarnationChanged = slot.telegramHandoverEpoch != incarnation.epoch
        return Self.telegramCatchUp(
            sessionID: incarnation.sessionID,
            reducer: reducer,
            lastSeenSequence: incarnationChanged ? nil : slot.telegramHandoverLastSeenSequence,
            incarnationChanged: incarnationChanged
        )
    }

    /// The catch-up of the log of `reducer`: the entries after
    /// `lastSeenSequence`, or the whole log when the channel saw none of it
    /// (`lastSeenSequence` is `nil`: the incarnation changed meanwhile).
    ///
    /// The rule of ``ChatTelegramCatchUp/omittedOlderEntries``: the log's
    /// bound dropped entries the channel did not see. After `lastSeenSequence`
    /// that is a first retained sequence past the next one; for the whole log
    /// it is a first retained sequence past the first one the log emitted
    /// (``ChatSessionStateReducer/logStartSequence``: 1 for the log of a new
    /// incarnation, the next sequence when the log started over in place).
    static func telegramCatchUp(
        sessionID: String,
        reducer: ChatSessionStateReducer,
        lastSeenSequence: Int?,
        incarnationChanged: Bool
    ) -> ChatTelegramCatchUp {
        let snapshot = reducer.snapshot
        let entries: [ChatTurnEntry]
        let omittedOlderEntries: Bool
        if let lastSeenSequence {
            entries = snapshot.log.filter { $0.sequence > lastSeenSequence }
            omittedOlderEntries = snapshot.firstRetainedSequence > lastSeenSequence + 1
        } else {
            entries = snapshot.log
            omittedOlderEntries = snapshot.firstRetainedSequence > reducer.logStartSequence
        }
        return ChatTelegramCatchUp(
            sessionID: sessionID,
            entries: entries,
            liveAssistantText: snapshot.turn.liveAssistantText,
            incarnationChanged: incarnationChanged,
            omittedOlderEntries: omittedOlderEntries
        )
    }

    // MARK: - Channel construction

    /// The Telegram channel of `slot`, on the router and dispatcher this host
    /// shares among its slots, with a control service of its own, over the
    /// slot's runner.
    func makeTelegramChannel(
        for slot: ChatSlot,
        primaryChannelDescription: String
    ) -> TelegramChannel {
        TelegramChannel(
            host: self,
            slotID: slot.id,
            sessionRunner: slot.runner,
            router: telegramRouter(),
            controlService: TerminalTelegramControlService(
                transportFactory: { NIOTelegramHTTPTransport() },
                dispatcher: telegramDispatcher()
            ),
            primaryChannelDescription: primaryChannelDescription
        )
    }

    // MARK: - Consent routing

    /// Routes the consent requests `authorizer` receives to the slot that
    /// runs the request's session (see
    /// ``ChatToolConsentAuthorizer/setConsentHostResolver(_:)``).
    func installConsentHostResolver(on authorizer: ChatToolConsentAuthorizer) {
        let routes = consentHostRoutes
        authorizer.setConsentHostResolver { request in
            guard let sessionID = request.delegatedIdentity?.rootSessionID ?? request.sessionID else {
                return nil
            }
            return routes.host(for: sessionID)
        }
    }

    /// Records that the session `slot` runs now asks its consent on the
    /// slot's host.
    func registerConsentHost(of slot: ChatSlot) {
        guard let sessionID = slot.incarnation?.sessionID else { return }
        consentHostRoutes.set(slot.slotInteractionHost, for: sessionID)
    }

    /// Forgets the routing of `sessionID`, unless another slot runs it now.
    func unregisterConsentHost(of slot: ChatSlot, sessionID: String) {
        consentHostRoutes.remove(slot.slotInteractionHost, for: sessionID)
    }
}
