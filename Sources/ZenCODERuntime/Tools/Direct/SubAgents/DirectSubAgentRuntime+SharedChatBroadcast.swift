//
//  DirectSubAgentRuntime+SharedChatBroadcast.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

extension DirectSubAgentRuntime {
    // MARK: - Broadcast classification

    // Removed: there is no longer a broadcast classification path. Every
    // participant the bus includes in a delivery receives its serialized prompt
    // through the mailbox/work loop, or is excluded from the delivery before
    // `send`. Standby residents are therefore no longer filtered after
    // `sharedChat.send` has already declared a message delivered.

    /// Restarts the mailbox drain of one agent after a turn ends or the work
    /// loop exits.
    ///
    /// The mailbox is drained even while a turn is running. This re-arm is the
    /// safety net that guarantees no message is stranded: a wake-up callback that
    /// raced the status transition is delivered as a queued prompt the instant
    /// the agent is free to consume it again.
    ///
    /// It is safe to call this more than once per turn: the drain is
    /// single-flight per agent (``AgentRecord/isDrainingSharedChatMailbox``),
    /// returns immediately on an empty mailbox, and never re-arms itself, so no
    /// pair of re-arms can build a drain loop.
    func rearmSharedChatDrain(for agentID: String) {
        let runtime = self
        Task(name: "ZenCODE.shared-chat.agent-drain-rearm") {
            await runtime.drainSharedChatMailbox(for: agentID)
        }
    }

    public func sharedChatParticipants(
        rootSessionID: String
    ) async -> [AgentSharedChat.Participant] {
        await sharedChat.participants(roomID: sharedChatRootSessionID ?? rootSessionID)
    }

    /// Non-blocking mailbox drain for the coordinator. The TUI owns deciding
    /// whether the result starts a turn now or joins its queued prompt list.
    public func drainCoordinatorSharedChatMessages(
        rootSessionID: String
    ) async -> [AgentSharedChat.Message] {
        let roomID = AgentSharedChat.resolvedRoomID(
            sharedChatRootSessionID: sharedChatRootSessionID,
            sessionID: rootSessionID
        )
        return await sharedChat.drain(
            roomID: roomID,
            participantID: AgentSharedChat.coordinatorID(for: roomID),
            limit: AgentSharedChat.maximumMessagesPerInjectedPrompt
        )
    }

    /// Read-only access to the full bounded room transcript. Unlike
    /// ``drainCoordinatorSharedChatMessages(rootSessionID:)`` this never removes
    /// messages from any mailbox: it returns every retained message so the
    /// coordinator can display agent-to-agent traffic that never enters its own
    /// mailbox.
    public func sharedChatTranscriptMessages(
        rootSessionID: String
    ) async -> [AgentSharedChat.Message] {
        let roomID = AgentSharedChat.resolvedRoomID(
            sharedChatRootSessionID: sharedChatRootSessionID,
            sessionID: rootSessionID
        )
        return await sharedChat.messages(roomID: roomID)
    }

    func registerSharedChatAgent(_ agent: AgentRecord) async throws {
        let runtime = self
        _ = try await sharedChat.registerAgent(
            id: agent.id,
            name: agent.name,
            roomID: agent.rootSessionID,
            onMessageAvailable: {
                Task(name: "ZenCODE.shared-chat.agent-drain") {
                    await runtime.drainSharedChatMailbox(for: agent.id)
                }
            }
        )
    }

    /// Pulls the mailbox and uses the existing serialized work loop. `queuePrompt`
    /// starts an idle agent immediately, while a running agent simply receives a
    /// follow-up in FIFO order; no chat sender waits for model generation.
    ///
    /// Single-flight and backpressure are encoded here:
    /// * exactly one drain loop may be active per agent (``AgentRecord/isDrainingSharedChatMailbox``);
    /// * the pending-prompt queue is bounded by
    ///   ``DirectSubAgentRuntime/maximumPendingSharedChatPromptsPerAgent``, so a
    ///   fast producer cannot grow memory without limit. Undelivered messages
    ///   stay in the bounded mailbox and are drained when the queue has capacity
    ///   again (re-armed from ``nextWork(for:)`` when the agent goes idle).
    ///
    /// An agent that can no longer take a prompt is skipped, before and after
    /// every drain (``acceptsSharedChatPrompts(_:)``): a closed agent, and a
    /// failed delegated coordinator, whose role ended. Its mailbox is left
    /// untouched instead of being drained into a prompt that `queuePrompt`
    /// would refuse, and its `latestError` keeps the reason it stopped.
    func drainSharedChatMailbox(for agentID: String) async {
        guard let agent = agents[agentID], Self.acceptsSharedChatPrompts(agent) else {
            return
        }
        // A running turn owns its mailbox through DirectToolExecutor. Leaving
        // the batch untouched lets the next tool result inject it immediately
        // into that same model turn. When no further tool call occurs, the work
        // loop's existing end-of-turn re-arm drains it into a queued prompt as
        // the lossless fallback.
        guard agent.status != .running else {
            return
        }
        guard !agent.isDrainingSharedChatMailbox else {
            return
        }
        mutateAgent(agentID) { $0.isDrainingSharedChatMailbox = true }
        defer {
            mutateAgent(agentID) { $0.isDrainingSharedChatMailbox = false }
        }
        while true {
            // Re-check liveness on every iteration: the agent may have been
            // closed, or its role ended, between two drain calls.
            guard let current = agents[agentID], Self.acceptsSharedChatPrompts(current) else { return }
            // Queueing the previous batch may already have started the agent.
            // Preserve any remaining mailbox entries for that active turn's
            // next tool boundary rather than creating a delayed second turn.
            guard current.status != .running else { return }
            let messages = await sharedChat.drain(
                roomID: agent.rootSessionID,
                participantID: agentID,
                limit: AgentSharedChat.maximumMessagesPerInjectedPrompt
            )
            let deliverable = messages.filter { $0.sender.id != agentID }
            guard !deliverable.isEmpty else { return }
            // Backpressure: stop draining when the pending queue is full. The
            // mailbox retains the remaining messages; the drain is re-armed
            // from `nextWork` when the agent finishes a prompt and the queue
            // has capacity again.
            guard (agents[agentID]?.pendingPrompts.count ?? 0)
                    < Self.maximumPendingSharedChatPromptsPerAgent else {
                return
            }
            do {
                try queuePrompt(
                    Self.sharedChatPrompt(deliverable),
                    for: agentID,
                    repliesToOperator: deliverable.contains { $0.sender.kind == .operator },
                    origin: .sharedChat
                )
            } catch {
                // An agent stopped during the drain keeps the error it
                // stopped with.
                mutateAgent(agentID, where: Self.acceptsSharedChatPrompts) { current in
                    current.latestError = "Unable to deliver shared-chat message: \(error.localizedDescription)"
                    current.updatedAt = .now
                }
                return
            }
        }
    }

    /// Whether `agent` can still take a shared-chat prompt: it is not closed,
    /// and it is not a failed delegated coordinator, whose role ended
    /// (``isEndedDelegatedCoordinator(_:)``).
    static func acceptsSharedChatPrompts(_ agent: AgentRecord) -> Bool {
        agent.status != .closed && !isEndedDelegatedCoordinator(agent)
    }

    /// Whether a message from `senderID` is a coordinator message: the root
    /// coordinator's (`nil`), or that of the active delegated coordinator of
    /// `rootSessionID`.
    func sendsAsCoordinator(senderID: String?, rootSessionID: String) -> Bool {
        guard let senderID else {
            return true
        }
        return activeDelegatedCoordinator(rootSessionID: rootSessionID)?.id == senderID
    }

    /// The ID of the active delegated coordinator of `rootSessionID` when
    /// `senderID` is one of its sub-agents (the agents it created, whose
    /// ``AgentRecord/parentAgentID`` is its ID); otherwise `nil`: the root's own
    /// agents, the delegated coordinator itself, and every agent once the
    /// delegate is closed or failed. They all keep the root as coordinator.
    func delegatedCoordinatorID(
        supervising senderID: String?,
        rootSessionID: String
    ) -> String? {
        guard let senderID,
              let parentAgentID = agents[senderID]?.parentAgentID,
              let coordinator = activeDelegatedCoordinator(rootSessionID: rootSessionID),
              coordinator.id == parentAgentID else {
            return nil
        }
        return coordinator.id
    }
}
