//
//  TerminalInteractivePanelLoop.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ZenCODERuntime

/// One run of the interactive panel: the state its event FIFO serializes, and
/// what each event does to it. Everything runs on this loop's serialized
/// context, one event at a time.
@ChatSessionActor
final class TerminalInteractivePanelLoop {
    let chat: TerminalChat
    let eventQueue: TerminalChatEventQueue
    var queuedPrompts = ChatPromptQueue<TerminalPromptOrigin>()
    var generationTask: Task<Void, Never>?
    /// The reservation of the turn running now, held in the session host so
    /// the slot's other channel sees the session busy (see
    /// `ChatSessionHost.reservePrompt`); `nil` for a turn the terminal adopted
    /// from Telegram, whose reservation the channel holds.
    var promptReservation: ChatPromptReservation?
    /// The room follows the live session id: `/new` and `/resume` swap it and
    /// delegated agents then register in the new room, so the observation is
    /// rebound instead of silently watching a retired one.
    var sharedChatRoomID: String
    var sharedChatObservation: (observation: AgentSharedChatCoordinator.Observation, task: Task<Void, Never>)
    var isGenerating = false
    /// A stop came while the turn was starting: its task is cancelled as soon as
    /// it exists.
    var cancelsStartingTurn = false
    /// The line the loop took, until its command ends or its turn starts.
    var lineInProgress: ChatQueuedPrompt<TerminalPromptOrigin>?
    /// The question of `Esc`, while its card is open or waits for another one.
    var stopQuestion: Task<Void, Never>?
    /// The command of the line being handled, cancelled by ``exitFromLink()``
    /// so that a menu it opened closes.
    var runningCommand: Task<TerminalSubmittedLineAction, Never>?
    /// The session that guides this one asked it to end: no turn starts and the
    /// loop ends at its next event.
    var isExitRequested = false
    var isQueuedPromptStartScheduled = false
    /// Terminal-local and bounded, deliberately not routed through the session
    /// store: opening the reader can never affect transcripts or snapshots.
    var sharedChatReadingBuffer = SharedChatReadingBuffer()
    var isSharedChatReaderOpen = false
    /// Readable mention handles for the current roster (handle → participant
    /// id). Refreshed whenever the participant list changes so the parser
    /// always routes by the latest stable id behind a readable `@handle`.
    var readableSharedChatMentionHandles: [String: String] = [:]

    init(chat: TerminalChat, eventQueue: TerminalChatEventQueue) async {
        self.chat = chat
        self.eventQueue = eventQueue
        sharedChatRoomID = chat.sessionID
        sharedChatObservation = await chat.startInteractiveSharedChatObservation(
            roomID: chat.sessionID,
            eventQueue: eventQueue
        )
    }

    /// Opens the panel and consumes events until the operator leaves.
    ///
    /// - Parameter voiceStateObservation: Mirrors live voice into the panel;
    ///   the teardown ends it.
    func run(voiceStateObservation: Task<Void, Never>) async throws {
        // An open `/subagent` or `/artifacts` panel hides the bottom layout and
        // shows the unread count in its own border, and the composer's Chat
        // badge shows it in every state: both read this buffer, the one of the
        // room the loop observes now.
        chat.sharedChatUnreadCountReader = { self.sharedChatReadingBuffer.unreadCount }
        await chat.publishComposerBadges()
        readableSharedChatMentionHandles = await chat.sessionRunner.sharedChatMentionHandles(
            rootSessionID: sharedChatRoomID
        )

        defer {
            // Stop producers before terminating the queue so no task keeps
            // running (or keeps this chat alive) after the loop exits, and any
            // event racing the teardown is dropped instead of buffered forever.
            generationTask?.cancel()
            sharedChatObservation.task.cancel()
            chat.voiceModeHost.loop = nil
            eventQueue.finish()
            chat.loopEventQueue = nil
            chat.sharedChatUnreadCountReader = nil
            if let promptReservation {
                chat.sessionHost.releasePrompt(promptReservation)
            }
            // This loop owns exactly one subscriber. Session teardown performs
            // room-wide stop; detaching here must never end another TUI/ACP
            // observer that is still handling live messages.
            let observation = sharedChatObservation.observation
            Task(name: "ZenCODE.TUI.shared-chat-detach") { [sessionRunner = chat.sessionRunner] in
                await sessionRunner.detachSharedChatObservation(observation)
            }
            Task(name: "ZenCODE.TUI.shared-chat-reader-remove") { [statusBar = chat.statusBar] in
                await statusBar.removeSharedChatReader()
            }
            // Synchronous fallback for early exits; the normal exit path stops
            // live voice explicitly below.
            let voice = chat.voiceSession.detachController()
            chat.voiceEventQueue = nil
            Task(name: "ZenCODE.TUI.voice-stop") {
                await voice?.stop()
            }
            // A state the observation still forwards never lands after the
            // cleared one.
            voiceStateObservation.cancel()
            Task(name: "ZenCODE.TUI.voice-state-clear") { [interactiveReader = chat.interactiveReader, statusBar = chat.statusBar] in
                await voiceStateObservation.value
                await interactiveReader.setPanelVoiceState(.off)
                await statusBar.update(voiceMode: .off)
            }
        }

        await chat.synchronizeLocalExecAccessModeStatusBar()

        await chat.configureConsentReader(eventQueue: eventQueue)
        // The panel pulls live mentions while a mention token is being edited,
        // so the roster list stays correct even if a push refresh was missed.
        await chat.installSharedChatMentionSuggestionsProvider()

        guard await startPanelInput() else {
            await chat.statusBar.stop()
            throw TerminalChatError.interactivePromptUnavailable
        }

        // A `/live` call queues here what the user asks for by voice.
        chat.voiceModeHost.loop = self
        // The model the loop starts on decides whether live voice runs (see
        // `VoiceModeSession/followSessionModel()`). `voiceEventQueue` is set at
        // the top of this loop, so `followVoiceModel()` reaches the session,
        // which starts its controller in a task of its own.
        await chat.followVoiceModel()

        await chat.sessionLink?.loopWillConsumeEvents(self)
        for await event in eventQueue.events {
            guard await handle(event) else { break }
            await startSessionNoticeTurnIfIdle()
        }
        // From here on a request by voice is refused: nothing would run it.
        chat.voiceModeHost.loop = nil
        // Nothing takes a prompt of another session any more. One that asked for
        // this end keeps the link until the chat has ended: it learns from the
        // close that this `zen` is done.
        if !isExitRequested {
            chat.sessionLink?.close()
        }

        // Every way out of the loop passes here (end of input, `/exit`, the
        // queue finishing): an open `/subagent` or
        // `/artifacts` panel gives the terminal back before the teardown below.
        await chat.closeDetailPanel(reason: .sessionEnded)
        await dropQueuedPrompts()

        // Teardown paths that bypass `finishPromptResult` (end-of-input during
        // generation, cancellation). Finish the queue BEFORE joining the
        // cancelled generation: its detached completion delivery can only
        // conclude once the queue is finished, since this loop no longer
        // consumes it. `finish()` is idempotent, so the teardown defer stays
        // safe.
        eventQueue.finish()
        if let generation = generationTask {
            generationTask = nil
            generation.cancel()
            _ = await generation.value
        }
        if let reservation = promptReservation {
            promptReservation = nil
            chat.sessionHost.releasePrompt(reservation)
        }
        // This loop is ending for good: stop the task-graph observer (and its
        // in-flight debounce) without restarting it, so no observer-driven
        // render can run during or after the teardown below.
        await chat.stopTaskGraphObserver()
        await chat.stopVoiceMode()
        voiceStateObservation.cancel()
        await voiceStateObservation.value
        await chat.interactiveReader.setPanelVoiceState(.off)
        await chat.statusBar.update(voiceMode: .off)

        await stopPanelInput()
    }

    /// Builds a dock snapshot after fetching the current participant roster.
    /// All callers run on this loop's serialized context, preserving the
    /// former fetch → map → buffer-projection ordering.
    func sharedChatReaderEntries() async -> [TerminalSharedChatReaderEntry] {
        let participants = await chat.sessionRunner.sharedChatParticipants(rootSessionID: sharedChatRoomID)
        let participantMap = Dictionary(uniqueKeysWithValues: participants.map { ($0.id, $0) })
        return sharedChatReadingBuffer.messages.map {
            TerminalSharedChatReaderEntry(
                message: $0,
                route: sharedChatReadingBuffer.route(for: $0, participantMap: participantMap)
            )
        }
    }

    func scheduleQueuedPromptIfNeeded() {
        // While Telegram drives the slot the queue waits, whole, for
        // `/telegram off` (see `handleSubmittedPanelLine`).
        guard !isGenerating,
              !queuedPrompts.isEmpty,
              !isQueuedPromptStartScheduled,
              chat.sessionHost.activeChannel(in: chat.terminalSlotID) == .primary else {
            return
        }
        isQueuedPromptStartScheduled = true
        // This is the one lifecycle producer whose caller is the consumer
        // itself. It cannot await a full queue inline without deadlocking
        // the event loop, so its single coalesced task applies the same
        // backpressure after the current event returns to the loop.
        Task(name: "ZenCODE.TUI.next-queued-prompt") { [eventQueue] in
            _ = await eventQueue.sendWithBackpressure(.startNextQueuedPrompt)
        }
    }

    /// Mirrors terminal activity into the Core auto-trigger. A queued prompt
    /// keeps this observer busy, so a shared-chat message waits for a free
    /// turn instead of racing the operator's own work. The declaration is
    /// scoped to this terminal's observation: another live consumer of the
    /// same room can never clear it.
    func synchronizeSharedChatConsumerBusyState() async {
        await chat.sessionRunner.setSharedChatConsumerBusy(
            isGenerating || !queuedPrompts.isEmpty,
            observation: sharedChatObservation.observation
        )
    }

    /// Follows a session swap (`/new`, `/resume`) without losing live
    /// coordination: the retired room is released back to the Core and the
    /// new one is observed from its first message.
    func rebindSharedChatObservationIfNeeded(force: Bool = false) async {
        guard force || sharedChatRoomID != chat.sessionID else { return }
        let retiredObservation = sharedChatObservation
        retiredObservation.task.cancel()
        await chat.sessionRunner.detachSharedChatObservation(retiredObservation.observation)
        // A finished stream is not an active observation: the reader of
        // the retired room is removed, and the replacement attachment
        // below opens nothing until the operator does.
        await chat.statusBar.removeSharedChatReader()
        let isSameRoom = sharedChatRoomID == chat.sessionID
        sharedChatRoomID = chat.sessionID
        sharedChatObservation = await chat.startInteractiveSharedChatObservation(
            roomID: sharedChatRoomID,
            eventQueue: eventQueue
        )
        // A room observed again sends its own messages once more, but not those
        // of the guided sessions. A new or loaded session starts empty.
        if isSameRoom {
            sharedChatReadingBuffer.keepOnlyGuidedMessages()
        } else {
            sharedChatReadingBuffer = SharedChatReadingBuffer()
        }
        isSharedChatReaderOpen = false
        await chat.sharedChatUnreadCountDidChange()
        // The spoken answer about the retired session stops here.
        await chat.voiceSession.targetDidChange()
        chat.interactiveReader.setSharedChatReaderOpen(false)
        readableSharedChatMentionHandles = await chat.sessionRunner.sharedChatMentionHandles(
            rootSessionID: sharedChatRoomID
        )
        await synchronizeSharedChatConsumerBusyState()
    }

    func refreshQueuedPromptCount() async {
        await chat.interactiveReader.setQueuedPromptCount(queuedPrompts.count)
        await synchronizeSharedChatConsumerBusyState()
    }

    @discardableResult
    func startPanelInput() async -> Bool {
        let didStart = await chat.interactiveReader.startPanelInput(
            statusBar: chat.statusBar,
            commandSuggestions: await chat.panelSuggestionsForCurrentAgent()
        ) { [eventQueue] event in
            _ = await eventQueue.sendWithBackpressure(.input(event))
        }
        return await syncPanelAfterOpening(didStart)
    }

    func resumePanelInput() async -> Bool {
        let didStart = await chat.interactiveReader.resumePanelInput(
            statusBar: chat.statusBar,
            commandSuggestions: await chat.panelSuggestionsForCurrentAgent()
        ) { [eventQueue] event in
            _ = await eventQueue.sendWithBackpressure(.input(event))
        }
        return await syncPanelAfterOpening(didStart)
    }

    func syncPanelAfterOpening(_ didStart: Bool) async -> Bool {
        guard didStart else { return false }
        await chat.interactiveReader.setPanelProcessing(isGenerating)
        await chat.interactiveReader.setQueuedPromptCount(queuedPrompts.count)
        await chat.synchronizePanelPendingAttachmentCount()
        return true
    }

    func stopPanelInput(clearPanel: Bool = true) async {
        await chat.interactiveReader.stopPanelInput(clearPanel: clearPanel)
    }

    func startGeneration(attempt: TerminalPromptAttempt) async {
        // Every turn the terminal starts passes here: none starts while
        // Telegram drives the slot, nor once the session was asked to end.
        guard await chat.admitTerminalInput(), !isExitRequested else { return }
        // The turn is reserved in the session host, so the slot's Telegram
        // channel sees the session busy and never runs a turn alongside.
        // A reservation that fails (the channel's own turn still runs
        // after `/telegram off`) queues the prompt instead.
        do {
            promptReservation = try chat.sessionHost.reservePrompt(in: chat.terminalSlotID)
        } catch {
            // Notices wait where they are held, never in the queue of prompts.
            guard attempt.origin != .notice else { return }
            guard queuedPrompts.enqueue(
                ChatQueuedPrompt<TerminalPromptOrigin>(
                    text: attempt.prompt, origin: attempt.origin, mode: .directPrompt
                )
            ) else {
                await chat.writeFailureMessage(
                    ChatSessionNoticeText.promptQueueFullText(isPromptRunning: true) + "\n"
                )
                return
            }
            await refreshQueuedPromptCount()
            return
        }
        // Hidden/synthetic turns do not necessarily write a submitted
        // prompt, so every generation entry point reopens automatic local
        // progress independently of the visible-prompt renderer.
        await chat.renderCoordinator.beginTranscriptTurn()
        isGenerating = true
        cancelsStartingTurn = false
        chat.sessionLink?.news?.turnWillStart(from: attempt.origin)
        // Declare the busy state before the first suspension so the Core
        // cannot authorise a synthetic turn in the window between this
        // decision and the prompt reaching `sendPrompt`.
        await synchronizeSharedChatConsumerBusyState()
        // `promptAttempt` has already consumed local staged attachments.
        // Update the panel before the response starts, not only once it
        // completes, so its badge never advertises stale attachments.
        await chat.synchronizePanelPendingAttachmentCount()
        await chat.statusBar.beginRequest()
        await chat.statusBar.setProcessing(true)
        await chat.interactiveReader.setPanelProcessing(true)
        generationTask = Task(name: "ZenCODE.TUI.queued-prompt-generation") {
            // Whoever started the turn, a linked session may answer what it asks.
            let result = await ChatRequestOrigin.$allowsSessionTools.withValue(true) {
                await chat.generationResult(for: attempt)
            }
            // Here also when the loop ends before it takes the completion.
            if let request = attempt.origin.spokenRequest {
                await chat.chatSession.spokenRequestLineDidEnd(request)
            }
            // Delivery runs in one detached task so cancelling this generation
            // cannot turn a full queue into a lost completion that leaves the
            // terminal marked as generating; queue teardown ends it promptly.
            let completionDelivery = Task.detached(
                name: "ZenCODE.TUI.generation-completion-delivery"
            ) { [eventQueue] in
                await eventQueue.sendWithBackpressure(.generationCompleted(result))
            }
            _ = await completionDelivery.value
        }
        if cancelsStartingTurn || isExitRequested {
            generationTask?.cancel()
        }
    }

    func startDirectPrompt(_ prompt: String, origin: TerminalPromptOrigin) async {
        // Asked before the prompt takes the staged attachments or is
        // echoed; `startGeneration` asks again for the other turns.
        guard await chat.admitTerminalInput() else { return }
        let attempt = chat.promptAttempt(prompt: prompt, origin: origin)
        await chat.writeSubmittedPrompt(prompt, from: origin)
        await startGeneration(attempt: attempt)
    }

    /// A turn from Telegram was running when `/telegram off` took the
    /// slot back: the loop treats it as its own from here on, and its
    /// ending arrives as a generation completion.
    func adoptRunningTurnIfNeeded() async {
        guard chat.takeAdoptedTurnIfNeeded(), !isGenerating else { return }
        isGenerating = true
        chat.sessionLink?.news?.turnWillStart(from: .local)
        await synchronizeSharedChatConsumerBusyState()
        // Not redundant with the presenter's `turnDidMoveToChannel`: a
        // turn whose prompt is reserved before it opens, or after it
        // finished, is adopted without moving.
        await chat.statusBar.beginRequest()
        await chat.statusBar.setProcessing(true)
        await chat.interactiveReader.setPanelProcessing(true)
    }
}
