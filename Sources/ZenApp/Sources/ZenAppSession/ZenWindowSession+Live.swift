//
//  ZenWindowSession+Live.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 27/12/26.
//
//  What Live does in a session of the window: a line it sends, and its
//  answer to a request. And the notices its own session is told, and what
//  `sessions.status` and `sessions.read` are told of a session.
//

import Foundation
import ZenCODECore

/// What became of a notice told to Live.
enum ZenNoticeOutcome: Sendable {
    /// The model got it; when its turn failed, it had begun to answer.
    case told
    /// Live did not take it, and shows nothing of it.
    case notTaken
    /// The user stopped it before the model got it.
    case stopped
}

extension ZenWindowSession {
    /// Routes `line` as a submitted line (``ZenLineRoute``), without touching
    /// the draft, the history, or the selected tab. A line the session would
    /// refuse now is refused here, so no row of the transcript tells it.
    func submitFromLive(_ line: String) -> SessionToolSubmission {
        guard !isDrivenFromTelegram else { return .refused(Self.dormantRefusalText) }
        let route = currentRoute(for: line)
        switch route {
        case let .refuse(message):
            return .refused(message)
        case .queue where queuedLines.count >= Self.queueCapacity:
            return .refused(ChatSessionNoticeText.promptQueueFullText(isPromptRunning: isLineRunning))
        case .run, .runBeside, .queue:
            self.route(line, origin: .live)
        }
        return route == .queue && !queuedLines.isEmpty ? .queued(position: queuedLines.count) : .started
    }

    /// Whether the line that runs is in a turn.
    var isLineInTurn: Bool {
        lineStop?.turn != nil || adoptedTelegramPromptID != nil
    }

    /// Whether the line that runs is in a turn or about to start one; `false`
    /// for a command or an offer, which may ask the user something.
    var isLineOfWork: Bool {
        guard !isLineInTurn else { return true }
        guard let text = lines.exclusive?.text else { return false }
        return !text.hasPrefix("/")
            || SessionToolPrompt.workCommands.contains(ZenLineRoute.commandToken(of: text))
    }

    /// Whether only the user can answer `request`: what ``SessionToolAnswer``
    /// has no answer for, and any request that neither a line of Live nor a
    /// turn opened, such as the menu of a command of the user.
    func isUserOnly(_ request: ChatPendingRequest) -> Bool {
        request.kind.isUserOnly || lines.origin(ofRequest: request.id) != .live
    }

    /// Answers `request` for Live; `false` when it is not waiting any more, or
    /// only the user can (``isUserOnly(_:)``).
    func answer(_ request: ChatPendingRequest, with answer: SessionToolAnswer) async -> Bool {
        guard !isUserOnly(request) else { return false }
        // Read before the answer: the request and its line may end meanwhile.
        let lineID = lines.lineID(ofRequest: request.id)
        lines.setAnsweredByLive(true, line: lineID)
        let isAnswered = await ZenWindowSteps.answer(
            request.id, with: answer.requestAnswer, in: sessionHost, slotID: slotID
        )
        if !isAnswered {
            lines.setAnsweredByLive(false, line: lineID)
        }
        return isAnswered
    }

    /// Tells Live what its `line` answered when it started no turn, since Live
    /// said that the work started. A line that Live stopped is no news, nor is
    /// a menu it answered that ended well.
    func lineOfLiveDidEnd(_ line: String, reply: ZenLineReply, stop: ZenLineStop) {
        // Else it ran beside the line of the executor.
        if stop === lineStop, let running = lines.exclusive {
            guard !running.isStoppedByLive else { return }
            if running.isAnsweredByLive, !reply.isFailure, SessionToolPrompt.menuCommands.contains(line) { return }
        }
        runtime?.live.notices.lineDidEnd(line, reply: reply, in: self)
    }

    /// Whether the last message the session showed says that a turn was stopped.
    var showsStoppedTurn: Bool {
        for item in transcript.reversed() {
            if case let .local(text, _) = item.content {
                return text == Self.turnCancelledText
            }
        }
        return false
    }

    /// Runs `notice` as the line of the Live session, a turn whose prompt does
    /// not show (``ZenLiveNotices``).
    func tell(_ notice: String) async -> ZenNoticeOutcome {
        await withCheckedContinuation { told in
            startExclusive(.app) { [weak self] stop in
                told.resume(returning: await self?.runNotice(notice, stop: stop) ?? .notTaken)
            }
        }
    }

    private func runNotice(_ notice: String, stop: ZenLineStop) async -> ZenNoticeOutcome {
        guard !isClosed, let controller = await sessionHost.incarnation(in: slotID)?.controller, !isClosed else {
            return .notTaken
        }
        let outcome = await runTurn(
            prompt: notice,
            purpose: .normal,
            typedByOperator: false,
            stop: stop,
            controller: controller,
            showsFailure: false
        )
        if case .finished = outcome { return .told }
        let untold = stop.isRequested ? ZenNoticeOutcome.stopped : .notTaken
        guard case .failed = outcome, let log = await sessionHost.reducer(in: slotID)?.snapshot.log,
              // Its own turn: one of the voice may have started since.
              let start = log.lastIndex(where: {
                  if case .userPrompt(notice, _, _) = $0.kind { true } else { false }
              }) else { return untold }
        let isTold = log[start...].contains { entry in
            guard entry.turnID == log[start].turnID else { return false }
            return switch entry.kind {
            // Told again, the user would hear it twice. Reasoning is not heard.
            case .assistantText, .toolCallStarted: true
            // The model was asked: enough for a turn the user stopped. A
            // failure ends so also when the provider is busy or out of reach.
            case .turnPhase(.ended): stop.isRequested
            default: false
            }
        }
        return isTold ? .told : untold
    }
}

extension SessionToolFacts {
    /// `session` as it is now.
    @MainActor
    init(_ session: ZenWindowSession, id: String, headline: String) {
        let snapshot = session.snapshot.flatMap { $0.epoch == session.current.epoch ? $0 : nil }
        self.init(
            id: id,
            headline: headline,
            surface: .app,
            isLineRunning: session.isLineRunning,
            queue: session.queuedLines.map(\.text),
            snapshot: snapshot,
            userOnlyRequestIDs: Set(snapshot?.pendingRequests.filter(session.isUserOnly).map(\.id) ?? []),
            notes: Self.notes(in: session.transcript),
            messages: session.sharedChat.messages,
            participants: session.sharedChatParticipants
        )
    }

    /// The last two messages the session showed after its last turn, quoted:
    /// how it failed, what a command answered.
    static func notes(in transcript: [ZenTranscriptItem]) -> [String] {
        var notes: [String] = []
        for item in transcript.reversed() {
            guard notes.count < 2 else { break }
            let text: String
            switch item.content {
            case let .local(message, _): text = message
            case let .notice(notice): text = ChatSessionNoticeText.text(for: notice)
            case let .workflowNotice(notice): text = ChatSessionNoticeText.text(for: notice)
            case .userPrompt, .assistantText, .thought, .toolCall: return notes.reversed()
            case .commandLine, .fileArtifacts, .contextCompaction, .fileChangeSummary: continue
            }
            // Said above already.
            if text != ZenWindowSession.turnCancelledText {
                notes.append(SessionToolQuote.line(text, limit: 240))
            }
        }
        return notes.reversed()
    }
}
