//
//  ZenCODEACPBridge+CommandNotices.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ZenCODERuntime

extension ZenCODEACPBridge {
    /// The ACP message of a command notice: the ACP wording where it differs
    /// from the shared text (``ChatSessionNoticeText``), else the shared text.
    static func acpText(
        for notice: ChatSessionNotice,
        context: ACPCommandNoticeContext
    ) -> String {
        switch notice {
        case let .operationFailed(description):
            return "ZenCODE: \(description)"
        case let .subAgentToolsRequired(command):
            return "ZenCODE: \(command) requires the sub-agent tools in this ACP session."
        // /plan
        case .planMissingGoal:
            return "ZenCODE: /plan requires a goal or one of: save, load, list, delete, status, approve, clear."
        case .planDiscussionBlocksMutation:
            return "ZenCODE: finish the current Planner clarification or use /plan clear before approving, saving, or loading a plan."
        case .planUnavailableForSaving:
            return "ZenCODE: no completed plan is available to save."
        case .runtimeSessionUnavailable:
            switch context {
            case .plan(.clear):
                return "ZenCODE: the ACP session changed before /plan clear completed."
            case .approvalReply:
                return "ZenCODE: the ACP session changed before plan approval completed."
            default:
                return "ZenCODE: the ACP session changed while loading the plan."
            }
        case .savedPlanUnavailable, .noSavedPlans:
            return "ZenCODE: no saved plan is available for this project."
        case .savedPlansAllCompleted:
            return "ZenCODE: every saved plan for this project is already completed."
        case .savedPlanContextNotAdded:
            return "ZenCODE: the saved plan could not be added to the current ACP session."
        case let .savedPlanLoaded(plan):
            return "Loaded saved plan `\(plan.id)` as an unapproved active plan.\n\n\(plan.consolidatedText)\n\nUse /plan approve when it is ready."
        case let .savedPlans(savedPlans):
            return PlanningCommandKernel.savedPlansListMessage(for: savedPlans)
        case .planDeleteUsage:
            return "ZenCODE: /plan delete requires a plan id, unique prefix, or all."
        case let .savedPlanNotFound(availablePlanIDs):
            return PlanningCommandKernel.planDeleteNotFoundMessage(availablePlanIDs: availablePlanIDs)
        case let .savedPlanAmbiguous(matches):
            return PlanningCommandKernel.planDeleteAmbiguousMessage(matches: matches)
        case let .savedPlansDeleted(planIDs, activePlanAffected):
            return PlanningCommandKernel.planDeleteSuccessMessage(
                deletedPlanIDs: planIDs,
                activePlanAffected: activePlanAffected
            )
        case let .planClarificationActive(goal):
            return "Planner clarification is active for: \(goal)"
        case let .planStatus(plan, graph):
            return PlanningCommandKernel.planStatusTable(for: plan, graph: graph)
        case let .queuedPlans(plans):
            return PlanningCommandKernel.queuedPlansMessage(for: plans)
        case .planUnavailableForApproval:
            if case .approvalReply = context {
                return "ZenCODE: no completed plan is available to approve."
            }
            return "ZenCODE: no completed plan is available to approve. Run /plan <goal> first."
        case .planApprovalGoalPrompt:
            return "Before approving this plan, provide a descriptive Goal for the work it represents."
        case .activePlanCleared:
            return "Cleared the active plan and archived its task graph. Saved-plan library copies are unaffected."
        // /goal
        case .workflowBlockedByPlan:
            return "ZenCODE: /goal cannot start while an active plan or planning discussion exists. Finish it or use /plan clear first."
        case let .workflowAlreadyActive(graphID, open):
            return "ZenCODE: a goal workflow is already running (\(graphID), "
                + "\(open) task\(open == 1 ? "" : "s") still open). "
                + "Reply in this session to continue it when it is waiting for you, "
                + "or clear its task graph before starting another /goal."
        default:
            // Every other notice reads in ACP as the shared text, without its
            // trailing newline.
            return ChatSessionNoticeText.text(for: notice)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    func acpSubAgentsAreAvailable(
        in session: SessionState,
        requiresMessaging: Bool = false
    ) -> Bool {
        Self.subAgentsAreAvailable(to: session.allowedToolNames, requiresMessaging: requiresMessaging)
    }

    /// Whether a session with the grant `allowedToolNames` can delegate.
    static func subAgentsAreAvailable(to allowedToolNames: Set<String>?, requiresMessaging: Bool = false) -> Bool {
        guard let allowedToolNames else { return true }
        guard allowedToolNames.contains("agent.create"),
              allowedToolNames.contains("agent.wait") else {
            return false
        }
        return !requiresMessaging || allowedToolNames.contains("agent.message")
    }

    /// The bridge's entry of the incarnation `epoch` of `sessionID` while the
    /// prompt `promptID` holds it: the bridge's own liveness, then the host's
    /// reservation, then the entry again after the hop. `nil` as soon as the
    /// prompt was cancelled, released, or its incarnation ended.
    func reservedPromptSession(
        sessionID: String,
        epoch: UInt64,
        promptID: UUID
    ) async -> SessionState? {
        guard let session = liveSession(id: sessionID, epoch: epoch),
              await host.holdsPrompt(session.promptReservation(promptID)) else {
            return nil
        }
        return liveSession(id: sessionID, epoch: epoch)
    }

    /// Writes the bridge's entry back only while the prompt `promptID` holds
    /// its incarnation, as ``reservedPromptSession(sessionID:epoch:promptID:)``
    /// checks it; the write itself is one synchronous step on the entry.
    @discardableResult
    func updateReservedPromptSession(
        sessionID: String,
        epoch: UInt64,
        promptID: UUID,
        _ update: (inout SessionState) -> Void
    ) async -> Bool {
        guard await reservedPromptSession(sessionID: sessionID, epoch: epoch, promptID: promptID) != nil else {
            return false
        }
        return updateLiveSession(id: sessionID, epoch: epoch, update)
    }
}
