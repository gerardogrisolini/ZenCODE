//
//  ChatSessionController+PlanLibrary.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The saved-plan library of `/plan`: save, load, list, and delete.
//

import Foundation
import ToolCore

extension ChatSessionController {
    // MARK: - Saved-plan library

    /// `/plan save`: stores the latest complete version of the plan in the
    /// conversation (``PlanningCommandKernel/planSaveSelection(in:activePlans:savedDrafts:createdAt:)``)
    /// in the project's saved-plan library in one commit, removes the copies of
    /// the plans a revision dropped, and makes the first the active plan and
    /// the others its queue. An approved plan that is not completed stays the
    /// active plan when another one is saved. A plan the library already holds
    /// keeps its original save time; new plans get increasing save times in
    /// sequence order, so `/plan load` restores the sequence from its first
    /// unfinished plan.
    func saveReusablePlan(
        fence: ChatCommandFence?,
        source: ChatPlanningCommandPolicy.PlanSave
    ) async -> [ChatSessionNotice] {
        let savedAt = Date()
        let library = await runtime.taskOrchestrator.savedTaskPlans(
            workingDirectory: workingDirectory
        )
        // Oldest save first: of two equal copies, the one `/plan load` takes.
        let savedDrafts = library.reversed()
            .filter { !$0.graph.state.isTerminal }
            .map(PlanningCommandKernel.planPreparedForReuse)
        let planSelection: PlanningCommandKernel.PlanSaveSelection?
        let savingAgent: AgentProfile?
        switch source {
        case .terminal:
            planSelection = reusablePlanSelection(savedDrafts: savedDrafts, createdAt: savedAt)
            savingAgent = selection.agent
        case let .acp(agent, fallbackHistory):
            let snapshot = await runtime.snapshotSession(id: sessionID)
            let selected = PlanningCommandKernel.planSaveSelection(
                in: snapshot?.history ?? fallbackHistory,
                activePlans: activePlan.map { [$0] + queuedPlans } ?? [],
                savedDrafts: savedDrafts,
                createdAt: savedAt
            )
            // A plan without text is not saveable, and neither is a sequence
            // that holds one.
            planSelection = selected.flatMap { selection in
                selection.plans.allSatisfy { $0.consolidatedText.nilIfBlank != nil }
                    ? selection
                    : nil
            }
            savingAgent = agent
        }
        guard let planSelection, let firstPlan = planSelection.plans.first else {
            return [.planUnavailableForSaving]
        }
        let candidates = planSelection.plans

        let existingPlans = Dictionary(
            library.map { ($0.graph.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let drafts = candidates.enumerated().map { index, plan in
            let storedPlan = PlanningCommandKernel.planPreparedForSaving(plan)
            return SavedPlanDraft(
                savedPlan: TaskGraphSavedPlan(
                    plan: storedPlan,
                    savedAt: existingPlans[plan.id]?.snapshot.savedAt
                        ?? savedAt.addingTimeInterval(Double(index) * 0.001),
                    savingAgentID: savingAgent?.id,
                    savingAgentName: savingAgent?.name
                ),
                tasks: PlanningCommandKernel.taskDefinitions(for: storedPlan.points)
            )
        }
        let librarySessionID = SessionTaskOrchestrator.savedPlanLibrarySessionID(
            for: workingDirectory
        )
        do {
            try await runtime.taskOrchestrator.registerSession(
                id: librarySessionID,
                workingDirectory: workingDirectory
            )
            _ = try await runtime.taskOrchestrator.savePlanDrafts(
                drafts,
                sessionID: librarySessionID
            )
        } catch {
            return [.operationFailed(description: error.localizedDescription)]
        }

        // Only after the save: the copies of the plans the revision dropped go,
        // except completed ones, which are history.
        let droppedPlanIDs = planSelection.removedPlanIDs.filter {
            existingPlans[$0]?.graph.state.isTerminal == false
        }
        var removedPlanIDs: [String] = []
        var removalFailure: ChatSessionNotice?
        if !droppedPlanIDs.isEmpty {
            do {
                removedPlanIDs = try await runtime.taskOrchestrator.deleteSavedTaskPlans(
                    planIDs: droppedPlanIDs,
                    workingDirectory: workingDirectory
                )
            } catch {
                removalFailure = .operationFailed(description: error.localizedDescription)
            }
        }

        let queue = Array(candidates.dropFirst())
        var keptRunningPlan = false
        guard commitCommandState(fence, { state in
            if let running = state.activePlan,
               running.isApproved,
               !running.isCompleted,
               !candidates.contains(where: { $0.id == running.id }) {
                keptRunningPlan = true
                return
            }
            state.activePlan = firstPlan
            state.queuedPlans = queue
        }) else {
            return []
        }

        let replacedCopies = !removedPlanIDs.isEmpty || candidates.contains { plan in
            existingPlans[plan.id].map {
                $0.snapshot.plan.consolidatedText != plan.consolidatedText
            } ?? false
        }
        var notices: [ChatSessionNotice]
        if replacedCopies {
            notices = [
                .savedPlansUpdated(
                    planIDs: candidates.map(\.id),
                    removedPlanIDs: removedPlanIDs
                ),
            ]
        } else if candidates.count > 1 {
            notices = [.planSequenceSaved(planIDs: candidates.map(\.id))]
        } else {
            notices = [.planSaved(planID: firstPlan.id)]
        }
        if let removalFailure {
            notices.append(removalFailure)
        }
        if planSelection.hasLaterReplies {
            notices.append(.planSaveIgnoredLaterReplies)
        }
        if keptRunningPlan {
            notices.append(.runningPlanKeptActive)
        }
        return notices
    }

    /// What `/plan save` stores in the terminal: the latest version of the
    /// plan in the transcript, starting from the active plan and its queued
    /// plans when the active plan has a goal and a text, otherwise the latest
    /// plan of the history.
    func reusablePlanSelection(
        savedDrafts: [TerminalSessionPlan],
        createdAt: Date = Date()
    ) -> PlanningCommandKernel.PlanSaveSelection? {
        var activePlans: [TerminalSessionPlan] = []
        if let activePlan,
           activePlan.originalGoal.nilIfBlank != nil,
           activePlan.consolidatedText.nilIfBlank != nil {
            activePlans = [activePlan] + queuedPlans
        }
        return PlanningCommandKernel.planSaveSelection(
            in: transcript,
            activePlans: activePlans,
            savedDrafts: savedDrafts,
            createdAt: createdAt
        ) ?? PlanningCommandKernel.planSaveSelection(
            in: history,
            activePlans: [],
            savedDrafts: savedDrafts,
            createdAt: createdAt
        )
    }

    /// `/plan load`: makes the first saved plan that is not completed, i.e.
    /// the oldest save, the unapproved active plan with an empty queue, and
    /// adds it to the session context.
    func loadReusablePlan(
        fence: ChatCommandFence?,
        source: ChatPlanningCommandPolicy.PlanLoad
    ) async -> [ChatSessionNotice] {
        var generation: AgentCoreSessionRunner.SessionGeneration?
        if case .acp = source {
            guard let current = await runtime.currentSessionGeneration(for: sessionID) else {
                return [.runtimeSessionUnavailable]
            }
            generation = current
        }
        guard activePlan == nil else {
            return [.activePlanAlreadyExists]
        }
        let savedPlans = await managementRuntime?.savedTaskPlans(
            workingDirectory: workingDirectory
        ) ?? []
        guard !savedPlans.isEmpty else {
            return [.savedPlanUnavailable]
        }
        guard let savedPlan = PlanningCommandKernel.loadableSavedPlan(from: savedPlans) else {
            return [.savedPlansAllCompleted]
        }

        let plan = PlanningCommandKernel.planPreparedForReuse(savedPlan)
        let contextMessage = AgentRuntimeMessage(
            role: .user,
            content: PlanningCommandKernel.savedPlanContextMessage(savedPlan, plan: plan)
        )

        switch source {
        case .terminal:
            let replacementHistory = history + [contextMessage]
            if await runtime.snapshotSession(id: sessionID) != nil {
                guard await replaceRuntimeSessionHistory(replacementHistory) else {
                    return [.savedPlanContextNotAdded]
                }
            }

            history = replacementHistory
            appendTranscript(contextMessage)
            guard commitCommandState(fence, { state in
                state.activePlan = plan
                state.queuedPlans = []
            }) else {
                return []
            }
            return [.savedPlanLoaded(plan)]
        case let .acp(fallbackHistory):
            guard let generation else {
                return [.runtimeSessionUnavailable]
            }
            let baseHistory = (await runtime.snapshotSession(id: sessionID))?.history
                ?? fallbackHistory
            let replacementHistory = baseHistory + [contextMessage]
            guard isCommandCurrent(fence) else {
                return []
            }
            guard await runtime.replaceSessionHistory(
                id: sessionID,
                history: replacementHistory,
                expectedSessionGeneration: generation
            ) else {
                return [.savedPlanContextNotAdded]
            }
            guard commitCommandState(fence, { state in
                state.activePlan = plan
                state.queuedPlans = []
            }) else {
                // Superseded after the replacement: put the history back while
                // the replacement is still the installed one.
                if let installed = await runtime.snapshotSession(id: sessionID),
                   installed.history == replacementHistory {
                    _ = await runtime.replaceSessionHistory(
                        id: sessionID,
                        history: baseHistory,
                        expectedSessionGeneration: generation
                    )
                }
                return []
            }
            return [.savedPlanLoaded(plan)]
        }
    }

    /// Replaces the conversation of the runtime session at its current
    /// generation; `false` when the session has none or the replacement fails.
    private func replaceRuntimeSessionHistory(_ history: [AgentRuntimeMessage]) async -> Bool {
        guard let generation = await runtime.currentSessionGeneration(for: sessionID) else {
            return false
        }
        return await runtime.replaceSessionHistory(
            id: sessionID,
            history: history,
            expectedSessionGeneration: generation
        )
    }

    /// `/plan list`: every saved plan for this project, newest save first,
    /// including entries that were already mirrored as completed so the
    /// library stays inspectable.
    func listSavedPlans() async -> [ChatSessionNotice] {
        let savedPlans = await managementRuntime?.savedTaskPlans(
            workingDirectory: workingDirectory
        ) ?? []
        guard !savedPlans.isEmpty else {
            return [.noSavedPlans]
        }
        return [.savedPlans(savedPlans)]
    }

    /// `/plan delete`: deletes saved plans from the project library. The
    /// target can be a full plan id, a unique id prefix, or `all`; the parser
    /// hands it over trimmed, `nil` when the command names none. The active
    /// plan of the session and its live task graph are never touched here:
    /// that is `/plan clear`'s session-scoped role.
    func deleteSavedPlans(
        target: String?,
        style: ChatPlanningCommandPolicy.Style
    ) async -> [ChatSessionNotice] {
        if style == .acp, target == nil {
            return [.planDeleteUsage]
        }
        let savedPlans = await managementRuntime?.savedTaskPlans(
            workingDirectory: workingDirectory
        ) ?? []
        guard !savedPlans.isEmpty else {
            return [.savedPlanUnavailable]
        }
        guard let target else {
            return [.planDeleteUsage]
        }
        switch PlanningCommandKernel.savedPlanDeletionTarget(
            target,
            in: savedPlans.map(\.graph.id)
        ) {
        case .notFound:
            return [.savedPlanNotFound(availablePlanIDs: savedPlans.map(\.graph.id))]
        case let .ambiguous(matches):
            return [.savedPlanAmbiguous(matches: matches)]
        case let .ids(planIDs):
            do {
                let deletedPlanIDs = try await requiredManagementRuntime().deleteSavedTaskPlans(
                    planIDs: planIDs,
                    workingDirectory: workingDirectory
                )
                return [
                    .savedPlansDeleted(
                        planIDs: deletedPlanIDs,
                        activePlanAffected: activePlan.map { planIDs.contains($0.id) } ?? false
                    ),
                ]
            } catch {
                return [.operationFailed(description: error.localizedDescription)]
            }
        }
    }
}
