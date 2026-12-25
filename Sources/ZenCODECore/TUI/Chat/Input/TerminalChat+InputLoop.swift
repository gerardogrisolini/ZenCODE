//
//  TerminalChat+InputLoop.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Dispatch
import Foundation
import ZenCODERuntime

extension TerminalChat {
    /// Mirrors staged attachments into the input panel.  `promptAttempt`
    /// consumes local attachments synchronously, so callers invoke this as
    /// soon as they create an attempt rather than waiting for generation end.
    func synchronizePanelPendingAttachmentCount() async {
        await interactiveReader.setPendingAttachmentCount(pendingAttachments.count)
    }

    func synchronizeLocalExecAccessModeStatusBar() async {
        let accessMode = await sessionRunner.localExecAccessMode()
        await statusBar.update(localExecAccessMode: accessMode)
    }

    /// Routes the cards that ask for a key (a tool's consent, and what `Esc`
    /// stops of a turn) through the terminal's single interactive reader. The
    /// live input panel is suspended around each read so its loop cannot
    /// consume or contend for the operator's keystroke (no second terminal
    /// input device), then resumed. Reading runs off the cooperative executor
    /// so the authorizer actor is not blocked while the operator decides.
    /// An open panel (`/subagent` or `/artifacts`) closes first: the card
    /// takes the input, and it answers the keys the panel would otherwise
    /// receive.
    func configureConsentReader(eventQueue: TerminalChatEventQueue) async {
        await permissionAuthorizer.setConsentReader({ @ChatSessionActor [weak self] prompt in
            await self?.readPanelCardKey(prompt: prompt, closingPanel: .consent, eventQueue: eventQueue)
        })
        stopConfirmationReader = { @ChatSessionActor [weak self] prompt in
            await self?.readPanelCardKey(
                prompt: prompt,
                closingPanel: .replaced,
                answersEscape: true,
                eventQueue: eventQueue
            )
        }
    }

    private func readPanelCardKey(
        prompt: String,
        closingPanel closeReason: TerminalSubAgentDetailController.CloseReason,
        answersEscape: Bool = false,
        eventQueue: TerminalChatEventQueue
    ) async -> String? {
        await closeDetailPanel(reason: closeReason)
        await interactiveReader.stopPanelInput(clearPanel: false)
        let outputCapacity = await statusBar.scrollableOutputRowCapacity()
        await renderCoordinator.beginExternalTerminalPrompt(
            maximumInPlaceRows: outputCapacity
        )
        let answer = await Self.readConsentKeyOffActor(
            reader: interactiveReader,
            prompt: prompt,
            answersEscape: answersEscape
        )
        // `readSingleKey` terminates the echoed choice with one newline.
        // Add another before restoring the panel so its first rendered row
        // cannot overlap or clip the card's bottom border.
        AgentOutput.standardError.writeString("\n")
        let suggestions = await panelSuggestionsForCurrentAgent()
        _ = await interactiveReader.resumePanelInput(
            statusBar: statusBar,
            commandSuggestions: suggestions,
            onEvent: { event in
                _ = await eventQueue.sendWithBackpressure(.input(event))
            }
        )
        await renderCoordinator.endExternalTerminalPrompt()
        return answer
    }

    func runInteractivePanelLoop() async throws {
        let eventQueue = TerminalChatEventQueue()
        // Live voice reports the start and end of a spoken answer into this
        // FIFO.
        voiceEventQueue = eventQueue
        // The panel's mode text names what live voice does while the loop
        // runs, and the status bar shows its indicator first; the teardown
        // ends the observation and clears both.
        let voiceStates = voiceSession.stateUpdates()
        let voiceStateObservation = Task(name: "ZenCODE.TUI.voice-state") { [interactiveReader, statusBar] in
            for await voiceState in voiceStates {
                await interactiveReader.setPanelVoiceState(voiceState)
                await statusBar.update(voiceMode: voiceState)
            }
        }
        // SIGWINCH is handled by the status-bar actor, but reader ownership
        // belongs to this one FIFO consumer. The handler only enqueues the
        // collapse notification, so it cannot form an actor callback cycle.
        await statusBar.setSharedChatReaderCollapseHandler { observationID in
            _ = await eventQueue.sendWithBackpressure(
                .sharedChatReaderCollapsed(observationID: observationID)
            )
        }
        // The ending of a turn the terminal adopted from Telegram reaches
        // this FIFO as a generation completion until the loop ends.
        loopEventQueue = eventQueue
        try await TerminalInteractivePanelLoop(chat: self, eventQueue: eventQueue)
            .run(voiceStateObservation: voiceStateObservation)
    }
}
