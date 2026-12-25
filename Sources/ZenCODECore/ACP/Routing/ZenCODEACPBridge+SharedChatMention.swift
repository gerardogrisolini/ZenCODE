//
//  ZenCODEACPBridge+SharedChatMention.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  An ACP v2 prompt for the live chat: one that starts with `@coordinator`, with
//  `@all`, or with the `@handle` of an agent that is active in the session. Its
//  text goes there at once and beside whatever turn runs, on the path every
//  channel shares (`AgentCoreSessionRunner+SharedChatMention.swift`). An `@name`
//  is never anything else: it chooses no profile for the session.
//
//  The prompt takes its place in the queue like any other. Only then is its
//  handle looked up, and a prompt that names no participant keeps its place: it
//  is an ordinary prompt, as in the other channels. One that does leaves the
//  queue: from there on no cancellation reaches it, and its delivery answers its
//  requests (`ACPPromptQueue`). The room gets the message first and the
//  conversation of the client after that, so a message that did not reach the
//  room is never inserted. The deliveries of a session run one after the other,
//  so its messages keep the order they arrived in.
//
//  A message the coordinator receives, `@all` included, also gets a turn that has
//  it read, when no turn does (`ZenCODEACPBridge+CoordinatorChat.swift`).
//
//  ACP v1 has no such prompt: its client sends the next one only once the turn
//  is over, so an `@name` there is always the text of an ordinary prompt.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// A prompt that may be for the live chat: the operator's text starts with `@`.
struct ACPSharedChatMention: Sendable {
    /// The first word of the operator's text, without the `@`.
    let handle: String
    /// What the room gets: the rest of that text and the other content blocks,
    /// but the context Xcode sent. Or what the prompt is refused with when the
    /// room, which carries only text up to a length, cannot get all of it.
    let text: Result<String, ACPError>
    /// The prompt as the operator sent it, without the context of Xcode.
    let displayText: String

    /// The destination the handle names whoever is in the room, whatever its
    /// case: the coordinator, or everybody. `nil` for any other handle. Both
    /// reach the coordinator.
    var reservedDestination: AgentSharedChat.Destination? { Self.reservedDestination(of: handle) }

    init?(promptBlocks: [Any]) {
        guard let (text, otherBlocks) = ZenCODEACPBridge.leadingOperatorText(in: promptBlocks),
              text.hasPrefix("@") else { return nil }
        let mention = text.prefix { !$0.isWhitespace }
        handle = String(mention.dropFirst())
        let recipient = switch Self.reservedDestination(of: handle) {
        case .coordinator: "the coordinator"
        case .all: "the live chat"
        default: "a sub-agent"
        }
        self.text = Self.text(
            of: [String(text[mention.endIndex...])] + otherBlocks,
            recipient: recipient
        )
        let rendered = PromptContentFormatter.renderPromptText(from: promptBlocks)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        displayText = ZenCODEACPBridge.promptDisplayText(
            of: rendered,
            removingXcodeContext: ZenCODEACPBridge.xcodeContextBlocks(in: promptBlocks)
        ) ?? rendered
    }

    private static func reservedDestination(of handle: String) -> AgentSharedChat.Destination? {
        // Without a text there is only a destination to read.
        guard case let .missingText(destination) = SharedChatMentionParser.parse(from: "@\(handle)"),
              [.coordinator, .all].contains(destination) else { return nil }
        return destination
    }

    /// The active agent the mention names in `participants`, whose handles are
    /// `handleMap`, as a destination. The handle is looked up whatever its case:
    /// ACP completes no mention, so the operator copies the name from the title
    /// of a row.
    nonisolated(nonsending) func agentDestination(
        among participants: [AgentSharedChat.Participant],
        handleMap: [String: String]
    ) async -> AgentSharedChat.Destination? {
        let handle = handleMap.keys.first { $0.caseInsensitiveCompare(handle) == .orderedSame } ?? handle
        guard case let .missingText(destination) = SharedChatMentionParser.parse(
            from: "@\(handle)",
            readableHandles: handleMap
        ), await destination.isCurrent(participants: { participants }) else { return nil }
        return destination
    }

    private static func text(of blocks: [Any], recipient: String) -> Result<String, ACPError> {
        guard !blocks.contains(where: { ($0 as? [String: Any])?["type"] as? String == "image" }) else {
            return .failure(.invalidParams("A message to \(recipient) carries only text: remove the image."))
        }
        let parts = blocks.map { PromptContentFormatter.renderPromptText(from: [$0]) }
        guard let text = parts.filter({ $0.nilIfBlank != nil }).joined(separator: "\n\n").nilIfBlank else {
            return .failure(.invalidParams(SharedChatMentionParser.missingTextMessage))
        }
        let (maximumLength, maximumBytes) = (AgentSharedChat.maximumMessageLength, AgentSharedChat.maximumMessageUTF8Length)
        guard text.unicodeScalars.count <= maximumLength, text.utf8.count <= maximumBytes else {
            return .failure(.invalidParams(
                "A message to \(recipient) has at most \(maximumLength) characters and \(maximumBytes) bytes."
            ))
        }
        return .success(text)
    }
}

/// What became of a prompt that may be for the live chat.
enum ACPSharedChatDelivery: Sendable {
    /// It names no participant, and is still in its place.
    case notDelivered
    /// It is over: delivered, refused, or dropped meanwhile.
    case over
    /// The coordinator has the message in its chat, and `turn` has it read.
    case coordinator(ACPCoordinatorChatTurn)
}

extension ZenCODEACPBridge {
    /// Delivers the queued `prompt` to whom `mention` names, after every earlier
    /// one of the session: its turn is taken before the first suspension.
    func deliverSharedChatMention(
        _ mention: ACPSharedChatMention,
        of prompt: ACPPromptQueue.Prompt
    ) async -> ACPSharedChatDelivery {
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
    private func deliver(
        _ mention: ACPSharedChatMention,
        of prompt: ACPPromptQueue.Prompt
    ) async -> ACPSharedChatDelivery {
        let session = prompt.session
        let destination: AgentSharedChat.Destination
        if let reservedDestination = mention.reservedDestination {
            destination = reservedDestination
        } else {
            let (participants, handleMap) = await sessionRunner.sharedChatMentionRoster(
                rootSessionID: session.sessionID
            )
            guard let agent = await mention.agentDestination(among: participants, handleMap: handleMap) else {
                return .notDelivered
            }
            destination = agent
        }
        // Whoever dropped the prompt meanwhile answered it: a cancellation, the
        // close of the session, or the shutdown.
        guard promptQueue.beginDelivery(prompt.id) else { return .over }
        foregroundDidChange()
        do {
            try await sendToSharedChat(mention.text.get(), destination: destination, session: session)
        } catch {
            await refuseDelivery(of: prompt.id, failure: error)
            return .over
        }
        var needsCoordinatorTurn = mention.reservedDestination != nil
        if needsCoordinatorTurn,
           let slotID = liveSession(id: session.sessionID, epoch: session.epoch)?.slotID,
           await telegramDrives(slotID) {
            needsCoordinatorTurn = false
        }
        guard let delivered = promptQueue.endDelivery(prompt.id) else { return .over }
        var outcome = ACPSharedChatDelivery.over
        if needsCoordinatorTurn {
            // In one step with the end of the delivery: a cancellation finds the
            // turn, and the prompts that arrive from now on wait behind it.
            outcome = .coordinator(ACPCoordinatorChatTurn(
                queuedPromptID: promptQueue.append(
                    requestID: nil,
                    messageID: delivered.messageID,
                    content: .null,
                    idempotencyKey: nil,
                    session: session
                ).id,
                messageID: delivered.messageID,
                mention: mention
            ))
        }
        await insertDeliveredPrompt(delivered, followedByTurn: needsCoordinatorTurn)
        if destination != .coordinator {
            // An agent may have been idle, and no prompt may be running to follow
            // the execution the message starts.
            await ensureSubAgentObserver(sessionID: session.sessionID, epoch: session.epoch)
            await writeSubAgentPresentation(sessionID: session.sessionID, epoch: session.epoch)
        }
        return outcome
    }

    /// Ends the delivery of the prompt `id`, whose message the room did not
    /// take.
    private func refuseDelivery(of id: UUID, failure: any Error) async {
        // A shutdown closes the transport: nobody is answered.
        if let refused = promptQueue.endDelivery(id), !isShutDown {
            await answer(refused, failure: failure)
        }
    }

    /// Publishes `text` in the room of `session` as the operator's message to
    /// `destination`, on the path every channel shares, and puts it in the child
    /// session, or in the row, of each agent that receives it. Returns in the
    /// step that did the latter, and throws what the prompt is refused with.
    private func sendToSharedChat(
        _ text: String,
        destination: AgentSharedChat.Destination,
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
        let delivery: AgentSharedChat.Delivery
        switch await sessionRunner.deliverSharedChatMessage(
            text,
            to: destination,
            rootSessionID: session.sessionID,
            messageID: messageID
        ) {
        case let .delivered(accepted):
            delivery = accepted
        case .inactiveAgent, .failed(AgentSharedChat.Error.unknownParticipant):
            throw ACPError.invalidParams(SharedChatMentionParser.inactiveAgentMessage)
        case let .failed(error):
            throw ACPError.internalError(
                SharedChatMentionParser.failureMessage(description: error.localizedDescription)
            )
        }
        // Placed here, not by the next read of the room: nothing reads it
        // while no prompt runs. A read that came first placed it already. A
        // close waits for this request, so the session is still there unless
        // the bridge shut down.
        let isLive = updateLiveSession(id: session.sessionID, epoch: session.epoch) { live in
            Self.present(
                delivery.message,
                in: &live,
                participantMap: Dictionary(
                    delivery.recipients.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }
                ),
                agentIDs: Set(delivery.recipients.filter { $0.kind == .agent }.map(\.id))
            )
        }
        guard isLive else {
            throw ACPError.sessionNotFound(session.sessionID)
        }
    }

    /// Inserts the message of `prompt`, which reached the chat: beside the
    /// foreground work that runs, whose state does not change, or else as a
    /// turn of its own that is over at once, like a command answered without
    /// the model. Which of the two, and its place among the states, is decided
    /// before the first suspension, so no other turn starts in between. A
    /// message `followedByTurn` changes no state: that turn reports its own
    /// (``ACPSessionActivity/expectTurn()``).
    private func insertDeliveredPrompt(
        _ prompt: ACPPromptQueue.Prompt,
        followedByTurn: Bool
    ) async {
        var states: [JSONValue] = []
        updateLiveSession(id: prompt.session.sessionID, epoch: prompt.session.epoch) { live in
            live.userMessages.insertOutsideTurns(
                messageID: prompt.messageID,
                idempotencyKey: prompt.idempotencyKey
            )
            if followedByTurn {
                live.activity.expectTurn()
            } else {
                states = live.activity.handleAtOnce()
            }
        }
        await writeInsertion(of: prompt, states: states)
    }
}
