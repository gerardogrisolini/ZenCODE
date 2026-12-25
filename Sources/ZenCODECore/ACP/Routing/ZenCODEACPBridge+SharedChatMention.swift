//
//  ZenCODEACPBridge+SharedChatMention.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  An ACP v2 prompt for a sub-agent: one that starts with the `@handle` of an
//  agent that is active in the session. Its text goes to that agent in the
//  shared chat, at once and beside whatever turn runs, as a live mention does
//  in the other channels.
//
//  The prompt takes its place in the queue like any other. Only then is its
//  handle looked up, and a prompt that names no active agent keeps its place:
//  `@coordinator`, `@all`, and the name of a profile stay ordinary prompts. One
//  that does leaves the queue: from there on no cancellation reaches it, and
//  its delivery answers its requests (`ACPPromptQueue`). The room gets the
//  message first and the conversation of the client after that, so a message
//  that did not reach the room is never inserted. The deliveries of a session
//  run one after the other, so its messages keep the order they arrived in.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// A prompt that may be for a sub-agent: the operator's text starts with `@`.
struct ACPSharedChatMention: Sendable {
    /// The first word of the operator's text, without the `@`.
    let handle: String
    /// What the room gets: the rest of that text and the other content blocks,
    /// but the context Xcode sent. Or what the prompt is refused with when the
    /// room, which carries only text up to a length, cannot get all of it.
    let text: Result<String, ACPError>

    init?(promptBlocks: [Any]) {
        guard let (text, otherBlocks) = ZenCODEACPBridge.leadingOperatorText(in: promptBlocks),
              text.hasPrefix("@") else { return nil }
        let mention = text.prefix { !$0.isWhitespace }
        handle = String(mention.dropFirst())
        self.text = Self.text(of: [String(text[mention.endIndex...])] + otherBlocks)
    }

    /// The active agent the mention names in `participants`, whose handles are
    /// `handleMap`. The handle is looked up whatever its case: ACP completes no
    /// mention, so the operator copies the name from the title of a row.
    nonisolated(nonsending) func recipient(
        among participants: [AgentSharedChat.Participant],
        handleMap: [String: String]
    ) async -> AgentSharedChat.Participant? {
        let handle = handleMap.keys.first { $0.caseInsensitiveCompare(handle) == .orderedSame } ?? handle
        // Without a text there is only a destination to read.
        guard case let .missingText(destination) = SharedChatMentionParser.parse(
            from: "@\(handle)",
            readableHandles: handleMap
        ), case let .direct(identifiers) = destination,
            await destination.isCurrent(participants: { participants }) else { return nil }
        return participants.first { $0.id == identifiers.first }
    }

    private static func text(of blocks: [Any]) -> Result<String, ACPError> {
        guard !blocks.contains(where: { ($0 as? [String: Any])?["type"] as? String == "image" }) else {
            return .failure(.invalidParams("A message to a sub-agent carries only text: remove the image."))
        }
        let parts = blocks.map { PromptContentFormatter.renderPromptText(from: [$0]) }
        guard let text = parts.filter({ $0.nilIfBlank != nil }).joined(separator: "\n\n").nilIfBlank else {
            return .failure(.invalidParams(SharedChatMentionParser.missingTextMessage))
        }
        let (maximumLength, maximumBytes) = (AgentSharedChat.maximumMessageLength, AgentSharedChat.maximumMessageUTF8Length)
        guard text.unicodeScalars.count <= maximumLength, text.utf8.count <= maximumBytes else {
            return .failure(.invalidParams(
                "A message to a sub-agent has at most \(maximumLength) characters and \(maximumBytes) bytes."
            ))
        }
        return .success(text)
    }
}

extension ZenCODEACPBridge {
    /// Delivers the queued `prompt` to the agent `mention` names, after every
    /// earlier one of the session: its turn is taken before the first
    /// suspension. `false` when it names no active agent, and the prompt is
    /// still in its place; `true` when the prompt is over, delivered, refused,
    /// or dropped meanwhile.
    func deliverSharedChatMention(_ mention: ACPSharedChatMention, of prompt: ACPPromptQueue.Prompt) async -> Bool {
        let session = prompt.session
        let previous = liveSession(id: session.sessionID, epoch: session.epoch)?.sharedChatMentionDelivery
        let delivery = Task(name: "ZenCODE.ACP.shared-chat-mention") {
            _ = await previous?.value
            return await deliver(mention, of: prompt)
        }
        updateLiveSession(id: session.sessionID, epoch: session.epoch) { live in
            live.sharedChatMentionDelivery = delivery
        }
        return await delivery.value
    }

    /// ``deliverSharedChatMention(_:of:)``, once its turn has come.
    private func deliver(_ mention: ACPSharedChatMention, of prompt: ACPPromptQueue.Prompt) async -> Bool {
        let sessionID = prompt.session.sessionID
        let (participants, handleMap) = await sessionRunner.sharedChatMentionRoster(rootSessionID: sessionID)
        guard let recipient = await mention.recipient(among: participants, handleMap: handleMap) else {
            return false
        }
        // Whoever dropped the prompt meanwhile answered it: a cancellation, the
        // close of the session, or the shutdown.
        guard promptQueue.beginDelivery(prompt.id) else { return true }
        foregroundDidChange()
        do {
            try await sendToSharedChat(mention.text.get(), to: recipient, session: prompt.session)
        } catch {
            // A shutdown closes the transport: nobody is answered.
            if let refused = promptQueue.endDelivery(prompt.id), !isShutDown {
                await answer(refused, failure: error)
            }
            return true
        }
        guard let delivered = promptQueue.endDelivery(prompt.id) else { return true }
        await insertDeliveredPrompt(delivered)
        // The agent may have been idle, and no prompt may be running to follow
        // the execution the message starts.
        await ensureSubAgentObserver(sessionID: sessionID, epoch: prompt.session.epoch)
        await writeSubAgentPresentation(sessionID: sessionID, epoch: prompt.session.epoch)
        return true
    }

    /// Publishes `text` in the room of `session` as the operator's message to
    /// `recipient`, and puts it in the child session, or in the row, of that
    /// agent. Returns in the step that did the latter, and throws what the prompt
    /// is refused with.
    private func sendToSharedChat(
        _ text: String,
        to recipient: AgentSharedChat.Participant,
        session: SessionBinding
    ) async throws {
        let messageID = UUID()
        updateLiveSession(id: session.sessionID, epoch: session.epoch) { live in
            live.promptedSharedChatMessageIDs.insert(messageID)
        }
        defer {
            updateLiveSession(id: session.sessionID, epoch: session.epoch) { live in
                live.promptedSharedChatMessageIDs.remove(messageID)
            }
        }
        let message: AgentSharedChat.Message
        do {
            message = try await sessionRunner.sendSharedChatMessage(
                text: text,
                destination: .direct([recipient.id]),
                rootSessionID: session.sessionID,
                messageID: messageID
            ).message
        } catch AgentSharedChat.Error.unknownParticipant {
            throw ACPError.invalidParams(SharedChatMentionParser.inactiveAgentMessage)
        } catch {
            throw ACPError.internalError(
                SharedChatMentionParser.failureMessage(description: error.localizedDescription)
            )
        }
        // Placed here, not by the next read of the room: nothing reads it
        // while no prompt runs. A read that came first placed it already. A
        // close waits for this request, so the session is still there unless
        // the bridge shut down.
        let isLive = updateLiveSession(id: session.sessionID, epoch: session.epoch) { live in
            Self.present(message, in: &live, participantMap: [recipient.id: recipient], agentIDs: [recipient.id])
        }
        guard isLive else {
            throw ACPError.sessionNotFound(session.sessionID)
        }
    }

    /// Inserts the message of `prompt`, which reached its agent: beside the
    /// foreground work that runs, whose state does not change, or else as a
    /// turn of its own that is over at once, like a command answered without
    /// the model. Which of the two, and its place among the states, is decided
    /// before the first suspension, so no other turn starts in between.
    private func insertDeliveredPrompt(_ prompt: ACPPromptQueue.Prompt) async {
        var states: [JSONValue] = []
        updateLiveSession(id: prompt.session.sessionID, epoch: prompt.session.epoch) { live in
            live.userMessages.insertOutsideTurns(
                messageID: prompt.messageID,
                idempotencyKey: prompt.idempotencyKey
            )
            states = live.activity.handleAtOnce()
        }
        await writeInsertion(of: prompt, states: states)
    }
}
