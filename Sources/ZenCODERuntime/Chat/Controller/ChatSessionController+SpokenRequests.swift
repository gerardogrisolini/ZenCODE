//
//  ChatSessionController+SpokenRequests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 03/01/27.
//
//  What a session does with what the user asks for by voice, the same for every
//  channel.
//

import Foundation

extension ChatSessionController {
    /// Puts a request in the queue of a channel, behind the prompts that wait
    /// there, and tells what became of it. It never waits for the turn that is
    /// running, which may be what calls it.
    public typealias SpokenRequestQueue = @Sendable (ChatSpokenRequest) async -> SessionToolSubmission

    /// Does what the user asked for by voice, and returns as soon as it is known
    /// how, without waiting for the work.
    ///
    /// While a turn runs its model gets the request, beside the result of the
    /// next tool that ends. What the turn did not read when it ends goes to
    /// `enqueue`, unless the user stopped it, and every ``ChatSessionObserver``
    /// is told. Without such a turn the request goes to `enqueue` at once,
    /// unless ``spokenRequestRefusal()`` says that none can start now.
    ///
    /// The text is never read as a command, nor for the mentions in it. Neither
    /// a cancellation of the caller nor the end of the call stops what was asked.
    public func submitSpokenRequest(
        _ request: ChatSpokenRequest,
        enqueue: @escaping SpokenRequestQueue
    ) async -> ChatSpokenRequestOutcome {
        guard !isDrivenByTelegram else {
            return .refused(reason: Self.spokenRequestInTelegramReason)
        }
        if let outcome = await forward(request, enqueue: enqueue) {
            return outcome
        }
        return await submit(request, to: enqueue)
    }

    /// Why no request by voice may start a turn now, in whole sentences for the
    /// user; `nil` when one may.
    ///
    /// The next line after `/plan approve` is the Goal that approves the plan,
    /// and approvals are given on screen only: what was said never answers it.
    /// A channel asks again right before it starts a request that waited.
    public func spokenRequestRefusal() -> String? {
        pendingPlanApprovalPlanID == nil ? nil : Self.planApprovalSpokenRequestReason
    }

    /// A channel did not start `request`, which waited in its queue, for
    /// `reason`: every ``ChatSessionObserver`` is told, such as the live call
    /// that made it. The channel shows the refusal in its chat, unless the
    /// user made it.
    public func spokenRequestWasRefused(_ request: ChatSpokenRequest, reason: String) async {
        for observer in observers {
            await observer.spokenRequestWasNotRead(request, outcome: .refused(reason: reason))
        }
    }

    /// A channel ran the line of `request` to its end, however it ended. When
    /// no turn started for it, every ``ChatSessionObserver`` is told that it
    /// was not done: the live call would wait for it for ever. The chat shows
    /// why already.
    ///
    /// A channel does not call this for a request that it reported with
    /// ``spokenRequestWasRefused(_:reason:)``, nor while it still waits.
    public func spokenRequestLineDidEnd(_ request: ChatSpokenRequest) async {
        guard startedSpokenRequestID != request.id else { return }
        await spokenRequestWasRefused(request, reason: Self.unstartedSpokenRequestReason)
    }

    /// Hands `request` to the turn that runs; `nil` when none can take it.
    private func forward(
        _ request: ChatSpokenRequest,
        enqueue: @escaping SpokenRequestQueue
    ) async -> ChatSpokenRequestOutcome? {
        guard let managementRuntime, let turn = runningTurn, turn.readsMessages,
              isCurrentTurn(turn.token, sessionID: turn.sessionID),
              case .delivered = await managementRuntime.deliverSharedChatMessage(
                  request.text,
                  instruction: request.turnInstruction,
                  to: .coordinator,
                  rootSessionID: turn.sessionID,
                  messageID: request.id
              ) else {
            return nil
        }
        if turn.readsMessages {
            turn.add(ChatRunningTurn.ForwardedRequest(request: request, enqueue: enqueue))
            return .forwarded
        }
        // The turn ended meanwhile, and did not know of the request.
        guard await managementRuntime.takeBackSharedChatMessage(
            id: request.id, rootSessionID: turn.sessionID
        ) else {
            return .forwarded
        }
        return turn.wasStopped ? .refused(reason: Self.stoppedSpokenRequestReason) : nil
    }

    /// The model of `turn` ended its work, or the turn did: what it was handed
    /// and did not read has to be done in another way. Whoever asked may not be
    /// there any more.
    func finishReadingMessages(in turn: ChatRunningTurn, wasStopped: Bool) async {
        for forwarded in turn.stopReading(wasStopped: wasStopped) {
            let request = forwarded.request
            guard await managementRuntime?.takeBackSharedChatMessage(
                id: request.id, rootSessionID: turn.sessionID
            ) != false else {
                continue
            }
            let outcome: ChatSpokenRequestOutcome
            if wasStopped {
                // Nothing starts by itself after the user stopped the work.
                outcome = .refused(reason: Self.stoppedSpokenRequestReason)
            } else {
                outcome = await submit(request, to: forwarded.enqueue)
            }
            for observer in observers {
                await observer.spokenRequestWasNotRead(request, outcome: outcome)
            }
            if !wasStopped, case let .refused(reason) = outcome {
                // The chat showed the request, and the call may be over.
                await turn.presenter.presentSessionNotice(.operationFailed(
                    description: "a request by voice was not done: \(InlineTextTruncation.inlineText(reason))"
                ))
            }
        }
    }

    /// In a task of its own, which goes on when the caller is cancelled: a live
    /// call that ends, or a turn that the user stops.
    private func submit(
        _ request: ChatSpokenRequest,
        to enqueue: @escaping SpokenRequestQueue
    ) async -> ChatSpokenRequestOutcome {
        if let reason = spokenRequestRefusal() {
            return .refused(reason: reason)
        }
        return switch await Task(name: "Spoken request", operation: { await enqueue(request) }).value {
        case .started: .started
        case let .queued(position): .queued(position: position)
        case let .refused(reason): .refused(reason: reason)
        }
    }

    private var isDrivenByTelegram: Bool {
        guard let hostBinding else { return false }
        return hostBinding.host?.activeChannel(in: hostBinding.slotID) == .telegram
    }

    // MARK: - Texts

    nonisolated static let spokenRequestInTelegramReason =
        "This session is driven from Telegram now, and takes requests from there only."
    nonisolated static let stoppedSpokenRequestReason =
        "The user stopped ZenCODE before it read this request. Nothing was done about it, and the user can ask again."
    nonisolated static let unstartedSpokenRequestReason =
        "No work started for this request. The chat shows why, and the user can ask again."
    nonisolated static let planApprovalSpokenRequestReason =
        "A plan waits for its goal to be approved, which the user has to write in the chat. "
        + "Nothing was done about this request, and the user can ask again after that."
}
