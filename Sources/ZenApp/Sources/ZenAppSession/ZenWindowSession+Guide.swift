//
//  ZenWindowSession+Guide.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 30/12/26.
//
//  What the `sessions.*` tools do in a session of the window. In a guided one:
//  a line of its guide, and its answer to a request, and what
//  `sessions.status` and `sessions.read` are told. In the one that guides: its
//  tools, and the turn that tells it what happened in the others.
//

import Foundation
import ZenCODECore

/// What became of the turn that tells a session what happened in those it
/// guides (``ZenWindowSession/tell(_:)``).
enum ZenNoticeTurn: Sendable {
    /// The model was told: the turn completed, the user stopped it, or it
    /// failed once the model had begun to answer.
    case told
    /// The turn failed before the model answered.
    case failed
    /// No turn started.
    case notStarted
}

extension ZenWindowSession {
    // MARK: - Guided

    /// Routes `line` as a submitted line (``ZenLineRoute``), without touching
    /// the draft, the history, or the selected tab. A line the session would
    /// refuse now is refused here, so no row of the transcript tells it. But a
    /// `/exit` waits in the queue while a line runs, as a prompt does: it ends
    /// the session after the work ahead of it, and interrupts none of it.
    func submitFromGuide(_ line: String) -> SessionToolSubmission {
        guard !isDrivenFromTelegram else { return .refused(Self.dormantRefusalText) }
        let isExitToQueue = line == SessionToolPrompt.exitCommand && isLineRunning
        let route: ZenLineRoute = isExitToQueue ? .queue : currentRoute(for: line)
        switch route {
        case let .refuse(message):
            return .refused(message)
        case .queue where queuedLines.count >= Self.queueCapacity:
            return .refused(ChatSessionNoticeText.promptQueueFullText(isPromptRunning: isLineRunning))
        case .queue:
            enqueue(line, origin: .guide)
        case .run, .runBeside:
            self.route(line, origin: .guide)
        }
        return route == .queue && !queuedLines.isEmpty ? .queued(position: queuedLines.count) : .started
    }

    /// No session guides this one any more. What the guide left in the queue
    /// still runs, as nobody's, and so does the line that runs: another guide
    /// must not take them for its own.
    func guideDidLeave() {
        guidedBy = nil
        for index in queuedLines.indices where queuedLines[index].origin == .guide {
            queuedLines[index].origin = .app
        }
        lines.guideDidLeave()
    }

    /// Whether the line that runs, sent by `origin`, is still the guide's: a
    /// guide that left owns none. Its lines run in the executor, none beside it.
    func isStillOfGuide(_ origin: ZenLineOrigin) -> Bool {
        origin == .guide && lines.exclusive?.origin == .guide
    }

    /// Whether a plain line sent by `origin` would answer a question that waits
    /// for the user, one not of a turn of its guide: it does not run then.
    func awaitsReplyOfUser(to origin: ZenLineOrigin, controller: ChatSessionController) async -> Bool {
        guard origin != .user else { return false }
        if isStillOfGuide(origin), guidedBy?.isLastTurnOfGuide(in: self) == true { return false }
        return await controller.awaitsReply()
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
    /// has no answer for, and any request that neither a line of the guide nor
    /// a turn opened, such as the menu of a command of the user.
    func isUserOnly(_ request: ChatPendingRequest) -> Bool {
        request.kind.isUserOnly || lines.origin(ofRequest: request.id) != .guide
    }

    /// The requests of `snapshot` that only the user can answer.
    func userOnlyRequestIDs(in snapshot: ChatSessionSnapshot) -> Set<UUID> {
        // A guide may read a request before the window saw its snapshot.
        lines.update(with: snapshot.pendingRequests, runsTurn: isLineInTurn)
        return Set(snapshot.pendingRequests.filter(isUserOnly).map(\.id))
    }

    /// Answers `request` for the guide; `false` when it is not waiting any more,
    /// or only the user can (``isUserOnly(_:)``).
    func answer(_ request: ChatPendingRequest, with answer: SessionToolAnswer) async -> Bool {
        guard !isUserOnly(request) else { return false }
        return await ZenWindowSteps.answer(
            request.id, with: answer.requestAnswer, in: sessionHost, slotID: slotID
        )
    }

    // MARK: - Guiding

    /// Reads now whether the session has the `sessions.*` tools: the status
    /// facts follow a change of the selection a moment later.
    func refreshSessionTools() async -> Bool {
        guard let isOffered = await ZenWindowSteps.offersSessionTools(in: sessionHost, slotID: slotID),
              !isClosed else { return false }
        sessionToolsDidChange(to: isOffered)
        return isOffered
    }

    /// Publishes ``hasSessionTools``. A session that lost the tools guides no
    /// other, and keeps live voice no more.
    func sessionToolsDidChange(to isOffered: Bool) {
        guard hasSessionTools != isOffered else { return }
        hasSessionTools = isOffered
        guard !isOffered else { return }
        guide.release()
        runtime?.sessionToolsDidEnd()
    }

    /// Nothing runs or waits here, a turn of the voice included, the app
    /// drives the session, and `/exit` asks nothing.
    var isIdle: Bool {
        !isClosed && closeQuestion == nil && !isLineRunningOrWaiting && !isGenerating && !isDrivenFromTelegram
    }

    /// The live voice of this session is in a turn, or speaks its answer.
    var isLiveVoiceBusy: Bool {
        hasLiveVoice && (isGenerating || voiceState.isSpeaking)
    }

    /// Runs `notice` as the line of the session, a turn whose prompt does not
    /// show (``ZenSessionGuide``). Nothing suspends before the line starts, and
    /// no line starts unless the session is free (``isIdle``).
    func tell(_ notice: String) async -> ZenNoticeTurn {
        guard isIdle else { return .notStarted }
        return await withCheckedContinuation { told in
            startExclusive(.app) { [weak self] stop in
                told.resume(returning: await self?.runNoticeTurn(notice, stop: stop) ?? .notStarted)
            }
        }
    }

    private func runNoticeTurn(_ notice: String, stop: ZenLineStop) async -> ZenNoticeTurn {
        guard !isClosed, let controller = await sessionHost.incarnation(in: slotID)?.controller, !isClosed else {
            return .notStarted
        }
        let outcome = await runTurn(
            prompt: notice,
            purpose: .normal,
            typedByOperator: false,
            stop: stop,
            controller: controller
        )
        switch outcome {
        case .finished: return .told
        case .refused: return .notStarted
        case .cancelledBeforeStart: return stop.isRequested ? .told : .notStarted
        case .failed:
            guard outcome.failure?.isCancellation != true else { return .told }
            return await didAnswer(notice) ? .told : .failed
        }
    }

    /// Whether the model wrote something, or called a tool, in the turn of
    /// `prompt`. Reasoning is no answer.
    private func didAnswer(_ prompt: String) async -> Bool {
        let log = await ZenWindowSteps.snapshot(in: sessionHost, slotID: slotID)?.log ?? []
        guard let start = log.last(where: {
            if case .userPrompt(prompt, _, _) = $0.kind { true } else { false }
        }) else { return false }
        return log.contains { entry in
            guard entry.turnID == start.turnID else { return false }
            return switch entry.kind {
            case .assistantText, .toolCallStarted: true
            default: false
            }
        }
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
            userOnlyRequestIDs: snapshot.map(session.userOnlyRequestIDs) ?? [],
            notes: Self.notes(in: session.transcript),
            messages: session.sharedChat.roomMessages,
            participants: session.sharedChatParticipants
        )
    }

    /// The last two messages the session showed after its last turn, quoted:
    /// how it failed, what a command answered.
    private static func notes(in transcript: [ZenTranscriptItem]) -> [String] {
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
