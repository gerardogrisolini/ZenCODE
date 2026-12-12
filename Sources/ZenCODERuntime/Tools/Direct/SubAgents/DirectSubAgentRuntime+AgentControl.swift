//
//  DirectSubAgentRuntime+AgentControl.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Listing, waiting for, closing, and interrupting delegated agents, plus the
//  task-attempt bookkeeping shared by those commands.
//

import Foundation
import ToolCore

extension DirectSubAgentRuntime {
    public func listAgents(arguments: [String: JSONValue]) -> String {
        var snapshots = snapshots()
        if let status = Self.firstString(["status"], in: arguments)
            .flatMap({ Status(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }) {
            snapshots = snapshots.filter { $0.status == status }
        }
        return Self.renderSnapshots(snapshots)
    }

    public func getAgents(arguments: [String: JSONValue]) -> String {
        let targets = resolveInspectableAgents(arguments: arguments)
        return Self.renderSnapshots(targets, includeLatestOutput: true)
    }

    func validateOpenMessageTargets(_ targetIDs: [String]) async throws {
        for agentID in targetIDs {
            guard let agent = agents[agentID] else {
                throw DirectSubAgentRuntimeError.agentNotFound(agentID)
            }
            guard agent.status != .closed else {
                throw DirectSubAgentRuntimeError.agentClosed(agent.name)
            }
            guard !Self.isEndedDelegatedCoordinator(agent) else {
                throw Self.endedDelegatedCoordinatorDenial(agent)
            }
            guard await canReceiveMessages(agent) else {
                throw SessionTaskOrchestratorError.permissionDenied(
                    "This delegated sub-agent's task attempt is no longer active "
                        + "and it is not eligible for standby (the graph may be "
                        + "terminal, the task may have been retried, or the standby "
                        + "budget may be exhausted). Use tasks.retry and "
                        + "a canonical agent.create item containing `taskID` to begin a new attempt."
                )
            }
        }
    }

    /// True for a delegated coordinator that failed: its failure ends its
    /// role, closing its sub-agents and shutting its backend down, so unlike
    /// an ordinary agent without a task it cannot be reactivated by a message.
    static func isEndedDelegatedCoordinator(_ agent: AgentRecord) -> Bool {
        agent.isDelegatedCoordinator && agent.status == .failed
    }

    /// The denial for a message or prompt addressed to the failed delegated
    /// coordinator `agent` (see ``isEndedDelegatedCoordinator(_:)``).
    static func endedDelegatedCoordinatorDenial(_ agent: AgentRecord) -> SessionTaskOrchestratorError {
        .permissionDenied(
            "Delegated coordinator '\(agent.name)' (\(agent.id)) failed and its role ended, "
                + "so it cannot be reactivated. Coordination of the task graph is back with "
                + "its root session: create a new delegated coordinator with agent.create "
                + "coordinator: true if needed."
        )
    }

    func hasActiveTaskAttempt(_ agent: AgentRecord) async -> Bool {
        guard agent.taskID != nil else {
            return true
        }
        guard let taskID = agent.taskID,
              let attemptID = agent.taskAttemptID,
              let taskOrchestrator else {
            return false
        }
        guard let scope = await taskOrchestrator.executionScope(for: agent.sessionID),
              scope.rootSessionID == agent.rootSessionID,
              scope.taskID == taskID,
              scope.attemptID == attemptID else {
            return false
        }

        // The attempt id alone is not enough: the scope and assignee must
        // still identify this exact task-bound agent.
        guard let task = try? await taskOrchestrator.task(
            sessionID: agent.rootSessionID,
            taskID: taskID,
            graphID: scope.graphID
        ) else {
            return false
        }
        return task.task.activeAttemptID == attemptID
            && task.task.activeAttempt?.status.isActive == true
            && task.task.activeAttempt?.agentID == agent.id
    }

    func finishTaskBoundAttemptWork(
        for agentID: String,
        error: String?,
        discardingPendingPrompts: Bool = true
    ) {
        mutateAgent(
            agentID,
            where: { $0.taskID != nil && $0.status != .closed }
        ) { agent in
            if discardingPendingPrompts {
                agent.pendingPrompts.removeAll()
                agent.pendingOperatorReplyFlags.removeAll()
            }
            // `runTask` is deliberately left untouched: the work loop owns it and
            // clears it when it exits. Clearing it here while the loop is still in
            // flight would let a concurrent `queuePrompt` pass the
            // `startAgentIfNeeded` guard and start a second parallel loop.
            agent.status = .idle
            agent.resetActivityState()
            if error != nil {
                agent.latestContentPreview = nil
            }
            agent.latestError = error
            agent.updatedAt = .now
        }
    }

    func discardInactiveTaskAttemptWork(for agentID: String) {
        finishTaskBoundAttemptWork(
            for: agentID,
            error: "Task attempt is no longer active."
        )
    }

    /// Polls until the targeted agents finish or the timeout elapses.
    ///
    /// When `roomID` is provided, the wait also returns early as soon as the
    /// calling participant's live-chat mailbox holds a message from someone
    /// else. The mailbox is only probed, never drained: the caller's executor
    /// delivers the batch inline in this same tool result. A nil `roomID`
    /// keeps the original completion/timeout-only behaviour.
    ///
    /// `actingAgentID` is the delegated coordinator whose `agent.wait` the
    /// borrowed surface forwards. The calling participant is then that agent,
    /// and the wait considers only the sub-agents it created
    /// (``delegatedSubAgents(of:)``): an identifier naming any other agent,
    /// the coordinator itself included, is ignored here, after
    /// ``executeBorrowedSubAgentTool(senderID:rootSessionID:toolCall:)`` has
    /// already refused it as `agent.close` does.
    public func waitForAgents(
        arguments: [String: JSONValue],
        roomID: String? = nil,
        actingAgentID: String? = nil
    ) async -> String {
        let requestedTimeout = Self.firstNumber(
            ["timeoutSeconds", "timeout_seconds", "timeout"],
            in: arguments
        ) ?? 90
        // Clamp before converting: a finite value such as 1e100 would trap in
        // `Int(_)`, while the bounded value is always representable.
        let timeoutSeconds = Int(min(max(requestedTimeout, 1), 900))
        let pollInterval = min(
            max(Self.firstNumber(["pollIntervalSeconds", "poll_interval_seconds", "pollInterval"], in: arguments) ?? 1, 0.2),
            5
        )
        let deadline = Date().addingTimeInterval(TimeInterval(timeoutSeconds))
        let targetIDs = if let actingAgentID {
            Self.waitTargetIDs(arguments: arguments, in: delegatedSubAgents(of: actingAgentID))
        } else {
            resolveWaitTargetIDs(arguments: arguments)
        }
        guard !targetIDs.isEmpty else {
            return "No active delegated sub-agents."
        }
        let mailboxParticipantID = roomID.map {
            AgentSharedChat.mailboxParticipantID(
                senderID: actingAgentID ?? sharedChatSenderID,
                roomID: $0
            )
        }
        // Watch the mailbox before the first probe below, so a message that
        // arrives between a probe and the wait still wakes it.
        let deliveryObservation = mailboxParticipantID.map {
            observeSharedChatDeliveries(to: $0)
        }
        defer {
            if let deliveryObservation {
                sharedChat.deliverySignal.cancel(deliveryObservation)
            }
        }

        while true {
            // Read together with the state checked below: a change that lands
            // during the mailbox probe makes the wait return at once.
            let wakeGeneration = currentWakeGeneration
            let currentSnapshots = snapshots(for: targetIDs)
            let hasPendingWork = currentSnapshots.contains { $0.pending }
            if !hasPendingWork {
                return Self.renderSnapshots(currentSnapshots, includeLatestOutput: true)
            }
            if Date() >= deadline {
                return "Timed out waiting for delegated sub-agents.\n"
                    + Self.renderSnapshots(currentSnapshots, includeLatestOutput: true)
            }
            if let roomID, let mailboxParticipantID,
               await sharedChat.hasPendingMessages(
                   roomID: roomID,
                   participantID: mailboxParticipantID
               ) {
                // Re-read after the await: agent state may have changed.
                return Self.liveChatMessagesWaitingNotice + "\n"
                    + Self.renderSnapshots(snapshots(for: targetIDs), includeLatestOutput: true)
            }

            do {
                // Polling stays the fallback: a change of an agent's lifecycle
                // or a message for the watched mailbox wakes the wait earlier.
                try await waitForWake(after: wakeGeneration, upTo: .seconds(pollInterval))
            } catch {
                // Cooperative cancellation: `try?` would swallow the
                // CancellationError and busy-loop on the immediately-returning
                // sleep until the deadline, monopolizing this actor. Stop polling
                // promptly and report the current snapshots.
                return "Cancelled waiting for delegated sub-agents.\n"
                    + Self.renderSnapshots(currentSnapshots, includeLatestOutput: true)
            }
        }
    }

    static let liveChatMessagesWaitingNotice =
        "Live chat messages are waiting for you; reply with agent.message, then call agent.wait again."

    @discardableResult
    public func closeAgent(id: String) async -> Bool {
        guard agents[id] != nil else { return false }
        do {
            _ = try await closeAgent(arguments: ["id": .string(id)])
            return true
        } catch {
            mutateAgent(id) { agent in
                agent.latestError = "Unable to close delegated task attempt: \(error.localizedDescription)"
                agent.updatedAt = .now
            }
            return false
        }
    }

    @discardableResult
    public func closeAgentAssigned(
        to taskID: String,
        rootSessionID: String
    ) async -> Bool {
        guard let agent = latestOpenAgentAssigned(
            to: taskID,
            rootSessionID: rootSessionID,
            in: agents
        ) else {
            return false
        }
        return await closeAgent(id: agent.id)
    }

    /// The most recent agent of `registry` assigned to `taskID` in
    /// `rootSessionID` that is still working (pending) or in standby.
    func latestOpenAgentAssigned(
        to taskID: String,
        rootSessionID: String,
        in registry: [String: AgentRecord]
    ) -> AgentRecord? {
        registry.values
            .filter { agent in
                agent.rootSessionID == rootSessionID
                    && agent.taskID == taskID
                    && (agent.status.isPending || agent.status == .standby)
            }
            .max(by: { $0.createdAt < $1.createdAt })
    }

    /// `agent.close` forwarded by the delegated coordinator `coordinator`,
    /// which closes only the sub-agents it created
    /// (``delegatedSubAgents(of:)``), each with ``closeAgent(arguments:)``,
    /// whose output it returns and whose error it throws (a task attempt that
    /// cannot be cancelled is reported once the sub-agent is closed):
    /// - when `rawArguments` hold only `taskID` (or `task_id`), its most
    ///   recent pending or standby sub-agent assigned to that task, as
    ///   ``closeAgentAssigned(to:rootSessionID:)`` does for the root; without
    ///   one it reports that nothing was closed, without an error;
    /// - when `arguments` name an agent, that sub-agent: an agent it did not
    ///   create, itself included, is refused with an `invalidArgument`
    ///   (``delegatedSubAgentID(matching:coordinator:toolName:)``), and an
    ///   unknown one with `agentNotFound`;
    /// - otherwise its only sub-agent that is not closed; with none or more
    ///   than one the target is ambiguous and `missingArgument("id")` is
    ///   thrown, as for the root.
    func closeDelegatedSubAgent(
        arguments: [String: JSONValue],
        rawArguments: [String: JSONValue],
        coordinator: AgentRecord
    ) async throws -> String {
        let targetID: String?
        if let taskID = Self.taskIDOnlyCloseRequest(rawArguments) {
            guard let agent = latestOpenAgentAssigned(
                to: taskID,
                rootSessionID: coordinator.rootSessionID,
                in: delegatedSubAgents(of: coordinator.id)
            ) else {
                return "No pending or standby sub-agent of yours is assigned to task '\(taskID)': "
                    + "nothing to close."
            }
            targetID = agent.id
        } else if let identifier = Self.requestedAgentIdentifiers(from: arguments).first {
            guard let id = try delegatedSubAgentID(
                matching: identifier,
                coordinator: coordinator,
                toolName: "agent.close"
            ) else {
                throw DirectSubAgentRuntimeError.agentNotFound(identifier)
            }
            targetID = id
        } else {
            let openSubAgents = delegatedSubAgents(of: coordinator.id).values
                .filter { $0.status != .closed }
            targetID = openSubAgents.count == 1 ? openSubAgents.first?.id : nil
        }
        guard let targetID else {
            throw DirectSubAgentRuntimeError.missingArgument("id")
        }
        return try await closeAgent(arguments: ["id": .string(targetID)])
    }

    /// The task ID of an `agent.close` whose raw arguments hold only `taskID`
    /// or `task_id` (or both), with a non-blank value; `nil` otherwise.
    static func taskIDOnlyCloseRequest(_ rawArguments: [String: JSONValue]) -> String? {
        let taskIDKeys: Set<String> = ["taskID", "task_id"]
        guard !rawArguments.isEmpty,
              Set(rawArguments.keys).isSubset(of: taskIDKeys) else {
            return nil
        }
        return firstString(["taskID", "task_id"], in: rawArguments)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfBlank
    }

    @discardableResult
    public func interruptAgents(rootSessionID: String) async -> Int {
        // The standby lifecycle is scoped to this root session: stop watching
        // its graph before the agents are torn down so no observer or reaper
        // outlives the session it was started for.
        removeGraphObserver(rootSessionID: rootSessionID)
        let targetIDs = agents.values
            .filter { $0.rootSessionID == rootSessionID && $0.status != .closed }
            .map(\.id)
        // Every agent stops in this one actor turn, the delegated coordinator
        // included: once it is closed it can create no further sub-agent (the
        // forwarded `agent.create` re-checks it), so the agents stopped here
        // are all of its sub-agents.
        var interruptions: [(
            agent: AgentRecord,
            isStandby: Bool,
            runTask: Task<Void, Never>?,
            releasedReservation: (rootSessionID: String, reservationID: UUID)?,
            endsCoordination: Bool
        )] = []
        for id in targetIDs {
            guard let interruption = mutateAgent(id, { agent in
                let isStandby = isStandbyResident(agent)
                let runTask = agent.revokeWorkLoop()
                agent.pendingPrompts.removeAll()
                agent.pendingOperatorReplyFlags.removeAll()
                agent.pendingRelease = false
                agent.status = .closed
                agent.latestError = "Delegated execution interrupted with its root session."
                agent.prepareForTerminalRetention()
                agent.updatedAt = .now
                let endsCoordination = takeOverCoordinationEnd(of: &agent)
                let releasedReservation = takeTasklessDelegationReservation(from: &agent)
                return (
                    agent: agent,
                    isStandby: isStandby,
                    runTask: runTask,
                    releasedReservation: releasedReservation,
                    endsCoordination: endsCoordination
                )
            }) else {
                continue
            }
            interruptions.append(interruption)
        }

        // The delegated coordinator stops working at once, but ends last, as
        // on every exit: its sub-agents end while its backend still runs, its
        // backend shuts down after theirs, and its session is unregistered
        // only after its own backend.
        for interruption in interruptions where interruption.agent.isDelegatedCoordinator {
            interruption.runTask?.cancel()
        }
        let orderedInterruptions = interruptions.filter { !$0.agent.isDelegatedCoordinator }
            + interruptions.filter(\.agent.isDelegatedCoordinator)
        for interruption in orderedInterruptions {
            let agent = interruption.agent
            if let taskID = agent.taskID,
               let attemptID = agent.taskAttemptID,
               let taskOrchestrator {
                // A standby resident has no active attempt left to interrupt:
                // its attempt completed before it entered standby.
                if !interruption.isStandby {
                    do {
                        _ = try await taskOrchestrator.interruptAttempt(
                            sessionID: rootSessionID,
                            taskID: taskID,
                            attemptID: attemptID,
                            reason: "Root session closed during delegated execution."
                        )
                    } catch {
                        // Annotates the current record: a close or prune during the await is kept.
                        mutateAgent(agent.id) { current in
                            current.latestError = "Delegated execution interrupted with its root session.\nUnable to interrupt task attempt: \(error.localizedDescription)"
                            current.updatedAt = .now
                        }
                    }
                }
                await taskOrchestrator.unregisterExecutionScope(
                    executionSessionID: agent.sessionID
                )
            }
            interruption.runTask?.cancel()
            await endBackendAndSession(of: agent, endsCoordination: interruption.endsCoordination)
            await releaseTasklessDelegationReservation(interruption.releasedReservation)
        }
        // A delegated coordinator whose end another exit took over (it failed
        // just before): the root session ends only once that end is complete.
        for interruption in interruptions
        where interruption.agent.isDelegatedCoordinator && !interruption.endsCoordination {
            _ = await awaitDelegatedCoordinationEnd(of: interruption.agent.id)
        }
        stopStandbyReaperIfIdle()
        pruneTerminalAgentRecords()
        return targetIDs.count
    }

    public func closeAgent(arguments: [String: JSONValue]) async throws -> String {
        guard let id = try resolveCloseTargetID(arguments: arguments),
              let closing = mutateAgent(id, { agent in
                  let task = agent.revokeWorkLoop()
                  agent.pendingPrompts.removeAll()
                  agent.pendingOperatorReplyFlags.removeAll()
                  agent.pendingRelease = false
                  agent.status = .closed
                  agent.latestError = nil
                  agent.prepareForTerminalRetention()
                  agent.updatedAt = .now
                  // Decided once, with the status change: whether this close
                  // ends the role of a delegated coordinator, or another exit
                  // (its failure or cancellation) already took that end over.
                  let endsCoordination = takeOverCoordinationEnd(of: &agent)
                  let releasedReservation = takeTasklessDelegationReservation(from: &agent)
                  return (
                      agent: agent,
                      task: task,
                      releasedReservation: releasedReservation,
                      endsCoordination: endsCoordination
                  )
              }) else {
            throw DirectSubAgentRuntimeError.missingArgument("id")
        }
        defer { pruneTerminalAgentRecords() }

        let agent = closing.agent
        var taskCancellationError: (any Error)?
        if let taskID = agent.taskID,
           let attemptID = agent.taskAttemptID,
           let taskOrchestrator {
            do {
                _ = try await taskOrchestrator.cancelAttempt(
                    sessionID: agent.rootSessionID,
                    taskID: taskID,
                    attemptID: attemptID,
                    reason: "Delegated sub-agent closed."
                )
            } catch {
                taskCancellationError = error
                // Annotates the current record: a close or prune during the await is kept.
                mutateAgent(id) { current in
                    current.latestError = "Closed delegated sub-agent, but unable to cancel task attempt: \(error.localizedDescription)"
                    current.updatedAt = .now
                }
            }
            await taskOrchestrator.unregisterExecutionScope(
                executionSessionID: agent.sessionID
            )
        }
        closing.task?.cancel()
        let closedSubAgents = await endBackendAndSession(
            of: agent,
            endsCoordination: closing.endsCoordination
        )
        await releaseTasklessDelegationReservation(closing.releasedReservation)

        var coordinationEndText = ""
        if agent.isDelegatedCoordinator {
            if closing.endsCoordination {
                coordinationEndText = Self.delegatedCoordinationEndText(closedSubAgents: closedSubAgents)
            } else {
                // Another exit is ending its role: wait for that end, so that
                // when this call returns its sub-agents are closed and the root
                // session coordinates its task graph again.
                let endedSubAgents = await awaitDelegatedCoordinationEnd(of: agent.id)
                coordinationEndText = Self.earlierDelegatedCoordinationEndText(closedSubAgents: endedSubAgents)
            }
        }

        if let taskCancellationError {
            throw taskCancellationError
        }
        return "Closed delegated sub-agent.\n"
            + Self.renderSnapshots([snapshot(from: agent)], includeLatestOutput: true)
            + coordinationEndText
    }

    static let delegatedCoordinationEndedLine =
        "Delegated coordination ended: the root session coordinates its task graph again."

    /// The end of the `agent.close` output of a delegated coordinator whose
    /// role this close ended, closing `closedSubAgents`.
    static func delegatedCoordinationEndText(closedSubAgents: [AgentSnapshot]) -> String {
        var text = "\n" + delegatedCoordinationEndedLine
        if !closedSubAgents.isEmpty {
            text += "\nAlso closed the \(closedSubAgents.count) sub-agent(s) it created.\n"
                + renderSnapshots(closedSubAgents)
        }
        return text
    }

    /// The end of the `agent.close` output of a delegated coordinator whose
    /// role an earlier exit (its failure or cancellation) ended, closing
    /// `closedSubAgents`; `nil` when that end was still in progress as the
    /// close stopped waiting for it.
    static func earlierDelegatedCoordinationEndText(closedSubAgents: [AgentSnapshot]?) -> String {
        guard let closedSubAgents else {
            return "\nDelegated coordination is still ending: the coordinator stopped before this close "
                + "and its sub-agents are still being closed. The root session coordinates its task "
                + "graph again once that completes."
        }
        let text = "\n" + delegatedCoordinationEndedLine + "\nIts role had already ended when it stopped"
        guard !closedSubAgents.isEmpty else {
            return text + "."
        }
        return text + ", closing the \(closedSubAgents.count) sub-agent(s) it created.\n"
            + renderSnapshots(closedSubAgents)
    }

    // MARK: - End of an agent

    /// Takes over, for the exit whose synchronous write is stopping `agent`
    /// (closed, failed, cancelled, interrupted, shut down), the end of its
    /// role when `agent` is a delegated coordinator whose end no other exit
    /// took over yet: sets ``AgentRecord/coordinationEnding`` and records the
    /// end as in progress (``endingDelegatedCoordinatorIDs``). Returns whether
    /// this exit took it over and so owes ``endDelegatedCoordination(of:)``;
    /// `false` for any other agent.
    ///
    /// Each exit decides it once, in the write that stops the agent, so exits
    /// racing each other (a failure and an `agent.close`, a cancellation and
    /// the close that caused it) end the role exactly once.
    func takeOverCoordinationEnd(of agent: inout AgentRecord) -> Bool {
        guard agent.isDelegatedCoordinator, !agent.coordinationEnding else {
            return false
        }
        agent.coordinationEnding = true
        endingDelegatedCoordinatorIDs.insert(agent.id)
        return true
    }

    /// Releases what is keyed by the stopped `agent`, then shuts its backend
    /// down: its seat in the shared chat; its recall state, keyed by its own
    /// session id (delegated turns receive automatic recall, and the runtime
    /// recreates sub-agents freely, so a new one must not inherit a paused
    /// recall budget from the incarnation it replaces); and the borrowed
    /// `agent.*` surface.
    func shutDownBackend(of agent: AgentRecord) async {
        await sharedChat.unregisterParticipant(id: agent.id, roomID: agent.rootSessionID)
        await MemoryTurnCoordinator.shared.discard(sessionID: agent.sessionID)
        await agent.backend.updateBorrowedSubAgentToolExecutor(nil)
        await agent.backend.shutdown()
    }

    /// Ends the backend and the session of the stopped `agent`, the last step
    /// of every exit once its task attempt is settled:
    /// - a delegated coordinator whose end this exit took over
    ///   (`endsCoordination`, from ``takeOverCoordinationEnd(of:)``) ends its
    ///   role (``endDelegatedCoordination(of:)``), returning the sub-agents
    ///   that closed;
    /// - a delegated coordinator whose end another exit took over is left to
    ///   that exit;
    /// - any other agent shuts its backend down, and only then is its session
    ///   unregistered: a child without a task is registered as delegated for
    ///   the life of its backend.
    @discardableResult
    func endBackendAndSession(
        of agent: AgentRecord,
        endsCoordination: Bool
    ) async -> [AgentSnapshot] {
        if agent.isDelegatedCoordinator {
            guard endsCoordination else {
                return []
            }
            return await endDelegatedCoordination(of: agent)
        }
        await shutDownBackend(of: agent)
        if let taskOrchestrator {
            await taskOrchestrator.unregisterDelegatedSession(
                executionSessionID: agent.sessionID
            )
        }
        return []
    }

    /// Ends the role of the delegated coordinator `coordinator`, stopped
    /// (closed or failed) by the exit that took that end over
    /// (``takeOverCoordinationEnd(of:)``), its only caller:
    /// 1. closes, as `agent.close` does, every sub-agent it created that is
    ///    not closed yet (working, queued, idle, or in standby; an active task
    ///    attempt is cancelled). Its backend still runs, but being stopped it
    ///    creates no further sub-agent: the forwarded `agent.create`
    ///    re-checks it;
    /// 2. shuts its backend down (``shutDownBackend(of:)``);
    /// 3. unregisters its session, which also removes its reservation: the
    ///    root session owns its task graph and creates sub-agents again. Only
    ///    now, as an unregistered session whose backend were still alive could
    ///    open a private task graph;
    /// 4. completes the end (``completeDelegatedCoordinationEnd(of:closedSubAgents:)``),
    ///    waking the exits that wait for it.
    ///
    /// Returns the snapshots of the sub-agents it closed, in creation order.
    /// Does nothing unless the end of `coordinator` is in progress: neither
    /// while it is the active coordinator, nor once its end is complete.
    @discardableResult
    func endDelegatedCoordination(of coordinator: AgentRecord) async -> [AgentSnapshot] {
        guard coordinator.isDelegatedCoordinator,
              endingDelegatedCoordinatorIDs.contains(coordinator.id) else {
            return []
        }
        // Re-reading the registry each time skips the sub-agents closed
        // meanwhile by another path.
        var visitedIDs: Set<String> = []
        var closed: [AgentSnapshot] = []
        while let subAgent = delegatedSubAgents(of: coordinator.id).values
            .filter({ $0.status != .closed && !visitedIDs.contains($0.id) })
            .min(by: Self.agentSortOrder) {
            visitedIDs.insert(subAgent.id)
            await closeAgent(id: subAgent.id)
            var closedRecord = agents[subAgent.id] ?? subAgent
            if agents[subAgent.id] == nil {
                // Already pruned from the bounded terminal history.
                closedRecord.status = .closed
            }
            closed.append(snapshot(from: closedRecord))
        }
        await shutDownBackend(of: coordinator)
        if let taskOrchestrator {
            await taskOrchestrator.unregisterDelegatedSession(
                executionSessionID: coordinator.sessionID
            )
        }
        completeDelegatedCoordinationEnd(of: coordinator.id, closedSubAgents: closed)
        return closed
    }

    /// Records the end of the role of the delegated coordinator
    /// `coordinatorID` as complete, with the sub-agents it closed, and wakes
    /// the exits waiting for it (``awaitDelegatedCoordinationEnd(of:)``).
    func completeDelegatedCoordinationEnd(
        of coordinatorID: String,
        closedSubAgents: [AgentSnapshot]
    ) {
        mutateAgent(coordinatorID) { $0.coordinationEndClosedSubAgents = closedSubAgents }
        endingDelegatedCoordinatorIDs.remove(coordinatorID)
        signalWakeWaiters()
    }

    /// The longest an exit waits for the end of a delegated coordinator's
    /// role that another exit took over. A safety net only: the completion of
    /// that end wakes the wait.
    static let delegatedCoordinationEndTimeout: Duration = .seconds(60)

    /// Waits until the end of the role of the delegated coordinator
    /// `coordinatorID`, which another exit took over, is complete. The wait
    /// suspends without holding the actor, so that exit keeps progressing.
    ///
    /// Returns the sub-agents that end closed (none once the record is gone),
    /// at once when no end of it is in progress, or `nil` when
    /// ``delegatedCoordinationEndTimeout`` elapsed or the wait was cancelled
    /// before the end completed.
    func awaitDelegatedCoordinationEnd(of coordinatorID: String) async -> [AgentSnapshot]? {
        let clock = ContinuousClock()
        let deadline = clock.now + Self.delegatedCoordinationEndTimeout
        while true {
            // Read together with the state checked below: a completion that
            // lands during the wait makes it return at once.
            let wakeGeneration = currentWakeGeneration
            guard endingDelegatedCoordinatorIDs.contains(coordinatorID) else {
                return agents[coordinatorID]?.coordinationEndClosedSubAgents ?? []
            }
            let now = clock.now
            guard now < deadline else {
                return nil
            }
            do {
                try await waitForWake(after: wakeGeneration, upTo: now.duration(to: deadline))
            } catch {
                return nil
            }
        }
    }
}
