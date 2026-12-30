//
//  TerminalSessionTools+Notices.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  What this session is told of those it opened: a row on screen at once, and a
//  turn of its own, whose prompt does not show, once it is free. The messages
//  of their shared chats go to the reader of this one.
//

import Foundation
import ZenCODERuntime

extension TerminalSessionTools {
    /// Whether the model has the tools now: `/tools` and the agent decide.
    private var isGroupActive: Bool {
        chat?.chatSession.offersSessionTools == true
    }

    // MARK: - What happens

    func tell(_ event: SessionToolEvent, of session: Session) async {
        guard !hasChatEnded else { return }
        if isGroupActive {
            // With voice on the user may not be at the screen: a turn says
            // aloud also what only they can decide.
            let isVoiceActive = chat?.isVoiceActive == true
            notices.receive(
                event,
                from: session.id,
                headline: session.headline,
                startsTurnForUser: isVoiceActive
            )
            if event.startsTurn || (isVoiceActive && event.isNotice) {
                gather()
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

    func tellClosing(of session: Session) async {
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

    /// The prompt of a turn that tells what is held, for the loop, which is free
    /// and starts it now; `nil` when there is nothing to tell.
    func beginNoticeTurn() -> String? {
        guard areNoticesReady else { return nil }
        areNoticesReady = false
        guard isGroupActive else {
            notices = SessionToolNotices()
            return nil
        }
        return notices.beginTelling()
    }

    /// The loop could not start the turn: it tries again after its next event.
    func noticeTurnDidNotStart() {
        notices.endTelling(isTold: false)
        areNoticesReady = true
    }

    /// The loop could not start the turn while live voice is busy: the notices
    /// wait for it to be quiet, and gathering starts again.
    func postponeNotices() {
        areNoticesReady = false
        gather()
    }

    /// The turn ended with `result`. One that failed before the model began to
    /// answer told nothing: its notices wait for the next one that starts a turn.
    /// One that the user stopped is not told again.
    func noticeTurnDidEnd(_ result: TerminalChatGenerationResult) {
        let isTold = switch result {
        case .success: true
        case let .failure(failure): failure.isCancellation || chat?.didAnswerLastPrompt == true
        }
        notices.endTelling(isTold: isTold)
    }
}

extension TerminalChat {
    /// Whether the model wrote something, or called a tool, after the last prompt
    /// of the session.
    fileprivate var didAnswerLastPrompt: Bool {
        chatSession.transcript.reversed().prefix { $0.role != .user }.contains {
            !$0.content.isEmpty || !$0.toolCalls.isEmpty
        }
    }

    /// Whether voice is on, live or text-to-speech, and not paused.
    fileprivate var isVoiceActive: Bool {
        let state = voiceSession.state
        return state.isOn && !state.isPaused
    }

    /// Whether live voice is busy: a live voice turn is open, or its spoken answer
    /// plays. A paused or starting voice, and text-to-speech, are not busy.
    fileprivate var isLiveVoiceBusy: Bool {
        if chatSession.isRealtimeVoiceTurnOpen { return true }
        let state = voiceSession.state
        return state.isSpeaking && !state.isTextToSpeech
    }
}

extension TerminalInteractivePanelLoop {
    /// Starts the turn that tells the model what happened in the sessions this
    /// one opened, once nothing else waits: no turn, no prompt in the queue, no
    /// question of the Goal or of the Planner, whose answer is the user's next
    /// line, and no answer of the live voice. While Telegram drives the slot the
    /// notices wait too.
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
