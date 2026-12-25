//
//  DirectSubAgentRuntime+StandbyReaper.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

extension DirectSubAgentRuntime {
    // MARK: - Reaper

    /// Ensures the periodic standby reaper is running. The reaper enforces the
    /// idle timeout and turn budget, closing agents that have overstayed. It
    /// captures the runtime weakly and stops as soon as no standby resident is
    /// left, so it never keeps the runtime alive on its own.
    func ensureStandbyReaper() {
        guard standbyReaperTask == nil else { return }
        standbyReaperTask = Task(name: "ZenCODE.standby.reaper") { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(
                    for: .seconds(DirectSubAgentRuntime.standbyReaperInterval)
                )
                if Task.isCancelled { return }
                guard let self else { return }
                guard await self.runStandbyReaperCycle(now: .now) else { return }
            }
        }
    }

    /// Runs one reaper cycle and reports whether the reaper should keep going.
    ///
    /// Taking the decision and clearing `standbyReaperTask` in the same
    /// actor-isolated step keeps the handle coherent: once cleared, the exiting
    /// reaper only returns, while `enterStandby` is free to start a fresh one.
    func runStandbyReaperCycle(now: Date) async -> Bool {
        await expireStandbyAgents(now: now)
        guard hasStandbyResidents else {
            standbyReaperTask = nil
            return false
        }
        return true
    }

    /// Stops the reaper when no standby resident is left. Used by the teardown
    /// paths that close agents in bulk.
    func stopStandbyReaperIfIdle() {
        guard !hasStandbyResidents else { return }
        standbyReaperTask?.cancel()
        standbyReaperTask = nil
    }

    /// Closes standby residents whose idle timeout, turn budget, or standby
    /// eligibility is exhausted, including the `.idle` residents left behind by
    /// a denied follow-up, whose backend would otherwise never be shut down.
    func expireStandbyAgents(now: Date) async {
        let residents = agents.values
            .filter { isStandbyResident($0) }
            .sorted { $0.id < $1.id }
        for record in residents {
            // Never interrupt an in-flight standby turn: it is re-evaluated by
            // `recordStandbyTurnCompletion` as soon as the response lands.
            guard !record.status.isPending else { continue }
            let idleTimeoutExpired = record.standbySince.map {
                now.timeIntervalSince($0) > Self.standbyIdleTimeout
            } ?? false
            let mustRelease = record.pendingRelease
                || record.standbyTurns >= Self.maximumStandbyTurnsPerAgent
                || idleTimeoutExpired
            if !mustRelease, await isStandbyEligible(record) {
                continue
            }
            await closeStandbyAgent(id: record.id)
        }
    }

    /// Increment the standby turn counter and refresh the activity timestamp
    /// after a standby turn completes. Called from `recordCompletion` when the
    /// authorization was `.standby`.
    ///
    /// The release conditions are re-evaluated here so a standby turn that was
    /// in flight while the graph completed, or that spent the last turn of the
    /// budget, is closed instead of returning to `.standby`. An agent that was
    /// closed while its answer was being sent stays so.
    func recordStandbyTurnCompletion(agentID: String) async {
        guard mutateAgent(agentID, where: { $0.status != .closed }, { agent -> Void in
            agent.standbyTurns += 1
            agent.standbySince = .now
            agent.status = agent.pendingPrompts.isEmpty ? .standby : .queued
            agent.updatedAt = .now
        }) != nil else {
            return
        }
        // The turn ended by itself: its end is told before the release below,
        // which may close the agent and tells nothing.
        await presentTurnEnded(.completed, agentID: agentID)
        await releaseStandbyAgentIfNoLongerEligible(agentID: agentID)
    }
}
