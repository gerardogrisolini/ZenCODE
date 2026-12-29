//
//  TerminalInteractivePanelLoop+Stop.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//

import Foundation
import ZenCODERuntime

extension TerminalInteractivePanelLoop {
    /// The turn a stop is about, named before any question: nothing that starts
    /// later can be the one stopped.
    struct RunningTurn {
        let sessionID: String
        /// `nil` for a turn adopted from Telegram, and for one that is starting.
        let task: Task<Void, Never>?
        /// The prompt of a turn adopted from Telegram, which runs without a task
        /// of this loop: the slot's channel stops it.
        let adoptedPromptID: UUID?
    }

    var currentTurn: RunningTurn {
        RunningTurn(
            sessionID: chat.sessionID,
            task: generationTask,
            adoptedPromptID: generationTask == nil
                ? chat.sessionHost.activePromptID(in: chat.terminalSlotID)
                : nil
        )
    }

    /// `Esc` on the draft: the voice stops at once, then the turn in progress,
    /// as ``TerminalChat/resolveStopRequest(sessionID:stop:)`` decides.
    ///
    /// It runs inline, so while the card is open the turn goes on but this loop
    /// consumes nothing: a turn that ends meanwhile is closed, and the next
    /// queued prompt starts, only after the answer and what it stops. A linked
    /// session that stops the turn meanwhile cancels the card (``stopQuestion``),
    /// which then stops nothing.
    func handleCancelRequest() async {
        await chat.interruptVoicePlayback()
        guard isGenerating else { return }
        let turn = currentTurn
        let question = Task(name: "ZenCODE.TUI.stop-question") {
            await chat.resolveStopRequest(sessionID: turn.sessionID) { decision in
                eventQueue.discardPendingCancelRequests()
                if decision != .continueTurn {
                    chat.sessionLink?.news?.userStops()
                }
                await stop(turn, as: decision)
            }
        }
        stopQuestion = question
        await withTaskCancellationHandler {
            await question.value
        } onCancel: {
            question.cancel()
        }
        stopQuestion = nil
    }

    /// Stops what `decision` says of `turn`.
    func stop(_ turn: RunningTurn, as decision: TerminalStopDecision) async {
        guard decision != .continueTurn else { return }
        turn.task?.cancel()
        cancelsStartingTurn = turn.task == nil && promptReservation != nil
        if let adoptedPromptID = turn.adoptedPromptID {
            await chat.stopAdoptedTurn(
                adoptedPromptID,
                keepingBackgroundWork: decision == .coordinatorOnly
            )
        }
        if decision == .includingSubAgents {
            // Also when the turn ended by itself before the answer.
            _ = await chat.sessionRunner.interruptSubAgents(rootSessionID: turn.sessionID)
        }
    }
}
