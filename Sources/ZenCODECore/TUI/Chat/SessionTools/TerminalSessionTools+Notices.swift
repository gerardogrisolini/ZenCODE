//
//  TerminalSessionTools+Notices.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  What this session is told of those it opened: a row on screen at once, and a
//  turn of its own, whose prompt does not show, once it is free. The messages
//  of their shared chats go to the reader of this one. While Telegram drives the
//  terminal its user is not at the computer: the chat asks what only they can
//  decide in those sessions, and the turns of the notices start from there.
//

import Foundation
import ZenCODERuntime

extension TerminalSessionTools {
    /// Whether the model has the tools now: `/tools` and the agent decide.
    private var isGroupActive: Bool {
        chat?.chatSession.offersSessionTools == true
    }

    /// Whether Telegram drives the terminal now.
    private var isTelegramDriving: Bool {
        guard let chat else { return false }
        return chat.sessionHost.activeChannel(in: chat.terminalSlotID) == .telegram
    }

    // MARK: - What happens

    func tell(_ event: SessionToolEvent, of session: Session) async {
        guard !hasChatEnded else { return }
        // The user decides it, not the model: also without the tools.
        let isAskedInTelegram = updateGuidedRequests(for: event, of: session)
        if isGroupActive {
            // What the Telegram chat asks needs no notice.
            if !isAskedInTelegram {
                // With voice on, or with Telegram driving, the user may not be
                // at the screen: a turn tells also what only they can decide.
                let startsTurnForUser = chat?.isVoiceActive == true || isTelegramDriving
                notices.receive(
                    event,
                    from: session.id,
                    headline: session.headline,
                    startsTurnForUser: startsTurnForUser
                )
                if event.startsTurn || (startsTurnForUser && event.isNotice) {
                    gather()
                }
            }
            if let chatMessage = event.chat {
                showInSharedChat(chatMessage, of: session)
            }
        } else {
            notices = SessionToolNotices()
            chatMessages = []
        }
        if event.isNotice {
            await show(event.label, of: session)
        }
    }

    /// Keeps in the terminal's slot what only the user can decide in `session`,
    /// until it ends there: the Telegram chat asks it while it drives the
    /// terminal, now or after a later `/telegram on`. Returns whether the chat
    /// asks the request of `event` now.
    private func updateGuidedRequests(for event: SessionToolEvent, of session: Session) -> Bool {
        guard let chat else { return false }
        if event.kind == .requestEnded, let id = event.request.flatMap(UUID.init(uuidString:)) {
            chat.sessionHost.removeGuidedRequest(id, in: chat.terminalSlotID)
        }
        guard let request = event.userRequest else { return false }
        return chat.sessionHost.addGuidedRequest(
            request,
            of: session.id,
            named: SessionToolNoticeText.screenName(project: session.projectName, title: session.title),
            in: chat.terminalSlotID
        ) { [peer = session.peer] answer in
            peer.sendDecision(answer, forRequest: request.id)
        }
    }

    func tellClosing(of session: Session) async {
        if let chat {
            chat.sessionHost.removeGuidedRequests(of: session.id, in: chat.terminalSlotID)
        }
        guard !hasChatEnded else { return }
        if isGroupActive {
            notices.sessionDidClose(session.id, headline: session.headline)
        }
        await show("was closed", of: session)
    }

    /// Writes `label`, what happened in `session`, on a row of its own.
    private func show(_ label: String, of session: Session) async {
        let line = SessionToolNoticeText.screenLine(project: session.projectName, title: session.title, label: label)
        await chat?.renderCoordinator.writeSessionNotice("ZenCODE: \(line)")
    }

    /// Holds `chatMessage`, of the shared chat of `session`, for the reader of
    /// this session, and wakes the loop, which alone touches its buffer. The
    /// wake is not waited for: a loop busy with a menu must not hold back the
    /// events of the link.
    private func showInSharedChat(_ chatMessage: SessionToolChatMessage, of session: Session) {
        // The sender comes first: a long label is cut on the right.
        let name = SessionToolNoticeText.screenName(project: session.projectName, title: session.title)
        chatMessages.append(SessionToolChatMessage(
            message: chatMessage.message,
            route: "\(chatMessage.route) \(name)"
        ))
        // The reader keeps no more than these.
        if chatMessages.count > SharedChatReadingBuffer.capacity {
            chatMessages.removeFirst(chatMessages.count - SharedChatReadingBuffer.capacity)
        }
        wakeForChatMessages()
    }

    private func wakeForChatMessages() {
        guard chatWake == nil, let queue = chat?.loopEventQueue else { return }
        chatWake = Task(name: "ZenCODE.TUI.session-shared-chat") { [weak self] in
            let isSent = await queue.sendWithBackpressure(.guidedSharedChatReady)
            if !isSent {
                self?.chatWake = nil
            }
        }
    }

    /// The messages waiting for the reader, which are the loop's from now on;
    /// none once the model lost the tools.
    func takeChatMessages() -> [SessionToolChatMessage] {
        let taken = isGroupActive ? chatMessages : []
        chatMessages = []
        chatWake = nil
        return taken
    }

    private func gather() {
        guard gathering == nil else { return }
        gathering = Task(name: "ZenCODE.TUI.session-notices") { [weak self] in
            await self?.waitForLiveVoice()
            try? await Task.sleep(for: SessionToolNotices.gatheringTime)
            guard !Task.isCancelled, let self else { return }
            gathering = nil
            areNoticesReady = true
            await chat?.loopEventQueue?.sendWithBackpressure(.sessionNoticesReady)
        }
    }

    /// Waits while live voice is busy, then ``SessionToolNotices/voiceQuietTime``
    /// more, and again when it got busy in that time. Without a busy voice it returns at once.
    private func waitForLiveVoice() async {
        while chat?.isLiveVoiceBusy == true {
            repeat {
                try? await Task.sleep(for: SessionToolNotices.gatheringTime)
                guard !Task.isCancelled else { return }
            } while chat?.isLiveVoiceBusy == true
            try? await Task.sleep(for: SessionToolNotices.voiceQuietTime)
        }
    }

    // MARK: - The turn that tells it

    /// The prompt of a turn that tells what is held, for the loop or the Telegram
    /// channel, which is free and starts it now; `nil` when there is nothing to
    /// tell, or a turn tells already.
    func beginNoticeTurn() -> String? {
        guard areNoticesReady, !isTellingNotices else { return nil }
        areNoticesReady = false
        guard isGroupActive else {
            notices = SessionToolNotices()
            return nil
        }
        let prompt = notices.beginTelling()
        isTellingNotices = prompt != nil
        return prompt
    }

    /// The turn could not start: the loop tries again after its next event, the
    /// channel once it is free.
    func noticeTurnDidNotStart() {
        endTelling(isTold: false)
        areNoticesReady = true
    }

    /// The loop could not start the turn while live voice is busy: the notices
    /// wait for it to be quiet, and gathering starts again.
    func postponeNotices() {
        areNoticesReady = false
        gather()
    }

    /// The turn of the loop ended with `result`. One that failed before the model
    /// began to answer told nothing: its notices wait for the next one that starts
    /// a turn. One that the user stopped is not told again.
    func noticeTurnDidEnd(_ result: TerminalChatGenerationResult) {
        let isTold = switch result {
        case .success: true
        case let .failure(failure): failure.isCancellation || chat?.chatSession.didAnswerLastPrompt == true
        }
        endTelling(isTold: isTold)
    }

    private func endTelling(isTold: Bool) {
        isTellingNotices = false
        notices.endTelling(isTold: isTold)
    }

    // MARK: - The turn that Telegram starts

    /// What the channel of the terminal's slot tells while Telegram drives it.
    var noticeSource: SessionToolNoticeSource {
        SessionToolNoticeSource(
            begin: { [weak self] in await self?.beginNoticeTurn() },
            end: { [weak self] outcome in await self?.telegramNoticeTurnDidEnd(outcome) }
        )
    }

    /// The turn that Telegram started ended. After `/telegram off` the terminal
    /// may have adopted it: it is closed here all the same, and only here.
    private func telegramNoticeTurnDidEnd(_ outcome: SessionToolNoticeSource.Outcome) {
        switch outcome {
        case .told: endTelling(isTold: true)
        case .failed: endTelling(isTold: false)
        case .notStarted: noticeTurnDidNotStart()
        }
        // The loop, when it drives again, may have looked while this turn told.
        if areNoticesReady, !isTelegramDriving {
            wakeForNotices()
        }
    }

    private func wakeForNotices() {
        guard let queue = chat?.loopEventQueue else { return }
        // Not waited for: the loop may be waiting for this very turn to end.
        Task(name: "ZenCODE.TUI.session-notices-wake") {
            _ = await queue.sendWithBackpressure(.sessionNoticesReady)
        }
    }
}

extension TerminalChat {
    /// Whether voice is on, live or text-to-speech, and not paused.
    fileprivate var isVoiceActive: Bool {
        let state = voiceSession.state
        return state.isOn && !state.isPaused
    }

    /// Whether live voice is busy: a live voice turn is open, or its spoken answer
    /// plays. A paused or starting voice, text-to-speech, and a `/live` call,
    /// which leaves the session model on its text turns, are not busy.
    fileprivate var isLiveVoiceBusy: Bool {
        if chatSession.isRealtimeVoiceTurnOpen { return true }
        let state = voiceSession.state
        return state.isSpeaking && !state.isTextToSpeech && !state.isLiveCall
    }
}

extension TerminalInteractivePanelLoop {
    /// Starts the turn that tells the model what happened in the sessions this
    /// one opened, once nothing else waits: no turn, no prompt in the queue, no
    /// question of the Goal or of the Planner, whose answer is the user's next
    /// line, and no answer of the live voice. While Telegram drives the slot its
    /// channel starts that turn instead (``SessionToolNoticeSource``).
    func startSessionNoticeTurnIfIdle() async {
        guard let sessionTools = chat.sessionTools, sessionTools.areNoticesReady,
              !isGenerating, lineInProgress == nil, queuedPrompts.isEmpty,
              chat.sessionHost.activeChannel(in: chat.terminalSlotID) == .primary,
              await !chat.chatSession.awaitsReply() else {
            return
        }
        // A text turn would reset the open live voice turn and lose its tool
        // results, so the notices wait for the voice.
        guard !chat.isLiveVoiceBusy else {
            sessionTools.postponeNotices()
            return
        }
        guard let prompt = sessionTools.beginNoticeTurn() else {
            return
        }
        // The rows that told it stay apart from the answer.
        await chat.writeChatError("\n")
        await startGeneration(attempt: chat.promptAttempt(prompt: prompt, origin: .notice, isUserVisible: false))
        if !isGenerating {
            sessionTools.noticeTurnDidNotStart()
        }
    }
}
