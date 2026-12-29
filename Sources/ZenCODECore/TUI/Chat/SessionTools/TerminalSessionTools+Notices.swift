//
//  TerminalSessionTools+Notices.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  What this session is told of those it opened: a row on screen at once, and a
//  turn of its own, whose prompt does not show, once it is free.
//

import Foundation
import ZenCODERuntime

extension TerminalSessionTools {
    /// What happens in this time goes in one turn.
    private static let gatheringTime: Duration = .milliseconds(500)
    /// After a spoken answer the user can start to speak again at once: the
    /// notices wait this long more.
    private static let voiceQuietTime: Duration = .seconds(1)

    /// Whether the model has the tools now: `/tools` and the agent decide.
    private var isGroupActive: Bool {
        chat?.selectedToolKeys.contains(TerminalToolSelectionCatalog.sessionsKey) == true
    }

    // MARK: - What happens

    func tell(_ event: SessionLinkEvent, of session: Session) async {
        if isGroupActive {
            notices.receive(event, from: session.id, headline: session.headline)
            if event.startsTurn {
                gather()
            }
        } else {
            notices = TerminalSessionNotices()
        }
        if event.isNotice {
            await show(event.label, of: session)
        }
    }

    func tellClosing(of session: Session) async {
        if isGroupActive {
            notices.sessionDidClose(session.id, headline: session.headline)
        }
        await show("was closed", of: session)
    }

    /// Writes `label`, what happened in `session`, on a row of its own.
    private func show(_ label: String, of session: Session) async {
        let name = Self.plain(session.projectName, limit: 40)
        let title = session.title.map { " · \(Self.plain($0, limit: 40))" } ?? ""
        await chat?.renderCoordinator.writeSessionNotice(
            "ZenCODE: [\(name)\(title)] \(Self.plain(label, limit: 120))."
        )
    }

    /// `text` on one line, with nothing that a terminal would obey.
    private static func plain(_ text: String, limit: Int) -> String {
        String(SessionToolQuote.line(text, limit: limit).dropFirst().dropLast())
    }

    private func gather() {
        guard gathering == nil else { return }
        gathering = Task(name: "ZenCODE.TUI.session-notices") { [weak self] in
            await self?.waitForLiveVoice()
            try? await Task.sleep(for: Self.gatheringTime)
            guard !Task.isCancelled, let self else { return }
            gathering = nil
            areNoticesReady = true
            await chat?.loopEventQueue?.sendWithBackpressure(.sessionNoticesReady)
        }
    }

    /// Waits while live voice is busy, then ``voiceQuietTime`` more, and again
    /// when it got busy in that time. Without a busy voice it returns at once.
    private func waitForLiveVoice() async {
        while chat?.isLiveVoiceBusy == true {
            repeat {
                try? await Task.sleep(for: Self.gatheringTime)
                guard !Task.isCancelled else { return }
            } while chat?.isLiveVoiceBusy == true
            try? await Task.sleep(for: Self.voiceQuietTime)
        }
    }

    // MARK: - The turn that tells it

    /// The prompt of a turn that tells what is held, for the loop, which is free
    /// and starts it now; `nil` when there is nothing to tell.
    func beginNoticeTurn() -> String? {
        guard areNoticesReady else { return nil }
        areNoticesReady = false
        guard isGroupActive else {
            notices = TerminalSessionNotices()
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
