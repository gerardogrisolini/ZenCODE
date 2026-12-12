//
//  ACPSharedChatPresentation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The live shared chat of a session on the ACP wire.
//
//  The terminal and the macOS app show every live message of the session's
//  room (the coordinator, the delegated agents, and the operator talking to
//  each other); ACP shows them too, each as a message of its own: an
//  `agent_message_chunk` with its own `messageId`, the route label every
//  channel shows (`💬 Worker [18:05:09] → Coordinator`, see
//  ``SharedChatMessageLabel``) and the text.
//
//  The bridge only reads the room's transcript
//  (`AgentCoreSessionRunner.sharedChatTranscriptMessages(rootSessionID:)`): it
//  never attaches an observation of the room's coordinator, so no mailbox is
//  drained, no auto-trigger is offered, and delivery to the agents is exactly
//  what it is without the presentation. The transcript is read where a message
//  can have been sent: after a tool call of the session's agent or of a
//  delegated agent completes, periodically while a prompt runs, and once more
//  when the prompt ends. Each message is presented once per incarnation
//  (`SessionState.presentedSharedChatMessages`, claimed in the synchronous
//  step after the read), and a message sent before the incarnation started is
//  never presented.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODEACPBridge {
    /// How often a running prompt reads the room's transcript, so a message
    /// that no tool completion follows (a reply a delegated agent waits on)
    /// still reaches the client while the prompt runs.
    static let sharedChatPollInterval: Duration = .milliseconds(750)

    /// Presents the messages of the room of `sessionID` the live incarnation
    /// `epoch` has not presented yet, in the order the room keeps them.
    func presentSharedChatMessages(sessionID: String, epoch: UInt64) async {
        guard liveSession(id: sessionID, epoch: epoch) != nil else { return }
        let messages = await sessionRunner.sharedChatTranscriptMessages(rootSessionID: sessionID)
        guard !messages.isEmpty,
              let live = liveSession(id: sessionID, epoch: epoch),
              messages.contains(where: {
                  $0.sentAt >= live.sharedChatPresentationStart
                      && live.presentedSharedChatMessages[$0.id] == nil
              }) else { return }
        let participants = await sessionRunner.sharedChatParticipants(rootSessionID: sessionID)
        // Claimed in one synchronous step, after the last suspension of the
        // read: two reads that overlap never present a message twice.
        var fresh: [AgentSharedChat.Message] = []
        updateLiveSession(id: sessionID, epoch: epoch) { live in
            // The ids of the messages the room no longer keeps can never come
            // back: they are dropped, so the set stays as bounded as the room.
            if let oldest = messages.map(\.sentAt).min() {
                live.presentedSharedChatMessages = live.presentedSharedChatMessages.filter {
                    $0.value >= oldest
                }
            }
            for message in messages
            where message.sentAt >= live.sharedChatPresentationStart
                && live.presentedSharedChatMessages[message.id] == nil {
                live.presentedSharedChatMessages[message.id] = message.sentAt
                fresh.append(message)
            }
        }
        guard !fresh.isEmpty else { return }
        let participantMap = Dictionary(
            participants.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        await writeSessionPresentation(
            fresh.map { Self.sharedChatMessageUpdate($0, participantMap: participantMap) },
            sessionID: sessionID,
            epoch: epoch
        )
    }

    /// The `agent_message_chunk` of one live message: a message of its own,
    /// with the route label and the text. Clients may append it to the text
    /// before it, so it opens with two line feeds.
    static func sharedChatMessageUpdate(
        _ message: AgentSharedChat.Message,
        participantMap: [String: AgentSharedChat.Participant]
    ) -> JSONValue {
        let route = SharedChatMessageLabel.route(for: message, participantMap: participantMap)
        return textChunkJSONUpdate(
            kind: "agent_message_chunk",
            text: "\n\n💬 **\(route)**\n\n\(message.text)\n",
            messageID: newMessageID()
        )
    }

    /// Reads the room of the prompt's session every
    /// ``sharedChatPollInterval`` until it is cancelled (the prompt ended).
    func startSharedChatPresentation(sessionID: String, epoch: UInt64) -> Task<Void, Never> {
        Task(name: "ZenCODEACPBridge.shared-chat-presentation") {
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.sharedChatPollInterval)
                guard !Task.isCancelled else { return }
                await presentSharedChatMessages(sessionID: sessionID, epoch: epoch)
            }
        }
    }
}
