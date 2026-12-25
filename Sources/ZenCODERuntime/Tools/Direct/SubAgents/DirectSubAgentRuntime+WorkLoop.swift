//
//  DirectSubAgentRuntime+WorkLoop.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation

extension DirectSubAgentRuntime {
    /// The authorization level for an upcoming agent turn.
    enum TurnAuthorization: Sendable {
        /// The agent has an active task attempt: normal tracked turn.
        case attempt
        /// The agent's attempt is completed but it is standby-eligible:
        /// conversational turn that does NOT mutate the task graph.
        case standby
        /// The agent is neither active nor standby-eligible: stale message.
        case denied
    }

    /// Queues `prompt` for the agent, whose work loop starts if it is not
    /// running. `origin` only tells the stream event handler what the turn
    /// answers (``DirectSubAgentStreamEvent/TurnPrompt``).
    public func queuePrompt(
        _ prompt: String,
        for agentID: String,
        repliesToOperator: Bool = false,
        origin: PromptOrigin = .direct
    ) throws {
        guard let agent = agents[agentID] else {
            throw DirectSubAgentRuntimeError.agentNotFound(agentID)
        }
        guard agent.status != .closed else {
            throw DirectSubAgentRuntimeError.agentClosed(agent.name)
        }
        // A failed delegated coordinator's role ended with its backend.
        guard !Self.isEndedDelegatedCoordinator(agent) else {
            throw Self.endedDelegatedCoordinatorDenial(agent)
        }

        mutateAgent(agentID) { agent in
            agent.pendingPrompts.append(PendingPrompt(
                text: prompt,
                origin: origin,
                repliesToOperator: repliesToOperator
            ))
            agent.latestError = nil
            if agent.status != .running {
                agent.status = .queued
            }
            agent.updatedAt = .now
        }
        startAgentIfNeeded(agentID: agentID)
    }

    public func startAgentIfNeeded(agentID: String) {
        guard let agent = agents[agentID],
              agent.runTask == nil else {
            return
        }

        claimWorkLoop(
            agentID: agentID,
            runTask: Task(name: "Direct sub-agent work loop") {
                await self.runAgentLoop(agentID: agentID)
            }
        )
    }

    /// Records `runTask` as the agent's work-loop ownership token. Only
    /// ``startAgentIfNeeded(agentID:)`` claims it, and only while no loop
    /// holds it.
    private func claimWorkLoop(agentID: String, runTask: Task<Void, Never>) {
        mutateAgent(agentID) { $0.runTask = runTask }
    }

    /// Releases the work-loop ownership token when the loop exits.
    ///
    /// `runTask` is the single-loop guard read by ``startAgentIfNeeded(agentID:)``.
    /// Only the loop itself may clear it: if any other call site cleared it while
    /// the loop was still in flight, a concurrent ``queuePrompt(_:for:)`` would
    /// pass the guard and start a second parallel loop over the same pending
    /// queue. The loop's own exits release it through
    /// ``AgentRecord/releaseWorkLoop()``; closing an agent revokes it together
    /// with the cancellation of the loop through ``AgentRecord/revokeWorkLoop()``.
    ///
    /// `workLoop` is the token the exiting loop held: a failed task-bound agent
    /// releases it before its loop exits, and another loop may hold it by then.
    ///
    /// A prompt queued while the exiting loop was still ending its last turn
    /// found the token taken. It starts here, on a new loop: the task of the
    /// old one may be cancelled.
    func releaseWorkLoopOwnership(agentID: String, heldBy workLoop: Task<Void, Never>?) {
        mutateAgent(agentID, where: { $0.runTask != nil && $0.runTask == workLoop }) {
            $0.releaseWorkLoop()
        }
        if agents[agentID]?.pendingPrompts.isEmpty == false {
            startAgentIfNeeded(agentID: agentID)
        }
    }

    public func runAgentLoop(agentID: String) async {
        // Every exit path releases the ownership token, including the standby,
        // discard, failure and cancellation paths, so the next `queuePrompt`
        // starts exactly one new loop.
        //
        // The same exit paths re-arm the shared-chat drain: no turn of this
        // agent is in flight any more, so messages that the drain deliberately
        // left in the mailbox for inline delivery must now become a queued
        // prompt. `nextWork(for:)` covers the empty-queue exit; this covers
        // every other exit (denied authorization, failure, cancellation).
        let workLoop = agents[agentID]?.runTask
        defer {
            releaseWorkLoopOwnership(agentID: agentID, heldBy: workLoop)
            rearmSharedChatDrain(for: agentID)
        }
        while true {
            guard let work = nextWork(for: agentID) else {
                return
            }

            let authorization = await authorizeTurn(agentID: agentID)
            guard authorization != .denied else {
                // A stale queued message must not revive a finished, failed,
                // or retried task attempt, nor an expired standby agent.
                discardInactiveTaskAttemptWork(for: agentID)
                return
            }
            await presentTurnStarted(work, agentID: agentID)
            do {
                try requireTurnNotCancelled(agentID: agentID)
                // In a `defer`, as in `AgentCoreBackend.sendPrompt`, which sub-agent
                // backends do not go through.
                defer { UsageStatisticsRecorder.current.scheduleFlush() }
                // Delegated turns get automatic recall as well. The workspace
                // is read from the agent's own session snapshot, so a sub-agent
                // working in a different directory recalls from that
                // workspace's graph rather than the coordinator's, as its
                // memory tools do, whatever its role. The main model reads and
                // writes durable memory explicitly through the `memory.*`
                // tools — there is no automatic
                // extraction and no second LLM call after any turn.
                let memoryBlock: String?
                if let workspaceRootURL = await work.backend
                    .snapshotSession(id: work.sessionID)
                    .map({ URL(fileURLWithPath: $0.workingDirectoryPath) }) {
                    memoryBlock = await MemoryTurnCoordinator.shared.memoryBlock(
                        sessionID: work.sessionID,
                        graphTarget: .workspace(workspaceRootURL.standardizedFileURL),
                        prompt: work.prompt,
                        // Only the entries the agent's own profile wrote.
                        author: agents[agentID]?.profileName
                    )
                } else {
                    // No snapshot means no resolvable workspace graph, so the
                    // turn simply runs without a block.
                    memoryBlock = nil
                }
                try requireTurnNotCancelled(agentID: agentID)
                // A delegated turn is not the operator's turn: the Task that
                // runs it inherits task-locals from whoever created the agent,
                // so the per-turn instruction is reset explicitly, and the
                // agent's own identity replaces that of its creator.
                let response = try await AgentTurnInstructionContext.$currentTurnInstruction
                    .withValue(nil) {
                        try await MemoryTurnContext.$currentTurnMemoryBlock
                            .withValue(memoryBlock) {
                                try await DelegatedAgentContext.$agentID
                                    .withValue(agentID) {
                                        try await work.backend.sendPrompt(
                                            sessionID: work.sessionID,
                                            prompt: work.prompt,
                                            attachments: [],
                                            onEvent: { event in
                                                await self.recordEvent(event, agentID: agentID)
                                            }
                                        )
                                    }
                            }
                    }
                await recordCompletion(response, agentID: agentID, authorization: authorization)
                await presentTurnEnded(.completed, agentID: agentID)
                // The response won the race with a cancellation of its turn.
                // The task of this loop is cancelled all the same and can run
                // no other turn: the next one starts on a new loop.
                guard !Task.isCancelled else { return }
            } catch {
                // Whatever a backend throws once its turn is cancelled, the
                // turn has one outcome: cancelled.
                if agents[agentID]?.turnCancellationRequested == true {
                    await recordTurnCancellation(agentID: agentID)
                    await presentTurnEnded(.cancelled, agentID: agentID)
                } else if error is CancellationError {
                    await recordCancellation(agentID: agentID)
                } else {
                    await recordFailure(error, agentID: agentID)
                    await presentTurnEnded(.failed(error.localizedDescription), agentID: agentID)
                }
                return
            }
        }
    }

    public func nextWork(for agentID: String) -> AgentWork? {
        guard let agent = agents[agentID] else {
            return nil
        }
        guard agent.status != .closed else {
            mutateAgent(agentID) { $0.releaseWorkLoop() }
            return nil
        }
        guard !agent.pendingPrompts.isEmpty else {
            mutateAgent(agentID) { agent in
                agent.releaseWorkLoop()
                if agent.status != .failed && agent.status != .standby {
                    agent.status = .idle
                }
                agent.updatedAt = .now
            }
            // Backpressure may have stopped the shared-chat drain while the
            // pending queue was full, and the hold-back stops it entirely while
            // a turn is running. Now that the queue is empty and no turn is in
            // flight, re-arm the drain so messages parked in the bounded
            // mailbox are delivered.
            rearmSharedChatDrain(for: agentID)
            return nil
        }

        return mutateAgent(agentID) { agent in
            let prompt = agent.pendingPrompts.removeFirst()
            agent.isTurnInFlight = true
            agent.currentTurnRepliesToOperator = prompt.repliesToOperator
            agent.currentTurnSentOperatorMessage = false
            agent.status = .running
            agent.executionRevision &+= 1
            agent.resetActivityState()
            // Keep the previous turn's counters on screen until this turn reports
            // its own, then replace them wholesale.
            agent.shouldReplaceMetricsOnNextUpdate = true
            agent.latestContentPreview = nil
            agent.updatedAt = .now
            return AgentWork(
                backend: agent.backend,
                sessionID: agent.sessionID,
                prompt: prompt.text,
                origin: prompt.origin
            )
        }
    }

    public func recordTaskAttemptStarted(agentID: String) async -> Bool {
        guard let agent = agents[agentID] else {
            return false
        }
        guard agent.taskID != nil else {
            return true
        }
        guard let taskID = agent.taskID,
              let attemptID = agent.taskAttemptID,
              let taskOrchestrator else {
            return false
        }
        guard await hasActiveTaskAttempt(agent) else {
            return false
        }
        do {
            return try await taskOrchestrator.markAttemptRunning(
                sessionID: agent.rootSessionID,
                taskID: taskID,
                attemptID: attemptID
            )
        } catch {
            // Annotates the current record: a close or prune during the await is kept.
            mutateAgent(agentID, where: { $0.status != .closed }) { current in
                current.latestError = "Unable to mark task attempt running: \(error.localizedDescription)"
                current.updatedAt = .now
            }
            return false
        }
    }

    /// Determines whether an upcoming turn should proceed as a tracked task
    /// attempt, a conversational standby turn, or be denied entirely.
    func authorizeTurn(agentID: String) async -> TurnAuthorization {
        guard let agent = agents[agentID] else {
            return .denied
        }
        // Taskless agents always proceed as normal turns.
        guard agent.taskID != nil else {
            return .attempt
        }
        // If the task attempt is still active, mark it running and proceed.
        if await hasActiveTaskAttempt(agent) {
            return await recordTaskAttemptStarted(agentID: agentID) ? .attempt : .denied
        }
        // Attempt is completed: check if the agent is standby-eligible.
        return await isStandbyEligible(agent) ? .standby : .denied
    }

    /// What an exit's synchronous write hands over to the rest of the exit:
    /// the stopped record, the taskless reservation it took, and whether it
    /// took over the end of a delegated coordinator's role
    /// (``takeOverCoordinationEnd(of:)``).
    typealias StoppedAgent = (
        agent: AgentRecord,
        releasedReservation: (rootSessionID: String, reservationID: UUID)?,
        endsCoordination: Bool
    )

    public func recordFailure(
        _ error: Error,
        agentID: String
    ) async {
        guard let failure = mutateAgent(agentID, { agent -> StoppedAgent in
            agent.pendingPrompts.removeAll()
            agent.endTurn()
            let wasOpen = agent.status != .closed
            if wasOpen {
                agent.status = .failed
                agent.latestError = error.localizedDescription
                if agent.taskID == nil && !agent.isDelegatedCoordinator {
                    // Taskless conversational agents are intentionally retryable via
                    // `agent.message`; keep their backend session available. The
                    // loop keeps its token until it exits, so a retry queued
                    // meanwhile starts only once the end of this turn is told.
                    agent.resetActivityState()
                } else {
                    agent.releaseWorkLoop()
                    agent.prepareForTerminalRetention()
                }
            }
            agent.updatedAt = .now
            // Decided once, with the status change: only the failure that
            // stops an open delegated coordinator ends its role; the end of a
            // closed one belongs to the exit that closed it.
            let endsCoordination = wasOpen && takeOverCoordinationEnd(of: &agent)
            let releasedReservation = takeTasklessDelegationReservation(from: &agent)
            return (
                agent: agent,
                releasedReservation: releasedReservation,
                endsCoordination: endsCoordination
            )
        }) else {
            return
        }
        let agent = failure.agent
        if let taskID = agent.taskID,
           let attemptID = agent.taskAttemptID,
           let taskOrchestrator {
            do {
                _ = try await taskOrchestrator.failAttempt(
                    sessionID: agent.rootSessionID,
                    taskID: taskID,
                    attemptID: attemptID,
                    error: error.localizedDescription,
                    output: agent.latestOutput
                )
            } catch {
                // Annotates the current record: a close or prune during the await is kept.
                mutateAgent(agentID) { current in
                    current.latestError = "\(current.latestError ?? "Failed.")\nUnable to fail task attempt: \(error.localizedDescription)"
                    current.updatedAt = .now
                }
            }
            await taskOrchestrator.unregisterExecutionScope(
                executionSessionID: agent.sessionID
            )
        }
        guard agent.taskID != nil || agent.isDelegatedCoordinator else {
            // A failed agent without a task stays retryable through
            // `agent.message`: its backend and its delegated-session
            // registration stay until it is closed.
            await releaseTasklessDelegationReservation(failure.releasedReservation)
            return
        }
        // A failed task attempt cannot be resumed on this agent, and a failed
        // delegated coordinator is terminal as well: release the heavyweight
        // runtime while retaining a bounded inspection record. The
        // coordinator's role ends with it: its sub-agents close, then its
        // backend shuts down, then its session is unregistered. When the exit
        // that closed it took that end over, the end is left to that exit,
        // which also took its reservation: `releasedReservation` is then nil
        // and releasing it is a no-op.
        await endBackendAndSession(of: agent, endsCoordination: failure.endsCoordination)
        await releaseTasklessDelegationReservation(failure.releasedReservation)
        pruneTerminalAgentRecords()
    }

    public func recordCancellation(agentID: String) async {
        let stopped = mutateAgent(agentID) { agent -> StoppedAgent? in
            agent.pendingPrompts.removeAll()
            agent.releaseWorkLoop()
            agent.updatedAt = .now
            // An agent closed meanwhile was stopped by the exit that closed it
            // (`agent.close`, an interruption, a standby release), which also
            // settles its task attempt, shuts its backend down, and ends its
            // session: the cancellation of its work loop leaves nothing to do.
            guard agent.status != .closed else {
                return nil
            }
            agent.status = .closed
            agent.latestError = "Cancelled."
            agent.prepareForTerminalRetention()
            // Decided once, with the status change.
            let endsCoordination = takeOverCoordinationEnd(of: &agent)
            let releasedReservation = takeTasklessDelegationReservation(from: &agent)
            return (
                agent: agent,
                releasedReservation: releasedReservation,
                endsCoordination: endsCoordination
            )
        }
        guard let cancellation = stopped ?? nil else {
            return
        }
        let agent = cancellation.agent
        if let taskID = agent.taskID,
           let attemptID = agent.taskAttemptID,
           let taskOrchestrator {
            do {
                _ = try await taskOrchestrator.cancelAttempt(
                    sessionID: agent.rootSessionID,
                    taskID: taskID,
                    attemptID: attemptID,
                    reason: "Delegated sub-agent cancelled."
                )
            } catch {
                // Annotates the current record: a close or prune during the await is kept.
                mutateAgent(agentID) { current in
                    current.latestError = "\(current.latestError ?? "Cancelled.")\nUnable to cancel task attempt: \(error.localizedDescription)"
                    current.updatedAt = .now
                }
            }
            await taskOrchestrator.unregisterExecutionScope(
                executionSessionID: agent.sessionID
            )
        }
        // A delegated coordinator closes its sub-agents before its backend
        // shuts down, and its session is unregistered after it.
        await endBackendAndSession(of: agent, endsCoordination: cancellation.endsCoordination)
        await releaseTasklessDelegationReservation(cancellation.releasedReservation)
        pruneTerminalAgentRecords()
    }
}
