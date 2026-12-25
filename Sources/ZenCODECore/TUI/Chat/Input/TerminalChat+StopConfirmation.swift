//
//  TerminalChat+StopConfirmation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//

import Foundation
import ZenCODERuntime

/// `Esc` during a turn, for the interactive panel and for the line-by-line
/// loop: whether to ask, the card, and the terminal it needs. What each loop
/// stops is its own (``TerminalInteractivePanelLoop/handleCancelRequest()``,
/// ``runPromptBlocking(_:escapes:)``).
extension TerminalChat {
    /// Decides what an `Esc` pressed during a turn of `sessionID` stops, and
    /// gives the decision to `stop`.
    ///
    /// Without a sub-agent at work the decision is
    /// ``TerminalStopDecision/withoutAsking``, at once. Otherwise the card asks;
    /// the turn goes on meanwhile. It waits for a consent card already open, and
    /// a consent request that arrives now waits for it: both claim the terminal
    /// from ``TerminalConsentHost/inputOwnership``.
    ///
    /// `stop` runs before the terminal is given back, so a request waiting
    /// behind the card that `stop` cancels is never drawn.
    func resolveStopRequest(
        sessionID: String,
        stop: (TerminalStopDecision) async -> Void
    ) async {
        guard await stopConfirmation(sessionID: sessionID) != nil else {
            return await stop(.withoutAsking)
        }
        let inputOwnership = permissionAuthorizer.terminalHost.inputOwnership
        guard await inputOwnership.beginConsent() else {
            // Cancelled while it waited: the loop that asked is ending.
            return
        }
        defer { inputOwnership.endConsent() }
        // The card ahead may have been open for long: the sub-agents are counted
        // again, and none left at work means nothing to ask.
        guard let confirmation = await stopConfirmation(sessionID: sessionID) else {
            return await stop(.withoutAsking)
        }
        let readKey = stopConfirmationReader ?? { [weak self] prompt in
            await self?.readLineLoopStopKey(prompt: prompt)
        }
        await stop(confirmation.ask(cardPrompt: confirmation.terminalPrompt(), readKey: readKey))
    }

    private func stopConfirmation(sessionID: String) async -> TerminalStopConfirmation? {
        TerminalStopConfirmation(
            snapshots: await sessionRunner.subAgentSnapshots(),
            rootSessionID: sessionID
        )
    }

    /// Reads one key of the card without the interactive panel. The turn goes on
    /// behind the card, so its output is held until the key is read. The reader
    /// is a new one, as for a consent request here: the line the loop may be
    /// reading keeps its own raw mode.
    private func readLineLoopStopKey(prompt: String) async -> String? {
        await renderCoordinator.beginExternalTerminalPrompt(
            maximumInPlaceRows: await statusBar.scrollableOutputRowCapacity()
        )
        let answer = await LocalExecPermissionAuthorizer.readTerminalKey(
            prompt: prompt,
            answersEscape: true
        )
        AgentOutput.standardError.writeString("\n")
        await renderCoordinator.endExternalTerminalPrompt()
        return answer
    }
}
