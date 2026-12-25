//
//  ZenCODEACPBridge+CoordinatorChat.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/12/26.
//
//  An ACP prompt the coordinator reads in the live chat: one that starts with
//  `@coordinator` or, in ACP v2, with `@all`. Its text is never the prompt of a
//  turn: it is published at once in the live chat of the session, as the terminal
//  and Telegram do.
//
//  A turn that runs reads it there, after its next tool round. ACP observes no
//  room, so nothing else wakes a coordinator at rest: the request then takes
//  its turn in line, and when that comes it reads the coordinator's mailbox. A
//  message still there starts the coordinator's turn on the chat; one already
//  read starts nothing. While Telegram drives the session, Telegram reads the
//  chat and ACP runs no turn.
//
//  In ACP v1 the request waits for that turn and is answered with its end. In
//  ACP v2 it was answered with its message, and the turn is one no
//  `session/prompt` waits for.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// The prompt of a turn that reads the live chat.
struct ACPLiveChatPrompt: Sendable {
    /// What the model receives: the messages of the mailbox.
    let modelPrompt: String
    /// What the history shows instead: what the operator sent.
    let displayText: String
    /// The text the session takes its title from.
    let title: String
}

/// The turn that has the coordinator read a message delivered by an ACP v2
/// prompt.
struct ACPCoordinatorChatTurn: Sendable {
    /// Its place in the queue, which a cancellation drops.
    let queuedPromptID: UUID
    /// The id of the operator's message in the conversation.
    let messageID: String
    let mention: ACPSharedChatMention
}

extension ZenCODEACPBridge {
    /// `session/prompt` of ACP v1 for the coordinator.
    func promptCoordinatorChat(
        id: JSONValue?,
        mention: ACPSharedChatMention,
        session: SessionState
    ) async throws {
        let binding = SessionBinding(sessionID: session.id, epoch: session.epoch)
        // The queue holds the wait, from before the message is delivered: a
        // `session/cancel` ends it before the host hands the slot of the turn it
        // cancels to it.
        let turnID = promptQueue.append(
            requestID: nil,
            messageID: Self.newMessageID(),
            content: .null,
            idempotencyKey: nil,
            session: binding
        ).id
        defer { _ = promptQueue.take(turnID) }
        try await sendToSharedChat(mention.text.get(), destination: .coordinator, session: binding)
        guard await !telegramDrives(session.slotID) else {
            await sendStopReason(id: id, "end_turn")
            return
        }
        guard promptQueue.contains(turnID) else { throw CancellationError() }
        let admission = Task(name: "ZenCODE.ACP.coordinator-chat-admission") {
            try await host.reservePromptWhenAvailable(in: session.slotID)
        }
        promptQueue.setAdmission(admission, of: turnID)
        let reservation: ChatPromptReservation
        do {
            reservation = try await admission.value
        } catch is ChatSessionHostError {
            // The session ended under the prompt.
            throw CancellationError()
        }
        guard promptQueue.take(turnID) != nil else {
            await host.releasePrompt(reservation)
            throw CancellationError()
        }
        guard let chat = await coordinatorChatPrompt(for: mention, of: session) else {
            await host.releasePrompt(reservation)
            await sendStopReason(id: id, "end_turn")
            return
        }
        try await runPromptTurn(
            ACPPromptTurn(reply: .completion(requestID: id), sessionID: session.id, reservation: reservation),
            params: [:],
            liveChat: chat
        )
    }

    /// Runs `turn` of ACP v2 once the earlier prompts of the session are over.
    /// Nobody is answered: the request was, with its message.
    func runCoordinatorChatTurn(_ turn: ACPCoordinatorChatTurn, of session: SessionState) async {
        // A cancellation that came while the message was delivered dropped it.
        guard promptQueue.contains(turn.queuedPromptID) else {
            await endCoordinatorChatTurn(of: session, withoutStarting: .cancelled)
            return
        }
        let admission = Task(name: "ZenCODE.ACP.coordinator-chat-admission") {
            try await admitQueuedPrompt(turn.queuedPromptID, of: session)
        }
        promptQueue.setAdmission(admission, of: turn.queuedPromptID)
        defer {
            if promptQueue.take(turn.queuedPromptID) != nil {
                foregroundDidChange()
            }
        }
        do {
            let reservation = try await admission.value
            guard let chat = await coordinatorChatPrompt(for: turn.mention, of: session) else {
                await host.releasePrompt(reservation)
                await endCoordinatorChatTurn(of: session, withoutStarting: .reason("end_turn"))
                return
            }
            try await runPromptTurn(
                ACPPromptTurn(
                    reply: .chat(queuedPromptID: turn.queuedPromptID, messageID: turn.messageID),
                    sessionID: session.id,
                    reservation: reservation
                ),
                params: [:],
                liveChat: chat
            )
        } catch {
            // The turn was cancelled, or its session ended, before it started.
            // One that started reports its own end.
            await endCoordinatorChatTurn(of: session, withoutStarting: .cancelled)
        }
    }

    /// Reports the turn of a message that does not come, because of `stop`: the
    /// client was shown the message, and waits for the state that follows it.
    /// Nothing is written when other work of the session followed it.
    private func endCoordinatorChatTurn(
        of session: SessionState,
        withoutStarting stop: ACPSessionActivity.Stop
    ) async {
        var owedStates: [JSONValue] = []
        updateLiveSession(id: session.id, epoch: session.epoch) { live in
            owedStates = live.activity.giveUpExpectedTurn(stop)
        }
        guard !owedStates.isEmpty else { return }
        let (sessionID, states) = (session.id, owedStates)
        await writeInActivityOrder(sessionID: sessionID, epoch: session.epoch) { writer in
            for state in states {
                await writer.sendSessionUpdate(sessionID: sessionID, update: state)
            }
        }
    }

    /// Whether Telegram drives the session of `slotID`, and reads its chat.
    func telegramDrives(_ slotID: ChatSlotID) async -> Bool {
        if case .refused = await host.admitLine("", in: slotID, dormantCommands: []) {
            return true
        }
        return false
    }

    /// Takes the coordinator's mailbox for the turn that reads it, which holds
    /// the reservation of the session. `nil` when there is nothing to run: a
    /// turn read the message already, or Telegram drives the session.
    private func coordinatorChatPrompt(
        for mention: ACPSharedChatMention,
        of session: SessionState
    ) async -> ACPLiveChatPrompt? {
        guard await !telegramDrives(session.slotID),
              liveSession(id: session.id, epoch: session.epoch) != nil else { return nil }
        var messages: [AgentSharedChat.Message] = []
        while messages.count < AgentSharedChat.maximumMailboxMessages {
            let batch = await sessionRunner.drainCoordinatorSharedChatMessages(rootSessionID: session.id)
            guard !batch.isEmpty else { break }
            messages += batch
        }
        guard !messages.isEmpty, case let .success(text) = mention.text else { return nil }
        return ACPLiveChatPrompt(
            modelPrompt: AgentSharedChatCoordinator.coordinatorPrompt(for: messages),
            displayText: mention.displayText,
            title: text
        )
    }
}
