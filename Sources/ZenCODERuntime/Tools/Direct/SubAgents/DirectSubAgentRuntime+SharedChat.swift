//
//  DirectSubAgentRuntime+SharedChat.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore

extension DirectSubAgentRuntime {
    /// Delivers an `agent.message` request through the shared transient bus.
    /// The sender is derived from the executor that issued the tool call, not
    /// from a mutable request field, so child agents cannot impersonate peers.
    ///
    /// `to: "coordinator"` reaches the root coordinator, except for the
    /// sub-agents of the active delegated coordinator of `rootSessionID`: their
    /// coordinator is that delegate, so their message goes to it as a direct
    /// message (see ``sharedChatDestination(arguments:senderIDOverride:rootSessionID:)``).
    /// A reply the delegate sends to such a sub-agent by ID lands in the
    /// sub-agent's own mailbox, where `awaitReply` waits for it.
    func messageSharedChat(
        arguments: [String: JSONValue],
        rootSessionID: String,
        parentAllowedToolNames: Set<String>?,
        senderIDOverride: String? = nil
    ) async throws -> String {
        // Do not trim a model-provided String before the shared-chat actor has
        // applied its scalar/UTF-8 bound. `nilIfBlank` materialises a trimmed
        // copy and a single combining grapheme can be arbitrarily large.
        guard let text = Self.firstString(["message", "prompt", "input"], in: arguments) else {
            throw DirectSubAgentRuntimeError.missingArgument("message")
        }
        let roomID = AgentSharedChat.resolvedRoomID(
            sharedChatRootSessionID: sharedChatRootSessionID,
            sessionID: rootSessionID
        )
        let effectiveSenderID = senderIDOverride ?? sharedChatSenderID
        let awaitsReply = Self.firstBool(["awaitReply", "await_reply"], in: arguments) ?? false
        // Validate before sending so a rejected request never delivers.
        if awaitsReply, effectiveSenderID == nil {
            throw DirectSubAgentRuntimeError.invalidArgument(
                "awaitReply is only available to delegated sub-agents; the coordinator "
                    + "receives replies through agent.wait and inline live-chat delivery"
            )
        }
        let requestedReplyTimeout = Self.firstNumber(
            ["replyTimeoutSeconds", "reply_timeout_seconds"],
            in: arguments
        ) ?? Self.defaultSharedChatReplyTimeoutSeconds
        // Clamp before converting: a finite value such as 1e100 would trap in
        // `Int(_)`, while the bounded value is always representable.
        let replyTimeoutSeconds = Int(min(
            max(requestedReplyTimeout, 1),
            Self.maximumSharedChatReplyTimeoutSeconds
        ))
        if effectiveSenderID == nil {
            _ = try await sharedChat.registerCoordinator(roomID: roomID)
        }
        let senderID = AgentSharedChat.mailboxParticipantID(
            senderID: effectiveSenderID,
            roomID: roomID
        )

        // The resolved room is the root session the registry knows the agents
        // by, whether this runtime is the root's or a child's.
        let destination = try sharedChatDestination(
            arguments: arguments,
            senderIDOverride: effectiveSenderID,
            rootSessionID: roomID
        )
        let boundedText = AgentSharedChat.boundedMessageText(text)
        // Coordinator→direct follow-up: authorise the resolved agent targets up
        // front. The coordinator is the root, or the active delegated
        // coordinator of `rootSessionID`, which holds the role of the root for
        // its own sub-agents. The actual prompt queuing is handled by each
        // recipient's mailbox drain (its shared-chat wake-up callback), so there
        // is a single delivery channel and no inline/queued split: every
        // recipient — idle, running or standby — receives the message as a
        // serial turn in its own work loop, independent of any future tool call.
        if sendsAsCoordinator(senderID: effectiveSenderID, rootSessionID: roomID),
           case .direct(let identifiers) = destination {
            var seenAgentIDs = Set<String>()
            let requestedAgentIDs = identifiers
                .compactMap(agentID(matching:))
                .filter { seenAgentIDs.insert($0).inserted }
            if !requestedAgentIDs.isEmpty {
                try await validateOpenMessageTargets(requestedAgentIDs)
            }
        }
        let delivery = try await sharedChat.send(
            roomID: roomID,
            senderID: senderID,
            destination: destination,
            text: boundedText
        )
        sharedChatMessageAvailableHandler?(roomID)
        if let effectiveSenderID,
           delivery.recipients.contains(where: { $0.kind == .operator }) {
            mutateAgent(effectiveSenderID) { $0.currentTurnSentOperatorMessage = true }
        }
        // A display name is not an identity: any agent may be named
        // "operator" or "coordinator". Model-facing delivery output therefore
        // always includes the actor-owned kind and stable identifier, with the
        // display name only as an explicitly non-authoritative field.
        let recipients = AgentSharedChat.deliveryRecipientSummary(for: delivery.recipients)
        let deliveredText = "Delivered live message to \(recipients)."
        guard awaitsReply, let effectiveSenderID else {
            return deliveredText
        }
        let outcome = await awaitSharedChatReply(
            senderID: effectiveSenderID,
            roomID: roomID,
            timeoutSeconds: replyTimeoutSeconds
        )
        return deliveredText + "\n\n" + outcome
    }

    static let defaultSharedChatReplyTimeoutSeconds: Double = 600
    static let maximumSharedChatReplyTimeoutSeconds: Double = 900
    static let sharedChatReplyPollInterval: Duration = .milliseconds(500)

    /// Wakes this runtime's waits whenever a live message reaches the mailbox
    /// of `participantID`. Pass the returned token to
    /// `sharedChat.deliverySignal.cancel(_:)` when the wait ends.
    func observeSharedChatDeliveries(to participantID: String) -> UUID {
        sharedChat.deliverySignal.observe(participantID: participantID) { [weak self] in
            Task { await self?.signalWakeWaiters() }
        }
    }

    /// Keeps a delegated agent's `agent.message` tool call open until a live
    /// reply reaches its mailbox, so the agent's turn (a task attempt or a
    /// standby follow-up) stays open while it waits instead of ending.
    ///
    /// Draining here is the single destructive owner of the sender's mailbox:
    /// the sender is `.running` for the whole tool call, so
    /// ``drainSharedChatMailbox(for:)`` leaves the mailbox untouched, and the
    /// executor's inline delivery only runs after this result is returned.
    /// Messages left beyond one batch stay queued for that inline delivery.
    ///
    /// Liveness is evaluated once per iteration by
    /// ``sharedChatReplyLiveness(senderID:)``, whose final `.running` check is
    /// synchronous and is followed directly by the drain: no other await sits
    /// between them, so the mailbox is never drained for an agent whose turn
    /// was already finished (for example set `.idle` by
    /// `finishTaskBoundAttemptWork`).
    ///
    /// The wait never consumes standby turns: the budget is charged once, when
    /// the standby turn itself completes.
    ///
    /// `pollInterval` bounds each wait between two checks; it is a test seam
    /// and every caller keeps ``sharedChatReplyPollInterval``.
    func awaitSharedChatReply(
        senderID: String,
        roomID: String,
        timeoutSeconds: Int,
        pollInterval: Duration = DirectSubAgentRuntime.sharedChatReplyPollInterval
    ) async -> String {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(timeoutSeconds)
        // Watch the mailbox before the first drain below, so a reply that
        // arrives between a drain and the wait still wakes it.
        let deliveryObservation = observeSharedChatDeliveries(to: senderID)
        defer { sharedChat.deliverySignal.cancel(deliveryObservation) }
        while true {
            if Task.isCancelled {
                return Self.sharedChatReplyCancelledText
            }
            // Read together with the state checked below: a change that lands
            // during one of its awaits makes the wait return at once.
            let wakeGeneration = currentWakeGeneration
            switch await sharedChatReplyLiveness(senderID: senderID) {
            case .live:
                break
            case .senderStopped:
                return Self.sharedChatReplySenderStoppedText
            case .attemptClosed:
                return Self.sharedChatReplyAttemptInactiveText
            case .standbyEnded:
                return Self.sharedChatReplyStandbyEndedText
            }
            // Keep this drain immediately after the liveness check above.
            let messages = await sharedChat.drain(
                roomID: roomID,
                participantID: senderID,
                limit: AgentSharedChat.maximumMessagesPerInjectedPrompt
            )
            let replies = messages.filter { $0.sender.id != senderID }
            if !replies.isEmpty {
                return Self.awaitedSharedChatReplyBlock(replies)
            }
            let now = clock.now
            guard now < deadline else {
                return Self.sharedChatReplyTimeoutText(seconds: timeoutSeconds)
            }
            do {
                // Polling stays the fallback: a reply in the mailbox or a
                // change of an agent's lifecycle wakes the wait earlier.
                try await waitForWake(
                    after: wakeGeneration,
                    upTo: min(pollInterval, now.duration(to: deadline))
                )
            } catch {
                // Cancellation during the sleep only: nothing was drained in
                // this iteration, so pending messages stay in the mailbox for
                // the end-of-turn drain. A drain that already returned replies
                // is handed back to the turn above and never reaches this path.
                return Self.sharedChatReplyCancelledText
            }
        }
    }

    enum SharedChatReplyLiveness: Equatable {
        case live
        /// The agent is closed or failed.
        case senderStopped
        /// The task attempt is no longer active and the agent is not on a
        /// standby turn, or its turn already finished.
        case attemptClosed
        /// A standby turn whose standby eligibility ended (terminal graph,
        /// superseded attempt, pending release, failed/cancelled task, or
        /// exhausted budget).
        case standbyEnded
    }

    /// Single per-iteration liveness rule for an `awaitReply` wait: the sender
    /// is not closed/failed, its turn is still `.running`, and it either owns
    /// an active task attempt or is a standby resident that is still standby
    /// eligible. The standby idle timeout is ignored: an in-flight turn is not
    /// idle, the reaper never touches pending agents, and `standbySince` is
    /// refreshed when the standby turn completes.
    ///
    /// Agent state is re-read after every await. The returned `.live` is
    /// decided by a final synchronous read, so callers can drain right after.
    func sharedChatReplyLiveness(senderID: String) async -> SharedChatReplyLiveness {
        guard let sender = agents[senderID], Self.canAwaitSharedChatReply(sender) else {
            return .senderStopped
        }
        let isStandbyTurn: Bool
        if await hasActiveTaskAttempt(sender) {
            isStandbyTurn = false
        } else if let resident = agents[senderID], isStandbyResident(resident) {
            guard await isStandbyEligible(resident, ignoringIdleTimeout: true) else {
                return .standbyEnded
            }
            isStandbyTurn = true
        } else {
            return .attemptClosed
        }
        guard let current = agents[senderID], Self.canAwaitSharedChatReply(current) else {
            return .senderStopped
        }
        guard current.status == .running else {
            return isStandbyTurn ? .standbyEnded : .attemptClosed
        }
        if isStandbyTurn, current.pendingRelease || current.supersededByAttemptID != nil {
            return .standbyEnded
        }
        return .live
    }

    private static func canAwaitSharedChatReply(_ agent: AgentRecord) -> Bool {
        agent.status != .closed && agent.status != .failed
    }

    static let sharedChatReplyCancelledText =
        "Stopped waiting for a live reply: the wait was cancelled."
    static let sharedChatReplySenderStoppedText =
        "Stopped waiting for a live reply: this agent is closed or has failed."
    static let sharedChatReplyAttemptInactiveText =
        "Stopped waiting for a live reply: this task attempt closed and standby is not "
            + "available. Do not resume implementation; end your turn and report what is "
            + "still open."
    static let sharedChatReplyStandbyEndedText =
        "Stopped waiting for a live reply: this agent's standby ended (the task graph may be "
            + "terminal, the attempt superseded or released, or the standby budget exhausted). "
            + "End your turn; new work needs a new task attempt."

    static func sharedChatReplyTimeoutText(seconds: Int) -> String {
        "No live reply arrived within \(seconds) seconds. Do not proceed on assumptions: "
            + "call agent.message with awaitReply again to send a short reminder or, "
            + "if the blocker persists, end your attempt and report it as a blocker."
    }

    /// Public bridge used exclusively by the terminal input surface. It gives
    /// human input its own trusted transcript identity instead of conflating it
    /// with the coordinator LLM or creating a mailbox-owning participant.
    public func sendSharedChatMessage(
        text: String,
        destination: AgentSharedChat.Destination,
        rootSessionID: String,
        messageID: UUID = UUID()
    ) async throws -> AgentSharedChat.Delivery {
        let roomID = AgentSharedChat.resolvedRoomID(
            sharedChatRootSessionID: sharedChatRootSessionID,
            sessionID: rootSessionID
        )
        _ = try await sharedChat.registerCoordinator(roomID: roomID)
        let delivery = try await sharedChat.sendFromOperator(
            roomID: roomID,
            destination: destination,
            text: text,
            messageID: messageID
        )
        // Operator-originated terminal messages use the same room-wide wake-up
        // as agent.message deliveries. Without it the transcript can render in
        // the TUI while the coordinator mailbox remains asleep until the safety
        // poll, so an @coordinator message appears sent but starts no turn.
        sharedChatMessageAvailableHandler?(roomID)
        return delivery
    }

    public func updateSharedChatMessageAvailableHandler(
        _ handler: (@Sendable (String) -> Void)?
    ) {
        sharedChatMessageAvailableHandler = handler
    }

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
                    repliesToOperator: deliverable.contains { $0.sender.kind == .operator }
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
    private func sendsAsCoordinator(senderID: String?, rootSessionID: String) -> Bool {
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
