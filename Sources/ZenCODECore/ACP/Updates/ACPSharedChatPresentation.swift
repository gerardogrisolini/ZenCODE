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
//  each other); ACP shows them too, under the route label every channel shows
//  (`💬 Worker [18:05:09] → Coordinator`, see ``SharedChatMessageLabel``). A
//  message a sub-agent sends, or one the operator receives, is an
//  `agent_message_chunk` of its own, with its own `messageId`. The client
//  already reads what the coordinator writes to the sub-agents in the title of
//  its `agent.message` call, so such a message, like one the operator writes to
//  them, goes into the rows of the agents that receive it (see
//  `ACPSubAgentRowPresentation.swift`); one that wakes an agent up goes into
//  the row its next execution opens, and one no row can show is written on its
//  own, so none is ever lost. The call that sends a message to the operator is
//  not written (see `ACPPromptPresenter`), so the message shows once.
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
    ///
    /// `endsPrompt` is the last read of a prompt. From then on nothing reads
    /// the room periodically, so a message for an agent that is not about to
    /// run stops waiting for its next row.
    func presentSharedChatMessages(sessionID: String, epoch: UInt64, endsPrompt: Bool = false) async {
        guard liveSession(id: sessionID, epoch: epoch) != nil else { return }
        let messages = await sessionRunner.sharedChatTranscriptMessages(rootSessionID: sessionID)
        guard let live = liveSession(id: sessionID, epoch: epoch) else { return }
        let hasFreshMessages = messages.contains {
            $0.sentAt >= live.sharedChatPresentationStart && live.presentedSharedChatMessages[$0.id] == nil
        }
        let releasesMessages = live.subAgentRows.hasWaitingMessages
            && (endsPrompt || live.promptUpdatePipeline == nil)
        guard hasFreshMessages || releasesMessages else { return }
        let participants = await sessionRunner.sharedChatParticipants(rootSessionID: sessionID)
        let agents = await refreshSubAgentRows(sessionID: sessionID, epoch: epoch)
        presentSharedChatMessages(
            messages,
            participantMap: Dictionary(participants.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }),
            agentIDs: Set(agents.map(\.id)),
            sessionID: sessionID,
            epoch: epoch
        )
        if releasesMessages {
            sessions[sessionID]?.subAgentRows.releaseWaitingMessages(
                except: Set(agents.filter(\.status.isPending).map(\.id))
            )
        }
        await writeSubAgentPresentation(sessionID: sessionID, epoch: epoch)
    }

    /// Claims the messages not presented yet and gives each its place, in one
    /// synchronous step after the last suspension of the read: two reads that
    /// overlap never present a message twice.
    private func presentSharedChatMessages(
        _ messages: [AgentSharedChat.Message],
        participantMap: [String: AgentSharedChat.Participant],
        agentIDs: Set<String>,
        sessionID: String,
        epoch: UInt64
    ) {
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
                let text = Self.sharedChatMessageText(message, participantMap: participantMap)
                live.subAgentRows.place(
                    message,
                    text: text,
                    update: Self.sharedChatMessageUpdate(text),
                    agentIDs: agentIDs
                )
            }
        }
    }

    /// The route label and the text of a live message.
    static func sharedChatMessageText(
        _ message: AgentSharedChat.Message,
        participantMap: [String: AgentSharedChat.Participant]
    ) -> String {
        "💬 **\(SharedChatMessageLabel.route(for: message, participantMap: participantMap))**\n\n\(message.text)"
    }

    /// The `agent_message_chunk` of a live message on its own. Clients may
    /// append it to the text before it, so it opens with two line feeds.
    static func sharedChatMessageUpdate(_ text: String) -> JSONValue {
        textChunkJSONUpdate(
            kind: "agent_message_chunk",
            text: "\n\n\(text)\n",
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
