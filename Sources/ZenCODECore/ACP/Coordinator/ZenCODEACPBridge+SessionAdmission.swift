//
//  ZenCODEACPBridge+SessionAdmission.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODEACPBridge {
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
        // An ACP v2 close that interrupted it waits for its end.
        foregroundDidChange()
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
        sessions[sessionID]?.subAgentObserver?.task.cancel()
        sessions[sessionID]?.taskGraphObserver?.cancel()
        guard let discarded = sessions.removeValue(forKey: sessionID) else {
            return
        }
        dropMCPComposition(sessionID: sessionID, epoch: epoch)
        await discarded.subAgentObserver?.task.value
        await discarded.subAgentWriter?.value
        await host.closeSlot(discarded.slotID, runtimeSession: .keep)
    }
}
