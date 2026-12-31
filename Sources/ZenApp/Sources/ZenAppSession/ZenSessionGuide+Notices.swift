//
//  ZenSessionGuide+Notices.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 30/12/26.
//
//  What a session is told of those it guides: a row on screen at once, and a
//  turn of its own, whose prompt does not show, once it is free. While Telegram
//  drives it, the channel runs that turn. The messages of their shared chats go
//  to the reader of this one.
//

import Foundation
import Observation
import ZenCODECore

/// A session that another one guides, and what is news of it.
struct ZenGuidedSession {
    let session: ZenWindowSession
    var news: SessionToolNews
    /// The epoch of the newest state that ``news`` read, and its last log entry.
    private var epoch: UInt64
    private var sequence = 0

    /// `isNew` for a session that the guide has just opened.
    @MainActor
    init(_ session: ZenWindowSession, isNew: Bool) {
        self.session = session
        news = SessionToolNews(surface: .app, snapshot: isNew ? nil : session.snapshot)
        epoch = session.snapshot?.epoch ?? session.current.epoch
        if !isNew || !session.isOfferingTaskGraphs {
            news.startupDidEnd()
        }
    }

    /// What is news in `snapshot`; nothing when a newer one was read already. The
    /// app asks no access to a folder, so there are only events.
    @MainActor
    mutating func update(from snapshot: ChatSessionSnapshot) -> [SessionToolEvent] {
        guard advance(to: snapshot) else { return [] }
        return news.update(from: snapshot, userOnlyRequestIDs: session.userOnlyRequestIDs(in: snapshot)).events
    }

    /// What the end of a turn of the window brings, with `snapshot`, read once
    /// the turn was over; `nil` when it did not start.
    @MainActor
    mutating func turnDidEnd(_ outcome: ZenTurnOutcome, in snapshot: ChatSessionSnapshot?) -> [SessionToolEvent] {
        if let snapshot {
            _ = advance(to: snapshot)
        }
        return news.turnDidEnd(
            failure: outcome.failure,
            in: snapshot,
            userOnlyRequestIDs: snapshot.map(session.userOnlyRequestIDs) ?? []
        ).events
    }

    /// Whether `snapshot` is not older than what was read. The window follows its
    /// snapshots in a task of its own, beside the lines that read them at the
    /// start and at the end of a turn.
    private mutating func advance(to snapshot: ChatSessionSnapshot) -> Bool {
        let sequence = ZenLocalTranscriptItem.anchorSequence(in: snapshot)
        guard (snapshot.epoch, sequence) >= (epoch, self.sequence) else { return false }
        if snapshot.epoch != epoch {
            // A new or loaded session, guided as the one before.
            news.followNewSession()
        }
        epoch = snapshot.epoch
        self.sequence = sequence
        return true
    }
}

extension ZenSessionGuide {
    /// A turn that tells the notices.
    enum Telling {
        case current
        /// The guide was released meanwhile: what it tells is not held any more.
        case released
    }

    // MARK: - What happens

    /// `session` shows `snapshot`; called for every streamed token too.
    func sessionDidChange(_ session: ZenWindowSession, to snapshot: ChatSessionSnapshot) {
        tell(guided[session.id]?.update(from: snapshot) ?? [], of: session)
    }

    /// Reads `session` as it is now: what already reached the window may be
    /// older, or of the session before a new one.
    func refresh(_ session: ZenWindowSession) async {
        if let snapshot = await ZenWindowSteps.snapshot(in: session.sessionHost, slotID: session.slotID) {
            sessionDidChange(session, to: snapshot)
        }
    }

    /// The startup offer of `session`, which this one opened, ended.
    func startupDidEnd(of session: ZenWindowSession) {
        guided[session.id]?.news.startupDidEnd()
    }

    /// `session` is about to run a turn as its line.
    func turnWillStart(in session: ZenWindowSession, isWorkOfGuide: Bool) async {
        // First what a turn of the voice left.
        await refresh(session)
        guided[session.id]?.news.turnWillStart(isWorkOfController: isWorkOfGuide)
    }

    /// The turn of the line of `session` ended and showed how: only here is its
    /// end told.
    func turnDidEnd(_ outcome: ZenTurnOutcome, in session: ZenWindowSession) async {
        let snapshot = outcome.didStart
            ? await ZenWindowSteps.snapshot(in: session.sessionHost, slotID: session.slotID)
            : nil
        tell(guided[session.id]?.turnDidEnd(outcome, in: snapshot) ?? [], of: session)
    }

    /// Whether the turn that `messages` open in `session` is work of this one.
    func isWorkOfGuide(turnFor messages: [AgentSharedChat.Message], in session: ZenWindowSession) -> Bool {
        guided[session.id]?.news.isWorkOfController(turnFor: messages) == true
    }

    /// `session` starts a line that this one sent.
    func lineWillStart(in session: ZenWindowSession) {
        guided[session.id]?.news.lineWillStart()
    }

    /// Whether the last turn of `session` was work of this one.
    func isLastTurnOfGuide(in session: ZenWindowSession) -> Bool {
        guided[session.id]?.news.isTurnOfController == true
    }

    /// The user took `line`, which this one sent, out of the queue of `session`.
    func userRemovedLine(_ line: String, in session: ZenWindowSession) {
        let event = guided[session.id]?.news.lineWasRemoved(line, title: session.sessionTitle)
        tell([event].compactMap(\.self), of: session)
    }

    /// The `line` that this one sent ended, with `reply` when it started no
    /// turn: this one said that the work started.
    func lineDidEnd(_ line: String, reply: ZenLineReply?, in session: ZenWindowSession) {
        if let reply {
            guided[session.id]?.news.lineDidReply(reply.texts, isFailure: reply.isFailure)
            let event = guided[session.id]?.news.lineDidEndWithoutTurn(line, title: session.sessionTitle)
            tell([event].compactMap(\.self), of: session)
        }
        guided[session.id]?.news.lineDidEnd()
    }

    /// `messages` are new in the shared chat of `session`.
    func sharedChatDidGrow(_ messages: [AgentSharedChat.Message], in session: ZenWindowSession) {
        tell(
            guided[session.id]?.news.sharedChatDidGrow(
                messages,
                participants: session.sharedChatParticipants,
                title: session.sessionTitle
            ) ?? [],
            of: session
        )
    }

    /// The user is about to stop the turn of `session`.
    func userStopsTurn(of session: ZenWindowSession) {
        guided[session.id]?.news.userStopsTurn(of: session.snapshot)
    }

    /// `session` closed.
    func sessionDidClose(_ session: ZenWindowSession) {
        guard guided.removeValue(forKey: session.id) != nil else { return }
        session.guideDidLeave()
        let key = id(of: session)
        onSlot { $0.removeGuidedRequests(of: key, in: $1) }
        notices.sessionDidClose(key, headline: noticeHeadline(of: session))
        show("was closed", of: session)
    }

    private func tell(_ events: [SessionToolEvent], of session: ZenWindowSession) {
        // With voice on the user may not be at the screen, and with Telegram on
        // they are not: a turn says also what only they can decide.
        let isDriven = self.session?.isDrivenFromTelegram == true
        let startsTurnForUser = isDriven || self.session?.isVoiceActive == true
        for event in events {
            forwardRequest(of: event, from: session)
            // The chat asks it already: no turn tells it too.
            let isAskedInChat = isDriven && event.userRequest != nil
            if !isAskedInChat {
                notices.receive(
                    event,
                    from: id(of: session),
                    headline: noticeHeadline(of: session),
                    startsTurnForUser: startsTurnForUser
                )
            }
            if let chatMessage = event.chat {
                showInSharedChat(chatMessage, of: session)
            }
            if event.isNotice {
                show(event.label, of: session)
            }
            if !isAskedInChat, event.startsTurn || (startsTurnForUser && event.isNotice) {
                startTurn()
            }
        }
    }

    /// What the model reads of `session` before what it is told.
    private func noticeHeadline(of session: ZenWindowSession) -> String {
        let title = session.sessionTitle.map { ", title \(SessionToolQuote.line($0, limit: 80))" } ?? ""
        return "\(id(of: session)), project \(projectLabel(session.workspace))\(title):"
    }

    /// Writes `label`, what happened in `session`, on a row of this one.
    private func show(_ label: String, of session: ZenWindowSession) {
        let line = SessionToolNoticeText.screenLine(
            project: session.workspace.lastPathComponent,
            title: session.sessionTitle,
            label: label
        )
        self.session?.appendLocalNow(.local(text: line, isFailure: false))
    }

    /// Adds `chatMessage`, of the shared chat of `session`, to the reader of
    /// this one.
    private func showInSharedChat(_ chatMessage: SessionToolChatMessage, of session: ZenWindowSession) {
        // The sender comes first: a long label is cut on the right.
        let name = SessionToolNoticeText.screenName(
            project: session.workspace.lastPathComponent,
            title: session.sessionTitle
        )
        self.session?.updateSharedChat { reader in
            reader.append(chatMessage.message, guidedRoute: "\(chatMessage.route) \(name)")
        }
    }

    // MARK: - The turn that tells it

    /// A turn of this session tells what is held: one of the window once the
    /// session is free, or one of Telegram while it drives it
    /// (``noticeSource``). What comes during that turn goes in the next one.
    func startTurn() {
        hasNews = true
        announceNews()
        deliverWhenFree()
    }

    private func deliverWhenFree() {
        guard delivery == nil else { return }
        delivery = Task { [weak self] in
            await self?.deliver()
        }
    }

    /// The turns of the window: one that did not start is tried again once the
    /// session changed.
    private func deliver() async {
        while hasNews {
            try? await Task.sleep(for: SessionToolNotices.gatheringTime)
            guard let session, await isFree(session) else { return }
            // A turn of Telegram has not ended yet: its end delivers again.
            guard telling == nil else { break }
            // From here to the start of the turn nothing suspends. Telegram may
            // have told it all meanwhile.
            guard let prompt = beginTelling() else { continue }
            let turn = await session.tell(prompt)
            endTelling(turn, isOfTelegram: false)
            // Released meanwhile: another delivery may run.
            guard !Task.isCancelled else { return }
            if turn == .notStarted {
                await waitForChange(of: session)
                guard !Task.isCancelled else { return }
            }
        }
        delivery = nil
    }

    /// The prompt of the turn that tells what is held now, which is told from
    /// now on; `nil` when no news came, or a turn tells already.
    func beginTelling() -> String? {
        guard hasNews, telling == nil else { return nil }
        hasNews = false
        holdFailedOpenings()
        guard let prompt = notices.beginTelling() else { return nil }
        telling = .current
        return prompt
    }

    /// The turn that tells is over. Unless the model got its prompt, what still
    /// is news is held again, and a turn that did not start tells it later; one
    /// that failed leaves it to the next news. `isOfTelegram` when the channel
    /// ran it, which asks again by itself for one that did not start.
    func endTelling(_ outcome: SessionToolNoticeSource.Outcome, isOfTelegram: Bool) {
        guard let ended = telling else { return }
        telling = nil
        // Released meanwhile: these are other notices.
        if ended == .current {
            notices.endTelling(isTold: outcome == .told)
            if outcome == .notStarted {
                hasNews = true
            }
        }
        // What came meanwhile.
        guard hasNews else { return }
        deliverWhenFree()
        if ended == .released || !isOfTelegram || outcome != .notStarted {
            announceNews()
        }
    }

    private func holdFailedOpenings() {
        for opening in takeFailedOpenings() {
            notices.hold(
                opening.failure ?? "",
                from: "a session in \(opening.project)",
                headline: "A session you were opening:"
            )
        }
    }

    /// Waits until `session` can run a turn that the user did not ask for:
    /// nothing runs or waits there, the live voice that follows it is quiet, and
    /// the next line of the user answers no question. `false` once the task is
    /// cancelled.
    private func isFree(_ session: ZenWindowSession) async -> Bool {
        while !Task.isCancelled {
            if session.isLiveVoiceBusy {
                await wait { !session.isLiveVoiceBusy }
                try? await Task.sleep(for: SessionToolNotices.voiceQuietTime)
                continue
            }
            guard session.isIdle else {
                await wait { session.isIdle }
                continue
            }
            let row = session.transcript.last?.id
            guard await ZenWindowSteps.admitsNoticeTurn(in: session.sessionHost, slotID: session.slotID) else {
                // The line that answers writes a row, as a turn does.
                await wait { session.transcript.last?.id != row || !session.isIdle }
                continue
            }
            if session.isIdle, !session.isLiveVoiceBusy, session.transcript.last?.id == row { return true }
        }
        return false
    }

    /// Returns once `session` shows something new or takes up work, after a turn
    /// that did not start. The row that says why it did not is there already, so
    /// nothing is tried again, nor said again, before that.
    private func waitForChange(of session: ZenWindowSession) async {
        // The line of that turn is over first.
        await wait { session.isIdle }
        let row = session.transcript.last?.id
        await wait { session.transcript.last?.id != row || !session.isIdle }
    }

    /// Returns once `condition` holds, or the task is cancelled.
    private func wait(until condition: @escaping @MainActor @Sendable () -> Bool) async {
        for await isMet in Observations(condition) where isMet {
            return
        }
    }
}
