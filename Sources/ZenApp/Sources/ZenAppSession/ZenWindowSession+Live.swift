//
//  ZenWindowSession+Live.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 27/12/26.
//
//  What Live does in a session of the window: a line it sends, and its
//  answer to a request. And the notices its own session is told.
//

import Foundation
import ZenCODECore

/// What became of a line Live sent to a session.
enum ZenLineSubmission: Equatable, Sendable {
    /// It runs now, as the line of the session or beside it.
    case started
    /// It waits in the queue, at this position from 1.
    case queued(position: Int)
    /// It was not taken, for this reason; the session shows nothing of it.
    case refused(String)
}

/// What a stop of Live ended.
enum ZenLiveStop: Equatable, Sendable {
    /// The turn, with the sub-agents.
    case turn
    /// The line that ran no turn, with its text when it is a submitted one.
    /// `wasWaiting` for an answer, it is cancelled; else it only starts no turn.
    case line(String?, wasWaiting: Bool)
    case nothing
}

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
    func submitFromLive(_ line: String) -> ZenLineSubmission {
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
            || ZenLiveSessionTools.workCommands.contains(ZenLineRoute.commandToken(of: text))
    }

    /// Whether only the user can answer `request`: what ``ZenLiveAnswer`` has no
    /// answer for, and any request that neither a line of Live nor a turn
    /// opened, such as the menu of a command of the user.
    func isUserOnly(_ request: ChatPendingRequest) -> Bool {
        request.kind.isUserOnly || lines.origin(ofRequest: request.id) != .live
    }

    /// Answers `request` for Live; `false` when it is not waiting any more, or
    /// only the user can (``isUserOnly(_:)``).
    func answer(_ request: ChatPendingRequest, with answer: ZenLiveAnswer) async -> Bool {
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
            if running.isAnsweredByLive, !reply.isFailure, ZenLiveSessionTools.menuCommands.contains(line) { return }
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

extension ChatPendingRequest.Kind {
    /// Live cannot answer it (``ZenLiveAnswer``), whoever opened it.
    var isUserOnly: Bool {
        switch self {
        case .chooseOne, .chooseMany, .readLine: false
        case .toolConsent, .workspaceAccess, .pickAttachment, .pickAttachments, .chooseManyWithFocus: true
        }
    }
}

/// An answer Live gives to a request of a session: an option, options, or
/// words. Consents, folder access, and attachments are not among them, so no
/// call of a tool can give one: only the user does, in the app.
enum ZenLiveAnswer: Sendable {
    static let userOnlyText = "Only the user can decide this request, in the app. Ask the user to look at it there."

    case choice(ChatChoiceItem)
    case choices([ChatChoiceItem])
    case text(String)

    /// The answer to a request of `kind`. An option is named by its id or its
    /// title; one alone may come as `text`. Throws when `kind` is not one that
    /// Live answers, or when the arguments do not answer it.
    init(to kind: ChatPendingRequest.Kind, choices: [String], text: String?) throws {
        switch kind {
        case let .chooseOne(_, items, _):
            let chosen = try Self.options(choices, or: text, among: items)
            guard let option = chosen.first, chosen.count == 1 else {
                throw ZenLiveToolError("This request takes one option only.")
            }
            self = .choice(option)
        case let .chooseMany(_, items, _):
            self = .choices(try Self.options(choices, or: text, among: items))
        case .readLine:
            guard let text else {
                throw ZenLiveToolError("This request takes words: give them in “text”.")
            }
            self = .text(text.split(whereSeparator: \.isNewline).joined(separator: " "))
        case .toolConsent, .workspaceAccess, .pickAttachment, .pickAttachments, .chooseManyWithFocus:
            throw ZenLiveToolError(Self.userOnlyText)
        }
    }

    var requestAnswer: ChatPendingRequest.Answer {
        switch self {
        case let .choice(option): .choice(option.id)
        case let .choices(options): .choices(Set(options.map(\.id)))
        case let .text(text): .text(text)
        }
    }

    /// What was answered, for the model.
    var summary: String {
        switch self {
        case let .choice(option): ZenLiveQuote.line(option.title)
        case let .choices(options): options.map { ZenLiveQuote.line($0.title) }.joined(separator: ", ")
        case let .text(text): ZenLiveQuote.line(text)
        }
    }

    private static func options(
        _ choices: [String],
        or text: String?,
        among items: [ChatChoiceItem]
    ) throws -> [ChatChoiceItem] {
        let names = choices.isEmpty ? [text].compactMap(\.self) : choices
        guard !names.isEmpty else {
            throw ZenLiveToolError("Give the chosen option in “choices”. \(ZenLiveSessionText.options(items))")
        }
        return try names.map { name in
            if let item = items.first(where: { $0.id == name }) {
                return item
            }
            let named = ZenLiveNames.matches(name, in: items) { [$0.id, ZenLiveSessionText.optionID($0), $0.title] }
            guard let item = named.first else {
                throw ZenLiveToolError(
                    "\(ZenLiveQuote.line(name)) is not an option of this request. \(ZenLiveSessionText.options(items))"
                )
            }
            guard named.count == 1 else {
                throw ZenLiveToolError(
                    "\(ZenLiveQuote.line(name)) names more than one option: give the id. "
                        + ZenLiveSessionText.options(named)
                )
            }
            return item
        }
    }
}
