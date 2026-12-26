//
//  ZenCODEACPBridge+PromptV2.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  The ACP v2 prompt lifecycle: session/prompt, session/cancel, and the
//  cancellation of a prompt not yet inserted with $/cancel_request.
//
//  A prompt is never refused because the session is busy: it waits in the
//  queue (`ACPPromptQueue`) until every earlier prompt has ended and its own
//  turn is prepared. Then its message is inserted, its request answered, and
//  the turn runs as in v1 (`ACPTurnReply`), reported by the state of the
//  session (`ZenCODEACPBridge+SessionActivity.swift`). Only a message for the
//  live chat, to the coordinator, to an active sub-agent, or to all of them,
//  does not wait (`ZenCODEACPBridge+SharedChatMention.swift`).
//

import Foundation
import ToolCore
import ZenCODERuntime

/// What a cancellation covers: the prompts that were not inserted, the
/// foreground work that runs, and the agents that work waits for.
struct ACPCancelledWork {
    let session: ZenCODEACPBridge.SessionState
    let prompts: [ACPPromptQueue.Prompt]
    let awaitedAgentIDs: Set<String>
    let foregroundWork: UUID?
    let brainstormingID: UUID?
}

extension ZenCODEACPBridge {
    /// `session/prompt`. The dispatch reaches it without suspending, and
    /// everything up to the prompt's place in the queue is synchronous: the
    /// prompts are inserted in the order they arrived, and a `session/cancel`
    /// covers exactly the ones that arrived before it.
    func promptV2(id: JSONValue?, params: [String: Any]) async throws {
        try ensureConfigured()
        let session = try activeSessionV2(from: params)
        let idempotencyKey = try Self.idempotencyKey(from: params)
        let content = try Self.promptContentV2(from: params)
        let binding = SessionBinding(sessionID: session.id, epoch: session.epoch)
        if let idempotencyKey {
            if let messageID = session.userMessages.messageID(forIdempotencyKey: idempotencyKey) {
                await writer.sendResultIfRequest(id: id, result: Self.promptResult(messageID: messageID))
                return
            }
            // The first request with the key answers this one too.
            if promptQueue.join(requestID: id, idempotencyKey: idempotencyKey, session: binding) {
                return
            }
        }
        let prompt = promptQueue.append(
            requestID: id,
            messageID: Self.newMessageID(),
            content: content,
            idempotencyKey: idempotencyKey,
            session: binding
        )
        // A close waits for this handler, so the last updates of the turn are
        // written before its answer.
        let promptHandlerToken = enterPromptHandler(sessionID: session.id)
        defer { leavePromptHandler(sessionID: session.id, token: promptHandlerToken) }

        if let mention = ACPSharedChatMention(promptBlocks: promptBlocks(from: params)) {
            switch await deliverSharedChatMention(mention, of: prompt) {
            case .notDelivered:
                break
            case .over:
                return
            case let .coordinator(turn):
                await runCoordinatorChatTurn(turn, of: session)
                return
            }
        }
        // Dropped while the mention was looked up, and answered.
        guard promptQueue.contains(prompt.id) else { return }
        let admission = Task(name: "ZenCODE.ACP.prompt-admission") {
            try await admitQueuedPrompt(prompt.id, of: session)
        }
        promptQueue.setAdmission(admission, of: prompt.id)
        do {
            let reservation = try await admission.value
            try await runPromptTurn(
                ACPPromptTurn(
                    reply: .insertion(queuedPromptID: prompt.id, messageID: prompt.messageID),
                    sessionID: session.id,
                    reservation: reservation
                ),
                params: params
            )
        } catch {
            // The message is not inserted. Whoever took the prompt out of the
            // queue answered it; otherwise this failure is its answer, and its
            // key is free again from here on.
            guard let failed = promptQueue.take(prompt.id) else { return }
            foregroundDidChange()
            await answer(failed, failure: promptFailure(error, sessionID: session.id))
        }
    }

    /// Waits for the turn of the queued prompt `id`: every earlier prompt of
    /// the session left the queue and ended, and so did the startup offer of
    /// old task graphs, whose choice the prompt runs on. Then reserves the
    /// session, waiting for a turn from Telegram or a reconfiguration to end.
    func admitQueuedPrompt(_ id: UUID, of session: SessionState) async throws -> ChatPromptReservation {
        await waitForForeground {
            !promptQueue.contains(id) || (promptQueue.isFirst(id) && isForegroundFree(session.id))
        }
        if let offer = resumableTaskGraphOffers[session.id], offer.epoch == session.epoch {
            await offer.task.value
        }
        guard promptQueue.contains(id) else {
            throw CancellationError()
        }
        return try await host.reservePromptWhenAvailable(in: session.slotID)
    }

    /// The answer to a prompt whose message is not inserted because of `error`.
    private func promptFailure(_ error: any Error, sessionID: String) -> any Error {
        switch error {
        case ChatSessionHostError.shutDown:
            ACPShutdownFenceError()
        case is ChatSessionHostError:
            // The session ended under the prompt.
            ACPError.sessionNotFound(sessionID)
        default:
            error
        }
    }

    // MARK: - Cancellation

    /// `session/cancel`: the dispatch answers the client that sent it as a
    /// request.
    ///
    /// What it covers is decided in one synchronous step: the queued prompts,
    /// which are answered with `-32800`, and the foreground work that runs now,
    /// which ends by itself with an idle state (``endForegroundWork(_:sessionID:epoch:stop:toolCalls:)``),
    /// after the agents it waited for (``stopAwaitedAgents(_:of:)``). A prompt that
    /// arrives later waits for that end. The work in the background goes on. A
    /// session that is unknown has nothing to cancel. The one of a delegated agent
    /// has a cancellation of its own
    /// (``cancelChildSession(ofAgent:rootSessionID:)``).
    func cancelV2(params: [String: Any]) async throws {
        try ensureNotShutDown()
        if let child = Self.sessionIDV2(from: params).flatMap(ACPChildSessionID.parse) {
            await cancelChildSession(ofAgent: child.agentID, rootSessionID: child.rootSessionID)
            return
        }
        guard let session = try? activeSessionV2(from: params) else { return }
        let work = takeCancelledWork(of: session)
        // The prompts that waited for the startup offer are gone, so nobody
        // needs its answer. It stays registered until it ends: a later prompt
        // waits for that.
        if let offer = resumableTaskGraphOffers[session.id], offer.epoch == session.epoch {
            offer.task.cancel()
        }
        await cancelWork(work)
    }

    /// Decides what a cancellation of `session` covers, without suspending. It
    /// takes effect with ``cancelWork(_:)``. A session that closes ends its agents
    /// by itself, all of them: `coversAwaitedAgents` is `false` for it.
    func takeCancelledWork(of session: SessionState, coversAwaitedAgents: Bool = true) -> ACPCancelledWork {
        ACPCancelledWork(
            session: session,
            prompts: dropQueuedPrompts(of: SessionBinding(sessionID: session.id, epoch: session.epoch)),
            awaitedAgentIDs: coversAwaitedAgents ? sessions[session.id]?.activity.takeAwaitedAgents() ?? [] : [],
            foregroundWork: sessions[session.id]?.activity.cancel(),
            brainstormingID: session.controller.commandState.planBrainstorming?.collectionID
        )
    }

    /// Stops the foreground work of `work`, answers its prompts, and stops the
    /// agents the work waited for. The work reports its own end, which can come
    /// later.
    func cancelWork(_ work: ACPCancelledWork) async {
        if let foregroundWork = work.foregroundWork {
            await cancelForegroundWork(foregroundWork, of: work.session)
        }
        await answerDroppedPrompts(work.prompts)
        if let brainstormingID = work.brainstormingID {
            await clearACPPlanBrainstorming(
                sessionID: work.session.id,
                epoch: work.session.epoch,
                expectedCollectionID: brainstormingID
            )
        }
        await stopAwaitedAgents(work.awaitedAgentIDs, of: work.session)
    }

    /// Stops the foreground work `work`, a prompt or a turn from Telegram, as
    /// ``cancel(id:params:)`` does: the host fences its controller and drops its
    /// reservation in one step, then its task is cancelled. Only `work` is
    /// touched, never what the host serves after it.
    private func cancelForegroundWork(_ work: UUID, of session: SessionState) async {
        await host.cancelPrompt(
            work,
            in: session.slotID,
            armingWorkflowRecovery: session.activeWorkflowPromptID == work
        )
        updateLiveSession(id: session.id, epoch: session.epoch) { live in
            // The task may have been registered during the hop.
            if live.activePromptTaskID == work {
                live.activePromptTask?.cancel()
                live.activePromptTask = nil
                live.activePromptTaskID = nil
            }
            if live.activeWorkflowPromptID == work {
                live.activeWorkflowPromptID = nil
            }
        }
        await host.stopTelegramTurnIfReserved(work, in: session.slotID, keepingBackgroundWork: true)
    }

    /// `$/cancel_request` for the client's request `requestID`: a prompt not
    /// inserted yet is dropped, and every request with its key is answered. A
    /// request that is unknown, answered, or not cancellable is left alone.
    func cancelRequestV2(requestID: JSONValue) async {
        await answerDroppedPrompts(drop(promptQueue.takeAll(requestID: requestID)))
    }

    // MARK: - Parameters

    /// The `idempotencyKey` of a prompt: 1 to 255 characters, counted as JSON
    /// Schema counts them. Omitted and `null` are no key.
    static func idempotencyKey(from params: [String: Any]) throws -> String? {
        guard let value = params["idempotencyKey"], !(value is NSNull) else {
            return nil
        }
        guard let key = value as? String, (1...255).contains(key.unicodeScalars.count) else {
            throw ACPError.invalidParams("params.idempotencyKey must be a string of 1 to 255 characters.")
        }
        return key
    }

    /// The content a prompt can have: what every ACP agent supports, and what
    /// the handshake advertises.
    private static let promptContentTypes: Set<String> = ["text", "resource_link", "image", "resource"]

    /// The content blocks of a prompt, as the client sent them.
    static func promptContentV2(from params: [String: Any]) throws -> JSONValue {
        guard let blocks = params["prompt"] as? [Any], !blocks.isEmpty else {
            throw ACPError.invalidParams("session/prompt requires a params.prompt array with content.")
        }
        for block in blocks {
            guard let type = (block as? [String: Any])?["type"] as? String else {
                throw ACPError.invalidParams("Every content block of params.prompt needs a type.")
            }
            guard promptContentTypes.contains(type) else {
                throw ACPError.invalidParams("Unsupported content type in params.prompt: \(type)")
            }
        }
        return JSONValue(jsonObject: blocks)
    }
}
