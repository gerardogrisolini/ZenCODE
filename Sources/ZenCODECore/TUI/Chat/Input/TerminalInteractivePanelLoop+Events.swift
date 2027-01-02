//
//  TerminalInteractivePanelLoop+Events.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ZenCODERuntime

extension TerminalInteractivePanelLoop {
    func handleSubmittedPanelLine(
        _ line: String,
        origin: TerminalPromptOrigin = .local
    ) async -> Bool {
        // What was said is never a command, so it suspends no panel.
        let shouldSuspendPanel = origin.spokenRequest == nil
            && TerminalChat.shouldSuspendPanelInput(for: line)
        let wasDormant = chat.sessionHost.activeChannel(in: chat.terminalSlotID) != .primary
        if shouldSuspendPanel {
            await stopPanelInput(clearPanel: false)
            await chat.renderCoordinator.setOverviewPublishingSuspended(true)
            if origin == .link {
                await chat.writeLinkedCommand(line)
            }
        }

        // What a command of the user asks is the user's to answer. It runs in a
        // task of its own, which ``exitFromLink()`` cancels.
        let command = Task(name: "ZenCODE.TUI.command") {
            await ChatRequestOrigin.$allowsSessionTools.withValue(origin == .link) {
                await chat.submittedLineAction(line, origin: origin)
            }
        }
        runningCommand = command
        let action = await withTaskCancellationHandler {
            await command.value
        } onCancel: {
            command.cancel()
        }
        runningCommand = nil
        // A panel the command left open (`/subagent`, `/artifacts`) keeps
        // the overviews suspended: its external-writer phase releases them
        // when it closes (`closeDetailPanel`).
        if shouldSuspendPanel, !chat.isDetailPanelOpen {
            await chat.renderCoordinator.setOverviewPublishingSuspended(false)
        }
        guard !isExitRequested else { return false }
        // `/telegram off` while a turn from Telegram runs: the loop takes
        // the turn over before it handles anything else.
        await adoptRunningTurnIfNeeded()
        // `/telegram off` gave the slot back: the prompts queued before
        // `/telegram on` run now, or once the adopted turn ends.
        if wasDormant, chat.sessionHost.activeChannel(in: chat.terminalSlotID) == .primary {
            scheduleQueuedPromptIfNeeded()
        }

        switch action {
        case .continueChat:
            if origin == .link {
                chat.sessionLink?.news?.lineDidEndWithoutTurn(line)
            }
            if shouldSuspendPanel {
                _ = await resumePanelInput()
            }
            return true
        case .exitChat:
            generationTask?.cancel()
            // A `/exit` of the other session: it learns that this one ended
            // from the link, which then closes only with the chat.
            if origin == .link {
                await chat.sessionLink?.exitChat()
            }
            return false
        case let .runPrompt(prompt):
            if shouldSuspendPanel {
                _ = await resumePanelInput()
            }
            await startDirectPrompt(prompt, origin: origin)
            return true
        case let .runHiddenPrompt(prompt, purpose):
            if shouldSuspendPanel {
                _ = await resumePanelInput()
            }
            await startGeneration(
                attempt: chat.promptAttempt(
                    prompt: prompt,
                    origin: origin,
                    isUserVisible: false,
                    purpose: purpose
                )
            )
            return true
        case let .prefillPrompt(prompt):
            if shouldSuspendPanel {
                _ = await resumePanelInput()
            }
            await chat.interactiveReader.setPanelText(prompt)
            return true
        }
    }

    /// A typed line, and what the loop did with it.
    func handleSubmittedInputLine(_ line: String) async -> TerminalSubmittedInputOutcome {
        // While Telegram drives the slot the terminal runs only what takes
        // it back, plus `/artifacts` and `/memory`; everything else is
        // refused before it is routed. The one admission of a line: a
        // queued line starts only while the terminal drives its slot, and
        // the line-by-line fallback never hands its slot over.
        guard await chat.admitTerminalLine(line) else {
            return .refused
        }
        // A valid leading mention is live control input, not a
        // regular prompt. Route it before the busy/queued-prompt
        // branches so an operator can reach active agents and the
        // coordinator while the terminal is generating. The Core
        // coordinator still serializes any coordinator turn.
        switch TerminalChat.parseSharedChatMention(
            from: line,
            readableHandles: readableSharedChatMentionHandles
        ) {
        case let .route(route):
            await chat.sendSharedChatMention(route)
            return .handled
        case .missingText:
            await chat.writeFailureMessage(SharedChatMentionParser.missingTextMessage + "\n")
            return .refused
        case .none:
            break
        }
        // While Telegram drives the slot the queue waits for
        // `/telegram off`, which runs now instead of queuing behind it.
        if !isGenerating, !queuedPrompts.isEmpty,
           chat.sessionHost.activeChannel(in: chat.terminalSlotID) == .primary {
            guard queuedPrompts.enqueue(
                ChatQueuedPrompt<TerminalPromptOrigin>(text: line, origin: .local)
            ) else {
                await chat.writeFailureMessage(
                    ChatSessionNoticeText.promptQueueFullText(isPromptRunning: false) + "\n"
                )
                return .refused
            }
            await refreshQueuedPromptCount()
            scheduleQueuedPromptIfNeeded()
            return .handled
        }

        if isGenerating {
            switch TerminalChat.submittedLineRole(for: line) {
            case .empty, .prompt:
                guard queuedPrompts.enqueue(
                    ChatQueuedPrompt<TerminalPromptOrigin>(text: line, origin: .local)
                ) else {
                    await chat.writeFailureMessage(
                        ChatSessionNoticeText.promptQueueFullText(isPromptRunning: true) + "\n"
                    )
                    return .refused
                }
                await refreshQueuedPromptCount()
                return .handled
            case .slashCommand:
                if TerminalChat.isAvailableDuringGeneration(for: line) {
                    break
                }
                await chat.writeFailureMessage(chat.generatingSlashCommandMessage(for: line))
                return .refused
            }
        }

        lineInProgress = ChatQueuedPrompt(text: line, origin: .local)
        defer { lineInProgress = nil }
        return await handleSubmittedPanelLine(line) ? .handled : .endsLoop
    }

    /// Repaints the open reader from the reading buffer, e.g. after new
    /// messages, and publishes the unread counts the panel's border and
    /// the composer's badges show. A closed reader has nothing to repaint.
    func refreshSharedChatDock() async {
        if isSharedChatReaderOpen {
            let entries = await sharedChatReaderEntries()
            await chat.withBottomOverlayTransition {
                // Checked again after the suspensions: a reader closed
                // meanwhile (Ctrl+Y) must not be installed open on screen
                // again.
                guard isSharedChatReaderOpen else { return }
                await chat.statusBar.setSharedChatReader(
                    entries: entries,
                    unreadCount: sharedChatReadingBuffer.unreadCount,
                    observationID: sharedChatObservation.observation.id
                )
            }
        }
        await chat.sharedChatUnreadCountDidChange()
    }

    /// Applies one event; `false` ends the loop.
    func handle(_ event: TerminalChatRuntimeEvent) async -> Bool {
        // Asked to end by the session that guides this one (``exitFromLink()``).
        guard !isExitRequested else { return false }
        // A slash command may have swapped the session between two events.
        await rebindSharedChatObservationIfNeeded()
        // Cancelling an AsyncStream observation cannot remove work it
        // already put in this FIFO. Treat every room-bound event from the
        // retired room as stale. A stale trigger is explicitly declined in
        // *its own* room, which requeues its batch without interacting with
        // the replacement session; stale render/roster events are ignored.
        if event.sharedChatRoomID != nil,
           !event.belongsToActiveSharedChatRoom(
               observedRoomID: sharedChatRoomID,
               sessionID: chat.sessionID
           ) {
            if case let .sharedChatAutoTrigger(trigger) = event {
                // The retired room has no observation left here, so this is
                // an ownerless requeue: it returns the batch, never a turn.
                await chat.sessionRunner.declineSharedChatAutoTrigger(
                    id: trigger.id,
                    rootSessionID: trigger.roomID
                )
            }
            return true
        }
        switch event {
        case let .input(inputEvent):
            return await handleInput(inputEvent)
        case let .sharedChatReaderCollapsed(observationID):
            await sharedChatReaderDidCollapse(observationID)
        case let .generationCompleted(result):
            await generationDidComplete(result)
        case .startNextQueuedPrompt:
            return await startNextQueuedPrompt()
        case let .sharedChatMessages(_, messages):
            await receiveSharedChatMessages(messages)
        case .guidedSharedChatReady:
            await receiveGuidedSharedChatMessages()
        case let .sharedChatObservationEnded(_, observationID):
            // Ignore a delayed completion from an observation we already
            // retired. A current stream ending is a lifecycle boundary even
            // if the session/room identifier was reused by the backend.
            guard observationID == sharedChatObservation.observation.id else {
                return true
            }
            await rebindSharedChatObservationIfNeeded(force: true)
        case let .sharedChatAutoTrigger(trigger):
            await handleSharedChatAutoTrigger(trigger)
        case .sharedChatParticipantsChanged:
            // Room binding was verified before entering this switch.
            readableSharedChatMentionHandles = await chat.sessionRunner.sharedChatMentionHandles(
                rootSessionID: sharedChatRoomID
            )
            await chat.refreshSharedChatPanelSuggestions()
        case let .voiceSpeakingChanged(isSpeaking):
            await chat.voiceSession.speakingChanged(isSpeaking)
        case .sessionNoticesReady:
            // While Telegram drives the slot its channel tells them once it is
            // free; else the loop does after this event, as after every one.
            chat.sessionHost.noticesAreReady(in: chat.terminalSlotID)
        }
        return true
    }

    private func handleInput(_ inputEvent: TerminalPromptInputEvent) async -> Bool {
        switch inputEvent {
        case let .submitted(line):
            guard await handleSubmittedInputLine(line) != .endsLoop else {
                return false
            }
        case .cancelRequested:
            await handleCancelRequest()
        case .toggleAccessModeRequested:
            // The session Telegram drives keeps its access mode.
            guard await chat.admitTerminalInput() else { return true }
            let accessMode = await chat.sessionRunner.toggleLocalExecAccessMode()
            await chat.statusBar.update(localExecAccessMode: accessMode)
            await chat.writeAccessModeChangeMessage(accessMode)
            await chat.interactiveReader.refreshPanel()
        case .toggleSharedChatReaderRequested:
            // A `Ctrl+Y` typed ahead of an opening panel, which hides
            // the reader and owns the keys, changes nothing: opening
            // the reader would consume an unread message unseen.
            guard !chat.isDetailPanelOpen else { return true }
            // The reader is rendered by the status bar in the panel's
            // reserved rows; generation and the normal input loop keep
            // running. Closing it removes those rows and leaves no
            // compact trace: the unread count is the composer's badge.
            guard !isSharedChatReaderOpen else {
                sharedChatReadingBuffer.closeReader()
                await chat.withBottomOverlayTransition {
                    await chat.statusBar.removeSharedChatReader(
                        ownedBy: sharedChatObservation.observation.id
                    )
                }
                isSharedChatReaderOpen = false
                chat.interactiveReader.setSharedChatReaderOpen(false)
                return true
            }
            let entries = await sharedChatReaderEntries()
            // Opening is a single status-bar transaction that reports whether
            // a payload row was actually shown; only then is it committed
            // as a reader action, so selection/read state follows a visible
            // payload.
            let didExpand = await chat.withBottomOverlayTransition {
                await chat.statusBar.expandSharedChatReader(
                    entries: entries,
                    unreadCount: sharedChatReadingBuffer.readerOpeningUnreadCount,
                    selection: .message(sharedChatReadingBuffer.readerOpeningMessageID),
                    observationID: sharedChatObservation.observation.id
                )
            }
            guard didExpand else {
                // Nothing was committed: the reader stays closed and
                // its unread messages stay the composer's badge.
                return true
            }
            sharedChatReadingBuffer.openReader()
            isSharedChatReaderOpen = true
            chat.interactiveReader.setSharedChatReaderOpen(true)
            await chat.sharedChatUnreadCountDidChange()
        case let .sharedChatReaderNavigation(action):
            // Typed ahead of an opening panel: the hidden reader does
            // not move, and consumes no unread message unseen.
            guard isSharedChatReaderOpen, !chat.isDetailPanelOpen else { return true }
            var didConsumeUnreadMessage = false
            await chat.withBottomOverlayTransition {
                let unreadCountBeforeNavigation = sharedChatReadingBuffer.unreadCount
                sharedChatReadingBuffer.navigate(action)
                await chat.statusBar.navigateSharedChatReader(action)
                // The status bar owns the visual selection, while the
                // terminal-local buffer owns the read marker. Refresh only
                // when visiting an unread message changed that marker;
                // `navigateSharedChatReader` has already applied the
                // selection so `replace` preserves it by message ID.
                if sharedChatReadingBuffer.unreadCount != unreadCountBeforeNavigation {
                    didConsumeUnreadMessage = true
                    let entries = await sharedChatReaderEntries()
                    await chat.statusBar.setSharedChatReader(
                        entries: entries,
                        unreadCount: sharedChatReadingBuffer.unreadCount,
                        observationID: sharedChatObservation.observation.id
                    )
                }
            }
            if didConsumeUnreadMessage {
                await chat.sharedChatUnreadCountDidChange()
            }
        case let .subAgentDetail(action):
            // The reader emits these only while a panel is open
            // (`/subagent` or `/artifacts`); Esc (and `q` in a list)
            // close it through the controller's `onClosed`.
            await chat.handleDetailPanelAction(action)
        case .endOfInput:
            generationTask?.cancel()
            return false
        }
        return true
    }

    private func sharedChatReaderDidCollapse(_ observationID: UUID?) async {
        // A resize already closed the reader on screen; this loop
        // applies the matching reader and input states in its
        // serialized context. The close is re-applied through the
        // status bar because a refresh suspended before it may have
        // installed the reader again; that call is the FIFO
        // reconciliation, so it does not notify the handler back.
        guard let observationID, observationID == sharedChatObservation.observation.id else {
            return
        }
        // Reconcile on this FIFO after any suspended refresh so the
        // close is authoritative.
        await chat.renderCoordinator.relinquishSubAgentOverviewOwnership()
        await chat.statusBar.closeSharedChatReader(ownedBy: observationID)
        sharedChatReadingBuffer.closeReader()
        isSharedChatReaderOpen = false
        chat.interactiveReader.setSharedChatReaderOpen(false)
    }

    private func generationDidComplete(_ result: TerminalChatGenerationResult) async {
        generationTask = nil
        isGenerating = false
        // The channel that drives the slot now presents the ending,
        // decided once here. The terminal releases the turn's
        // reservation first. Telegram, when `/telegram on` ran
        // meanwhile, presents it while the reservation still holds
        // and releases it after (`presentOwnTurnEndingInTelegram`),
        // so no turn starts from the chat before it received this
        // turn's outcome and summary.
        let reservation = promptReservation
        promptReservation = nil
        // Before Telegram, which may drive the slot by now, finds it free and
        // asks for the next notices while these are still being told.
        if result.origin == .notice {
            chat.sessionTools?.noticeTurnDidEnd(result)
        }
        let telegramPresentsEnding = chat.sessionHost.activeChannel(in: chat.terminalSlotID) == .telegram
        if telegramPresentsEnding {
            chat.sessionHost.telegramChannel(in: chat.terminalSlotID)?.primaryTurnEndingWillPresent()
        } else if let reservation {
            chat.sessionHost.releasePrompt(reservation)
        }
        await chat.statusBar.setProcessing(false)
        await chat.interactiveReader.setPanelProcessing(false)
        // The prompt consumed whatever was staged, so the indicator must
        // not keep advertising attachments that already left.
        await chat.synchronizePanelPendingAttachmentCount()
        if telegramPresentsEnding {
            await chat.presentOwnTurnEndingInTelegram(
                result, releasing: reservation
            )
        } else {
            await chat.finishPromptResult(result)
        }
        chat.sessionLink?.news?.turnDidEnd(result)
        await chat.refreshSharedChatPanelSuggestions()
        chat.refreshStatusBarGitStatusSummary()
        // Release the room only once the queue state is final, so the
        // Core re-offers a pending batch exactly when the terminal is
        // genuinely idle.
        await synchronizeSharedChatConsumerBusyState()
        scheduleQueuedPromptIfNeeded()
    }

    private func startNextQueuedPrompt() async -> Bool {
        isQueuedPromptStartScheduled = false
        // Scheduled before `/telegram on` ran: the queue waits for
        // `/telegram off`, whole.
        guard !isGenerating, !queuedPrompts.isEmpty,
              chat.sessionHost.activeChannel(in: chat.terminalSlotID) == .primary else {
            return true
        }
        let nextPrompt = queuedPrompts.dequeue()!
        // A plan may wait for its goal since the request by voice was queued,
        // and what was said never gives it.
        if let request = nextPrompt.origin.spokenRequest,
           let reason = chat.chatSession.spokenRequestRefusal() {
            await refreshQueuedPromptCount()
            await refuse(request, reason: reason)
            scheduleQueuedPromptIfNeeded()
            return true
        }
        lineInProgress = nextPrompt
        if nextPrompt.origin == .link {
            chat.sessionLink?.news?.lineWillStart()
        }
        defer {
            lineInProgress = nil
            chat.sessionLink?.news?.lineDidEnd()
        }
        await refreshQueuedPromptCount()
        if nextPrompt.mode == .directPrompt {
            await startDirectPrompt(nextPrompt.text, origin: nextPrompt.origin)
            await spokenLineDidEnd(nextPrompt.origin)
            return true
        }
        let goesOn = await handleSubmittedPanelLine(
            nextPrompt.text,
            origin: nextPrompt.origin
        )
        await spokenLineDidEnd(nextPrompt.origin)
        guard goesOn else {
            return false
        }
        scheduleQueuedPromptIfNeeded()
        return true
    }

    private func receiveSharedChatMessages(_ messages: [AgentSharedChat.Message]) async {
        // Turn starts arrive as a separate Core auto-trigger. The reader
        // buffer deduplicates by identity, so replays never update the dock
        // or its unread counter twice. While a panel hides the reader
        // the arrivals stay unread, even for an expanded reader.
        let newMessages = sharedChatReadingBuffer.append(
            messages,
            isReaderVisible: !chat.isDetailPanelOpen && !chat.isOpeningDetailPanel
        )
        guard !newMessages.isEmpty else { return }
        await chat.sessionLink?.news?.sharedChatDidGrow(newMessages)
        await refreshSharedChatDock()
        await chat.refreshSharedChatPanelSuggestions()
    }

    /// The messages of the shared chats of the sessions this one guides that
    /// wait for the reader: it takes them all as those of its own room, each
    /// with the label it came with.
    private func receiveGuidedSharedChatMessages() async {
        let isReaderVisible = !chat.isDetailPanelOpen && !chat.isOpeningDetailPanel
        var hasNew = false
        for chatMessage in chat.sessionTools?.takeChatMessages() ?? [] {
            if sharedChatReadingBuffer.append(
                chatMessage.message,
                guidedRoute: chatMessage.route,
                isReaderVisible: isReaderVisible
            ) {
                hasNew = true
            }
        }
        guard hasNew else { return }
        await refreshSharedChatDock()
    }

    private func handleSharedChatAutoTrigger(_ trigger: AgentSharedChatAutoTrigger) async {
        // The Core authorised exactly one synthetic turn. Do not publish
        // an idle update before claiming it: another observer may take
        // the broadcast while this event waits in our FIFO, and its
        // claim must remain intact until it starts its turn.
        guard trigger.roomID == sharedChatRoomID, trigger.roomID == chat.sessionID else {
            await chat.sessionRunner.declineSharedChatAutoTrigger(
                id: trigger.id,
                rootSessionID: trigger.roomID
            )
            return
        }
        // While Telegram drives the slot its channel observes the room
        // and claims the trigger; the dormant terminal leaves it alone.
        guard chat.sessionHost.activeChannel(in: chat.terminalSlotID) == .primary else {
            return
        }
        guard !isGenerating, queuedPrompts.isEmpty else {
            // A real local busy state still has to be visible before
            // declining, otherwise the requeued batch could be offered
            // straight back to this occupied terminal.
            await synchronizeSharedChatConsumerBusyState()
            // Ownerless on purpose: this may be a re-offered duplicate
            // of a trigger this terminal already claimed, and returning
            // an unclaimed batch must never release a running turn.
            await chat.sessionRunner.declineSharedChatAutoTrigger(
                id: trigger.id,
                rootSessionID: trigger.roomID
            )
            return
        }
        // Every observer receives this broadcast. Claiming is atomic in
        // the Core and is recorded against this observation, so a second
        // terminal/headless consumer may have already taken it while the
        // event waited in our FIFO. Only the winner opens the turn, and
        // only the winner can later release it.
        let claim = await chat.sessionRunner.resolveSharedChatAutoTrigger(
            id: trigger.id,
            observation: sharedChatObservation.observation,
            resolution: .started
        )
        guard claim == .acquired else {
            return
        }
        await startGeneration(
            attempt: chat.promptAttempt(
                prompt: trigger.prompt,
                origin: chat.sessionLink?.news?.origin(ofTurnFor: trigger.messages) ?? .local,
                isUserVisible: false
            )
        )
    }
}
