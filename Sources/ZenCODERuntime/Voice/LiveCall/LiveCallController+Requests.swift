//
//  LiveCallController+Requests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 03/01/27.
//
//  What the user asks the session for during a GPT-Live call, and what the
//  session does, which the model of the call is told.
//

import Foundation
import ToolCore

extension LiveCallController {
    /// A delegation of the model. Only the call that made it knows its ID.
    struct Delegation: Sendable {
        let callID: UUID
        let id: String
    }

    /// A request whose turn did not start yet.
    struct PendingRequest: Sendable {
        let delegation: Delegation
        /// What was said since the request before it.
        let exchange: [SpokenTurn]
        var isQueued = false
    }

    /// The turn of the session that runs now.
    struct Turn: Sendable {
        /// The request that started the turn; `nil` when it was not made by voice.
        var request: PendingRequest?
        /// The requests that the turn was handed while it ran, in order.
        var forwarded: [(id: UUID, request: PendingRequest)] = []
        /// Whether the session told that the turn started: a request may be
        /// handed to it before that is heard.
        var hasStarted = false
        var isAnswered = false

        /// The last delegation that the turn answers; `nil` when nothing in it
        /// was asked for by voice.
        var delegation: Delegation? { (forwarded.last?.request ?? request)?.delegation }
    }

    /// What the controller does about the session: one thing at a time, in
    /// order, so that what the session did with a request is known before what
    /// happened next.
    enum SessionWork: Sendable {
        case request(ChatSpokenRequest)
        case event(LiveCallSessionEvent)
    }

    /// A text for the model that its call did not get yet.
    struct WaitingText: Sendable {
        let id = UUID()
        let text: String
        let channel: LiveCallTextChannel
        let delegation: Delegation?
    }

    private static let maximumExchangeTurns = 100
    private static let maximumWaitingTexts = 16

    // MARK: - Requests

    /// Asks the session for what the model delegated: `text`, or the last words
    /// of the user when it is blank. A delegation that is repeated does nothing.
    func delegate(_ text: String, id: String, in callID: UUID) async {
        guard call?.id == callID, call?.delegationIDs.insert(id).inserted == true else {
            return
        }
        let delegation = Delegation(callID: callID, id: id)
        let exchange = takeExchange()
        let words = text.nilIfBlank ?? exchange.last { $0.speaker == .user }?.text.nilIfBlank
        guard let words else {
            // Words that a request already took are not asked for twice.
            self.exchange = exchange
            await say(Self.nothingAskedNote, on: .speakable, answering: delegation)
            return
        }
        let request = ChatSpokenRequest(text: words, turnInstruction: Self.turnInstruction(exchange: exchange))
        requests[request.id] = PendingRequest(delegation: delegation, exchange: exchange)
        sessionWork.yield(.request(request))
    }

    /// What was said since the last request, the turn that the user did not
    /// finish included: the model may delegate before it ends.
    private func takeExchange() -> [SpokenTurn] {
        var taken = exchange
        exchange = []
        if let words = call?.unfinishedWords.nilIfBlank {
            taken.append(SpokenTurn(speaker: .user, text: words))
            call?.unfinishedWords = ""
            call?.isTurnShared = true
        }
        return taken
    }

    /// Keeps a turn that ended for the next request, without the words that the
    /// last one took.
    func addToExchange(_ turn: SpokenTurn) {
        var text = turn.text
        if turn.speaker == .user, let call {
            if call.isTurnShared {
                text = call.unfinishedWords
            }
            self.call?.unfinishedWords = ""
            self.call?.isTurnShared = false
        }
        guard let words = text.nilIfBlank else {
            return
        }
        exchange = (exchange + [SpokenTurn(speaker: turn.speaker, text: words)]).suffix(Self.maximumExchangeTurns)
    }

    /// Tells the model what the session did with the request `id`.
    func handle(_ outcome: ChatSpokenRequestOutcome, of id: UUID) async {
        guard isActive, let pending = requests[id] else {
            return
        }
        switch outcome {
        case .started:
            await say(Self.startedNote, on: .commentary, answering: pending.delegation)
        case let .queued(position):
            requests[id]?.isQueued = true
            await say(Self.queuedNote(position: position), on: .commentary, answering: pending.delegation)
        case .forwarded:
            requests[id] = nil
            turn = turn ?? Turn()
            turn?.forwarded.append((id, pending))
            turn?.isAnswered = false
            await say(Self.forwardedNote, on: .commentary, answering: pending.delegation)
        case let .refused(reason):
            requests[id] = nil
            // The session did not get it, so the next request tells it.
            exchange = pending.exchange + exchange
            await say(Self.refusedNote(reason: reason), on: .speakable, answering: pending.delegation)
        }
    }

    // MARK: - Session

    /// Takes what happens in the session. It returns at once, and the events are
    /// handled in the order of the calls. Once the controller ended, and while
    /// it is paused, nothing is said about them.
    nonisolated func receive(_ event: LiveCallSessionEvent) {
        sessionWork.yield(.event(event))
    }

    func handle(_ event: LiveCallSessionEvent) async {
        guard isActive else {
            return
        }
        switch event {
        case let .turnStarted(requestID):
            let request = requestID.flatMap { requests.removeValue(forKey: $0) }
            let forwarded = turn.map { $0.hasStarted ? [] : $0.forwarded } ?? []
            turn = Turn(request: request, forwarded: forwarded, hasStarted: true)
            if request == nil {
                await say(Self.turnStartedNote, on: .commentary)
            } else if request?.isQueued == true {
                await say(Self.startedNote, on: .commentary, answering: request?.delegation)
            }
        case let .requestReturned(requestID, outcome):
            // What the turn says from now on does not answer a request it was
            // handed. No turn started for any other one.
            if let index = turn?.forwarded.firstIndex(where: { $0.id == requestID }) {
                requests[requestID] = turn?.forwarded.remove(at: index).request
            }
            await handle(outcome, of: requestID)
        case let .textBlock(text):
            await report(text, as: Self.textBlockHeading, on: .commentary)
        case let .operatorMessage(text):
            await report(text, as: Self.operatorMessageHeading, on: .speakable)
        case let .finalAnswer(text):
            if await report(text, as: Self.finalAnswerHeading, on: .speakable) {
                turn?.isAnswered = true
            }
        case let .consentPending(toolName):
            await say(Self.consentNote(toolName: toolName), on: .speakable, answering: turn?.delegation)
        case let .turnEnded(end):
            await endTurn(end)
        }
    }

    /// Tells the model `text`, which the session wrote, unless it is blank.
    @discardableResult
    private func report(_ text: String, as heading: String, on channel: LiveCallTextChannel) async -> Bool {
        guard text.nilIfBlank != nil else {
            return false
        }
        await say("\(heading)\n\(text)", on: channel, answering: turn?.delegation)
        return true
    }

    private func endTurn(_ end: LiveCallSessionEvent.TurnEnd) async {
        let ended = turn
        turn = nil
        // The user may have waited in silence for all the turn.
        touch()
        switch end {
        case .completed:
            // Whoever asked still waits for an answer.
            if let ended, !ended.isAnswered {
                await say(Self.noAnswerNote, on: .speakable, answering: ended.delegation)
            }
        case .stoppedByUser:
            await say(Self.stoppedNote, on: .commentary, answering: ended?.delegation)
        case let .failed(reason):
            await say("\(Self.failureHeading)\n\(reason)", on: .speakable, answering: ended?.delegation)
        }
    }

    // MARK: - Texts for the model

    /// Gives `text` to the model, as soon as it can have it. Without a call only
    /// what has to be said waits for the next one; while the user paused the
    /// call nothing does, because a call starts from the recent conversation.
    private func say(
        _ text: String,
        on channel: LiveCallTextChannel,
        answering delegation: Delegation? = nil
    ) async {
        guard isActive, !isPaused, call != nil || channel == .speakable else {
            return
        }
        waitingTexts.append(WaitingText(text: Self.fitted(text), channel: channel, delegation: delegation))
        if waitingTexts.count > Self.maximumWaitingTexts {
            waitingTexts.remove(at: waitingTexts.firstIndex { $0.channel == .commentary } ?? 0)
        }
        await sendTexts()
    }

    /// Sends the texts that wait, in order, as far as the call takes them. What
    /// it does not take waits for the next reading of the session, or for the
    /// next call.
    func sendTexts() async {
        guard !isSendingTexts else {
            return
        }
        isSendingTexts = true
        defer { isSendingTexts = false }
        while let call, call.reach == .ready, let text = waitingTexts.first {
            // An answer that the user interrupted is still silenced, and this
            // one has to be heard.
            guard text.channel == .commentary || !isSilenced else {
                return
            }
            let delegation = text.delegation.flatMap { $0.callID == call.id ? $0.id : nil }
            let isSent = (try? await call.channel.append(
                text.text, channel: text.channel, delegationID: delegation
            )) != nil
            // A call that ended meanwhile may have taken the text away with it.
            guard self.call?.id == call.id else {
                continue
            }
            guard isSent else {
                return
            }
            if waitingTexts.first?.id == text.id {
                waitingTexts.removeFirst()
            }
        }
    }

    /// The control channel of the call can take texts from now on.
    func becomeReady() async {
        call?.reach = .ready
        await sendTexts()
    }
}
