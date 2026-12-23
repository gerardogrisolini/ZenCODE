//
//  ChatSessionController+WorkflowOutcome.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

extension ChatSessionController {
    // MARK: - Workflows

    /// Projects the authoritative workflow pause after a `/goal` turn. New
    /// workflows never infer control state from prose. A finished or vanished
    /// graph clears the transient projection instead.
    func recordWorkflowTurnOutcome(
        graphID: String,
        coordinatorMessage: String?,
        token: UUID? = nil,
        turnSessionID: String? = nil,
        presenter turnPresenter: (any ChatSessionPresenter)? = nil
    ) async {
        let presenter = turnPresenter ?? effectivePresenter(for: nil)
        let turnSessionID = turnSessionID ?? sessionID
        guard commandState.activeWorkflow?.graphID == graphID else { return }
        let graph = await currentWorkflowGraph(sessionID: turnSessionID)
        guard sessionID == turnSessionID else { return }
        // `nil`: nothing recorded; `false`: recorded without arming; `true`: armed.
        let recorded: Bool? = stateStore.withLock { state in
            guard token == nil || state.activeTurnToken == token,
                  var workflow = state.commandState.activeWorkflow,
                  workflow.graphID == graphID else { return nil }
            guard let graph, graph.id == graphID else {
                state.commandState.activeWorkflow = nil
                return nil
            }
            let didArm = workflow.recordCoordinatorOutput(coordinatorMessage, graph: graph)
            state.commandState.activeWorkflow = workflow
            return didArm
        }
        guard let didArm = recorded, let graph else { return }
        let pendingTaskCount = Self.openTaskCount(in: graph)
        guard didArm else {
            await presenter.presentWorkflowNotice(
                .openWithoutQuestion(graphID: graph.id, pendingTaskCount: pendingTaskCount)
            )
            return
        }
        if graph.workflow?.state == .blocked {
            await presenter.presentWorkflowNotice(
                .blocked(graphID: graph.id, message: graph.workflow?.message ?? "")
            )
            return
        }
        await presenter.presentWorkflowNotice(
            .awaitingReply(graphID: graph.id, pendingTaskCount: pendingTaskCount)
        )
    }

    /// Handles a workflow turn that failed or was cancelled.
    ///
    /// Legacy empty graphs may be dropped; persisted workflow metadata retains
    /// the objective even before delegation. Structured pauses take precedence
    /// over the transient failure signal.
    func handleFailedWorkflowTurn(
        graphID: String,
        reason: String,
        token: UUID? = nil,
        turnSessionID: String? = nil,
        presenter turnPresenter: (any ChatSessionPresenter)? = nil
    ) async {
        let presenter = turnPresenter ?? effectivePresenter(for: nil)
        let turnSessionID = turnSessionID ?? sessionID
        let graph = await currentWorkflowGraph(sessionID: turnSessionID)
        guard isCurrentTurn(token, sessionID: turnSessionID) else { return }
        guard let graph, graph.id == graphID else {
            updateCommandStateIfCurrent(token, sessionID: turnSessionID) { state in
                if state.activeWorkflow?.graphID == graphID {
                    state.activeWorkflow = nil
                }
            }
            return
        }
        guard graph.workflow != nil || !graph.tasks.isEmpty else {
            _ = try? await runtime.removeTaskGraph(id: graphID, sessionID: turnSessionID)
            updateCommandStateIfCurrent(token, sessionID: turnSessionID) { state in
                if state.activeWorkflow?.graphID == graphID {
                    state.activeWorkflow = nil
                }
            }
            return
        }
        let didArm = updateCommandStateIfCurrent(token, sessionID: turnSessionID) { state in
            var workflow = state.activeWorkflow?.graphID == graphID
                ? state.activeWorkflow!
                : WorkflowCommandRuntimeState(goal: graph.workflow?.originalGoal ?? "", graphID: graphID)
            if !workflow.recordCoordinatorOutput(nil, graph: graph) {
                workflow.armForRecoverableFailure(reason: reason)
            }
            state.activeWorkflow = workflow
        }
        guard didArm else { return }
        await presenter.presentWorkflowNotice(
            .recoverableFailure(graphID: graphID, pendingTaskCount: Self.openTaskCount(in: graph))
        )
    }

    /// The session's current task graph when it is an unfinished workflow graph.
    func currentWorkflowGraph(sessionID: String) async -> TaskGraphSnapshot? {
        guard let graph = try? await runtime.taskGraphSnapshot(sessionID: sessionID, graphID: nil),
              graph.source.isWorkflow,
              !graph.state.isTerminal else {
            return nil
        }
        return graph
    }

    nonisolated static func openTaskCount(in graph: TaskGraphSnapshot) -> Int {
        graph.tasks.filter { $0.status != .completed && $0.status != .cancelled }.count
    }
}
