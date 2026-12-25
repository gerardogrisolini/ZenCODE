//
//  TerminalChat+StopConfirmation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//

import Foundation
import ZenCODERuntime

/// `Esc` during a turn, for the interactive panel and for the line-by-line
/// loop: the question, its card, and the terminal it needs. What each loop
/// stops is its own (``TerminalInteractivePanelLoop/handleCancelRequest()``,
/// ``runPromptBlocking(_:escapes:)``).
extension TerminalChat {
    /// Asks what an `Esc` pressed during a turn of `sessionID` stops, and
    /// gives the decision to `stop`.
    ///
    /// The card always asks; without a sub-agent at work it offers only to
    /// stop the turn or not. The turn goes on meanwhile. It waits for a consent
    /// card already open, and a consent request that arrives now waits for it:
    /// both claim the terminal from ``TerminalConsentHost/inputOwnership``.
    ///
    /// The sub-agents are counted once the terminal is the card's. The turn may
    /// start some while the card without them is open: its
    /// ``TerminalStopDecision/turn`` says nothing about them, so the card asks
    /// again, with the choices about them.
    ///
    /// `stop` runs before the terminal is given back, so a request waiting
    /// behind the card that `stop` cancels is never drawn.
    func resolveStopRequest(
        sessionID: String,
        stop: (TerminalStopDecision) async -> Void
    ) async {
        let inputOwnership = permissionAuthorizer.terminalHost.inputOwnership
        guard await inputOwnership.beginConsent() else {
            // Cancelled while it waited: the loop that asked is ending.
            return
        }
        defer { inputOwnership.endConsent() }
        let readKey = stopConfirmationReader ?? { [weak self] prompt in
            await self?.readLineLoopStopKey(prompt: prompt)
        }
        var confirmation = await stopConfirmation(sessionID: sessionID)
        var decision = await confirmation.ask(cardPrompt: confirmation.terminalPrompt(), readKey: readKey)
        while decision == .turn {
            confirmation = await stopConfirmation(sessionID: sessionID)
            guard confirmation.workingSubAgentCount > 0 else { break }
            decision = await confirmation.ask(cardPrompt: confirmation.terminalPrompt(), readKey: readKey)
        }
        await stop(decision)
    }

    private func stopConfirmation(sessionID: String) async -> TerminalStopConfirmation {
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
