//
//  ZenWindowSteps.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The steps of a window that read and write the session host in one hop
//  on the chat actor, and what they run with and return.
//

import Foundation
import ToolCore
import ZenCODECore

// MARK: - Steps on the chat actor

/// What a turn runs with.
struct ZenTurnStart: Sendable {
    let prompt: String
    let purpose: ChatTurnPurpose
    /// The operator typed the prompt or asked for it by voice, or the session
    /// that guides this one sent it: it locks the response language and shows.
    /// A prompt a command built does neither.
    let typedByOperator: Bool
    /// The operator typed or said the prompt: it takes the attachments they
    /// staged.
    let takesAttachments: Bool
    /// The request by voice that the turn runs (``ChatTurnRequest/spokenRequest``).
    let spokenRequest: ChatSpokenRequest?
    /// The stop of the line that runs the turn.
    let stop: ZenLineStop
}

/// How a `/telegram on` ended, read in the step that ran it.
struct ZenTelegramActivation: Sendable {
    /// Telegram drove the slot before the activation.
    let wasDriving: Bool
    /// Telegram drives the slot after it.
    let isDriving: Bool
    /// The failure row of an activation that threw; `nil` otherwise.
    let failureText: String?
}

/// How a `/telegram off` ended, read in the step that ran it.
struct ZenTelegramDeactivation: Sendable {
    /// The slot had a Telegram channel: a `/telegram on` created it.
    let hadChannel: Bool
    /// Telegram drives the slot after it.
    let isDriving: Bool
    /// The prompt of the turn from Telegram still running, which the window
    /// adopts; `nil` when none runs.
    let adoptedPromptID: UUID?
}

/// The window's steps that read and write the host in one hop.
@ChatSessionActor
enum ZenWindowSteps {
    struct Anchor: Sendable {
        let epoch: UInt64
        let sequence: Int
    }

    static func bind(
        hooks: ZenWindowHooks,
        presenter: ZenWindowPresenter,
        to sessionHost: ChatSessionHost,
        slotID: ChatSlotID
    ) {
        hooks.sessionHost = sessionHost
        hooks.slotID = slotID
        presenter.sessionHost = sessionHost
        presenter.slotID = slotID
    }

    static func setHandlers(
        presenter: ZenWindowPresenter,
        hooks: ZenWindowHooks,
        fileMutation: @escaping @Sendable () -> Void,
        statusFacts: @escaping @Sendable () -> Void,
        savedSessionLoadStep: @escaping @Sendable (ZenSavedSessionLoadStep) -> Void,
        voiceHost: ZenWindowVoiceHost
    ) {
        presenter.voiceHost = voiceHost
        presenter.fileMutationHandler = fileMutation
        hooks.statusFactsHandler = statusFacts
        hooks.savedSessionLoadStepHandler = savedSessionLoadStep
        hooks.voiceModelHandler = { [weak voiceHost] in
            guard let voiceHost else { return }
            voiceHost.post(.followModel(host: voiceHost))
        }
    }

    /// The last log entry of the current reducer, for a local row.
    static func anchor(in sessionHost: ChatSessionHost, slotID: ChatSlotID) -> Anchor? {
        guard let snapshot = sessionHost.reducer(in: slotID)?.snapshot else { return nil }
        return Anchor(
            epoch: snapshot.epoch,
            sequence: ZenLocalTranscriptItem.anchorSequence(in: snapshot)
        )
    }

    /// The state of the session the slot runs now: a snapshot that already
    /// reached the window may be older.
    static func snapshot(in sessionHost: ChatSessionHost, slotID: ChatSlotID) -> ChatSessionSnapshot? {
        sessionHost.reducer(in: slotID)?.snapshot
    }

    /// Whether the model of the session the slot runs now can call the
    /// `sessions.*` tools; `nil` when it runs none.
    static func offersSessionTools(in sessionHost: ChatSessionHost, slotID: ChatSlotID) -> Bool? {
        sessionHost.incarnation(in: slotID)?.controller.offersSessionTools
    }

    /// Whether a turn that the operator did not ask for can start: no turn
    /// runs, and no question of the Goal or of the Planner waits for the
    /// operator's next line.
    static func admitsNoticeTurn(in sessionHost: ChatSessionHost, slotID: ChatSlotID) async -> Bool {
        guard let incarnation = sessionHost.incarnation(in: slotID),
              incarnation.reducer?.snapshot.turn.isGenerating != true else { return false }
        return await !incarnation.controller.awaitsReply()
    }

    /// Publishes the sub-agent overview of the incarnation `epoch` of
    /// `slotID` into its reducer alone, so the window's card follows the
    /// sub-agents; the channel that drives the slot is not asked, and
    /// publishes its own. `false` when the slot runs another session, or
    /// publishes no state.
    static func publishSubAgentOverview(
        in sessionHost: ChatSessionHost,
        slotID: ChatSlotID,
        epoch: UInt64
    ) async -> Bool {
        guard let incarnation = sessionHost.incarnation(in: slotID),
              incarnation.epoch == epoch,
              let reducer = incarnation.reducer else { return false }
        await incarnation.controller.publishSubAgentOverviewIfChanged(presenter: reducer)
        return true
    }

    /// Runs one turn of `controller` as one step: reserves the prompt, locks
    /// the response language for a prompt the operator typed, composes the
    /// configuration, then, only while the reservation still holds, the line
    /// is not stopped (``ZenTurnStart/stop``), and its task is not cancelled,
    /// takes the staged attachments (the operator's prompts only), marks a prompt a
    /// command built as hidden, and runs the turn, with no suspension between
    /// the check and `runTurn(_:)`; the reservation is released after it. A
    /// stop that lands before the check, even before the reservation, leaves
    /// the turn unstarted, never unfenced.
    static func runTurn(
        _ start: ZenTurnStart,
        controller: ChatSessionController,
        in sessionHost: ChatSessionHost,
        slotID: ChatSlotID,
        hooks: ZenWindowHooks,
        hiddenPrompts: ZenHiddenPromptMailbox
    ) async -> ZenTurnOutcome {
        let reservation: ChatPromptReservation
        do {
            reservation = try sessionHost.reservePrompt(in: slotID)
        } catch {
            return .refused(error)
        }
        // The command that built the turn ran on the controller the slot runs.
        guard sessionHost.withReservedIncarnation(reservation, { $0.controller === controller }) == true else {
            sessionHost.releasePrompt(reservation)
            return .refused(.noSession)
        }
        start.stop.turnDidReserve(reservation.promptID)
        if start.typedByOperator {
            hooks.lockResponseLanguageIfNeeded()
        }
        let configuration = await controller.turnSessionConfiguration(
            for: start.purpose,
            responseLanguageSection: hooks.responseLanguageSection()
        )
        // From here to `runTurn(_:)` nothing suspends.
        guard sessionHost.holdsPrompt(reservation), !start.stop.isRequested, !Task.isCancelled else {
            sessionHost.releasePrompt(reservation)
            return .cancelledBeforeStart
        }
        let attachments = start.takesAttachments ? controller.consumePendingAttachments() : []
        if !start.typedByOperator, let snapshot = sessionHost.reducer(in: slotID)?.snapshot {
            hiddenPrompts.post(ZenHiddenPromptMailbox.Mark(
                epoch: snapshot.epoch,
                afterSequence: ZenLocalTranscriptItem.anchorSequence(in: snapshot)
            ))
        }
        let outcome: ZenTurnOutcome
        do {
            _ = try await controller.runTurn(ChatTurnRequest(
                prompt: start.prompt,
                attachments: attachments,
                purpose: start.purpose,
                sessionConfiguration: configuration,
                includesActivePlanProgress: true,
                origin: .app,
                spokenRequest: start.spokenRequest
            ))
            outcome = .finished
        } catch {
            outcome = .failed(error)
        }
        sessionHost.releasePrompt(reservation)
        return outcome
    }

    /// Presents the closing notices of an operation on the current reducer.
    static func present(
        _ notices: [ChatSessionNotice],
        in sessionHost: ChatSessionHost,
        slotID: ChatSlotID
    ) async {
        guard !notices.isEmpty, let reducer = sessionHost.reducer(in: slotID) else { return }
        for notice in notices {
            await reducer.presentSessionNotice(notice)
        }
    }

    /// Cancels the prompt reserved on the slot, if one is; the id of the
    /// prompt it cancelled. Nothing is fenced when no prompt is reserved.
    static func cancelPrompt(in sessionHost: ChatSessionHost, slotID: ChatSlotID) -> UUID? {
        guard sessionHost.incarnation(in: slotID)?.activePromptID != nil else { return nil }
        return sessionHost.cancelPrompt(in: slotID)
    }

    /// The stop of a window while it runs no turn (a command waiting for an
    /// answer, a line about to start one): in one step, cancels the prompt
    /// reserved on the slot, if one is, and refuses the open requests of the
    /// session it runs now; then, when the cancelled prompt is a turn of the
    /// slot's Telegram channel, the channel stops it. `true` when it
    /// cancelled a prompt. While Telegram drives the slot it does nothing and
    /// returns `false`: a dormant window stops no turn the chat runs, as the
    /// terminal's Esc does not.
    static func stop(in sessionHost: ChatSessionHost, slotID: ChatSlotID) async -> Bool {
        guard sessionHost.activeChannel(in: slotID) == .primary else { return false }
        let cancelled = cancelPrompt(in: sessionHost, slotID: slotID)
        sessionHost.incarnation(in: slotID)?.pendingRequestHost?.cancelPendingRequests()
        guard let cancelled else { return false }
        await sessionHost.stopTelegramTurnIfReserved(cancelled, in: slotID)
        return true
    }

    /// The stop of the turn that reserved `promptID` (`nil`: it reserved none
    /// yet, or it ended), in one step: cancels that prompt only while it is
    /// still the one reserved, so a later turn is never cancelled, and refuses
    /// open requests of the session as `choice` asks.
    /// ``ZenStopChoice/coordinatorOnly`` refuses the requests of the
    /// coordinator's turn and leaves the consents sub-agents ask for;
    /// ``ZenStopChoice/includingSubAgents`` and ``ZenStopChoice/turn`` refuse
    /// them all, except the coordinator's requests of a later turn. A
    /// cancelled turn of the slot's Telegram channel is then stopped by the
    /// channel, which keeps the sub-agents and the background processes for
    /// the coordinator only. `true` when it cancelled a prompt. While Telegram
    /// drives the slot it does nothing.
    static func stopTurn(
        _ promptID: UUID?,
        choice: ZenStopChoice,
        in sessionHost: ChatSessionHost,
        slotID: ChatSlotID
    ) async -> Bool {
        guard choice != .continueTurn,
              sessionHost.activeChannel(in: slotID) == .primary,
              let incarnation = sessionHost.incarnation(in: slotID) else { return false }
        let activePromptID = incarnation.activePromptID
        let turnRuns = promptID != nil && activePromptID == promptID
        let laterTurnRuns = activePromptID != nil && !turnRuns
        let cancelled = turnRuns ? sessionHost.cancelPrompt(in: slotID) : nil
        for request in sessionHost.reducer(in: slotID)?.snapshot.pendingRequests ?? [] {
            let isFromSubAgent = if case let .toolConsent(consent) = request.kind {
                consent.delegatedIdentity != nil
            } else {
                false
            }
            let refuses = switch choice {
            case .coordinatorOnly: turnRuns && !isFromSubAgent
            case .includingSubAgents: isFromSubAgent || !laterTurnRuns
            default: !laterTurnRuns
            }
            if refuses {
                _ = incarnation.pendingRequestHost?.resolve(request.id, answer: nil)
            }
        }
        guard let cancelled else { return false }
        await sessionHost.stopTelegramTurnIfReserved(
            cancelled, in: slotID, keepingBackgroundWork: choice == .coordinatorOnly
        )
        return true
    }

    /// Answers the request `id` of the session the slot runs now; `false` when
    /// it does not wait for that answer any more.
    @discardableResult
    static func answer(
        _ id: UUID,
        with answer: ChatPendingRequest.Answer?,
        in sessionHost: ChatSessionHost,
        slotID: ChatSlotID
    ) -> Bool {
        sessionHost.incarnation(in: slotID)?.pendingRequestHost?.resolve(id, answer: answer) ?? false
    }

    /// `/telegram on`: the slot's Telegram channel, created now when the slot
    /// has none, receives the window's notice sink once (the channel lives as
    /// long as the slot, across its sessions), before its first attach; then
    /// the slot is handed to Telegram, the window named `app` in the texts
    /// sent to the chat. The sink awaits `notice` (`isFailure` for the
    /// failure channel; the system and Markdown channels are message rows),
    /// so each notice lands before what the window writes after the
    /// activation.
    static func activateTelegram(
        in sessionHost: ChatSessionHost,
        slotID: ChatSlotID,
        notice: @escaping @Sendable (_ text: String, _ isFailure: Bool) async -> Void
    ) async -> ZenTelegramActivation {
        if let channel = sessionHost.telegramChannelCreatingIfNeeded(in: slotID, primaryChannelDescription: "app"),
           channel.noticeSink == nil {
            channel.noticeSink = { text, noticeChannel in
                await notice(text, noticeChannel == .failure)
            }
        }
        let wasDriving = sessionHost.activeChannel(in: slotID) == .telegram
        var failureText: String?
        do {
            try await sessionHost.activateTelegram(in: slotID, primaryChannelDescription: "app")
        } catch let error as TelegramChannelAttachError {
            failureText = ZenWindowSession.withoutTrailingNewlines(error.failureText)
        } catch let error as ChatSessionHostError {
            failureText = ZenWindowSession.text(for: error)
        } catch {
            failureText = "ZenCODE: \(error.localizedDescription)"
        }
        return ZenTelegramActivation(
            wasDriving: wasDriving,
            isDriving: sessionHost.activeChannel(in: slotID) == .telegram,
            failureText: failureText
        )
    }

    /// `/telegram off`: without a Telegram channel nothing happens; otherwise
    /// the slot is taken back with no catch-up, and the channel's detach
    /// presents the stop text through its sink. The prompt reserved while
    /// Telegram drove the slot is a turn from Telegram (the dormant window
    /// reserves none): when it is still reserved afterwards, the window adopts
    /// it.
    static func deactivateTelegram(
        in sessionHost: ChatSessionHost,
        slotID: ChatSlotID
    ) async -> ZenTelegramDeactivation {
        guard sessionHost.telegramChannel(in: slotID) != nil else {
            return ZenTelegramDeactivation(
                hadChannel: false,
                isDriving: sessionHost.activeChannel(in: slotID) == .telegram,
                adoptedPromptID: nil
            )
        }
        let wasDriving = sessionHost.activeChannel(in: slotID) == .telegram
        let promptID = wasDriving ? sessionHost.incarnation(in: slotID)?.activePromptID : nil
        _ = await sessionHost.deactivateTelegram(in: slotID)
        var adoptedPromptID: UUID?
        if let promptID, isReserved(promptID, in: sessionHost, slotID: slotID) {
            adoptedPromptID = promptID
        }
        return ZenTelegramDeactivation(
            hadChannel: true,
            isDriving: sessionHost.activeChannel(in: slotID) == .telegram,
            adoptedPromptID: adoptedPromptID
        )
    }

    /// Whether `promptID` is still the prompt reserved on the session the
    /// slot runs now: `false` once it was released or cancelled, in another
    /// session (a prompt id belongs to one incarnation), and once the slot
    /// closed.
    static func isReserved(_ promptID: UUID, in sessionHost: ChatSessionHost, slotID: ChatSlotID) -> Bool {
        sessionHost.incarnation(in: slotID)?.activePromptID == promptID
    }

    /// The close of a window: live voice leaves it, and closing the slot fences
    /// the turn that runs, drops its reservation, and refuses the open
    /// requests, all in one step, before it suspends; then the task-graph
    /// observer of the session the slot ran is stopped.
    static func close(_ sessionHost: ChatSessionHost, slotID: ChatSlotID, voiceHost: ZenWindowVoiceHost) async {
        voiceHost.slotWillClose()
        let controller = sessionHost.incarnation(in: slotID)?.controller
        await sessionHost.closeSlot(slotID)
        await controller?.stopTaskGraphObserver()
    }

    /// The shutdown of the runtime: one `shutdown()` of the host ends every
    /// slot, then the observers of the sessions they ran are stopped.
    static func shutdown(_ sessionHost: ChatSessionHost, slotIDs: [ChatSlotID]) async {
        let controllers = slotIDs.compactMap { sessionHost.incarnation(in: $0)?.controller }
        await sessionHost.shutdown()
        for controller in controllers {
            await controller.stopTaskGraphObserver()
        }
    }
}
