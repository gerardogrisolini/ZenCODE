//
//  TerminalChat+GitStatus.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension TerminalChat {
    nonisolated static func shouldRefreshGitStatus(
        for event: DirectSubAgentToolEvent
    ) -> Bool {
        guard case .completed = event.lifecycle else {
            return false
        }
        return ToolMutationClassifier.mayChangeWorkingTree(event.toolCall.name)
    }

    /// Refreshes the statusbar git summary when a delegated sub-agent reaches a
    /// terminal state, so files modified by the sub-agent become visible without
    /// waiting for a coordinator-side tool call. Each completion
    /// is keyed by agent ID, status, and output revision and triggers exactly
    /// one refresh; unchanged snapshots add no work to the render path.
    func refreshStatusBarGitStatusSummaryForCompletedSubAgents(
        _ snapshots: [DirectSubAgentRuntime.AgentSnapshot]
    ) {
        var didObserveNewCompletion = false
        for snapshot in snapshots where !snapshot.pending {
            let isTerminal: Bool
            switch snapshot.status {
            case .idle:
                isTerminal = snapshot.latestOutput?.nilIfBlank != nil
            case .standby:
                isTerminal = snapshot.latestOutput?.nilIfBlank != nil
            case .failed, .closed:
                isTerminal = true
            case .queued, .running:
                // `.closing` is pending work, not a completion boundary.
                isTerminal = false
            }
            guard isTerminal else {
                continue
            }
            let key = "\(snapshot.id)#\(snapshot.status.rawValue)#\(snapshot.latestOutputRevision)"
            if recordSubAgentCompletionKey(key) {
                didObserveNewCompletion = true
            }
        }
        guard didObserveNewCompletion else {
            return
        }
        refreshStatusBarGitStatusSummary()
    }

    /// Reads the git summary of the status bar again, off the chat's actor,
    /// without waiting for it. One read runs at a time: a refresh asked while
    /// one runs reads once more after it, however many were asked, so a run
    /// of quick tool calls still updates the summary while it goes on, and
    /// the last read always starts after the last request.
    func refreshStatusBarGitStatusSummary() {
        isGitStatusRefreshPending = true
        guard gitStatusRefreshTask == nil else {
            return
        }
        gitStatusRefreshTask = Task(name: "ZenCODE.TUI.git-status-refresh") {
            while isGitStatusRefreshPending {
                isGitStatusRefreshPending = false
                let summary = await TerminalGitStatusSummary.read(in: configuration.workingDirectory)
                await statusBar.update(gitStatusSummary: summary)
            }
            gitStatusRefreshTask = nil
        }
    }
}
