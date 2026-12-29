//
//  ZenLiveNotices.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 27/12/26.
//
//  The notices Live gets of the sessions it guides, and when: together, while
//  nobody talks, and again when the provider is busy.
//

import Foundation
import Observation
import ZenCODECore

/// Holds what happens in the guided sessions (``ZenLiveNotice``) until Live can
/// tell it, then runs a turn of the Live session whose prompt does not show.
///
/// Live hears of it only while its session does nothing and its voice listens.
/// A paused voice keeps the notices for when it resumes, the latest ones when
/// they are many, and never opens the microphone for them. With the voice off
/// they come as text: the user silenced Live but still reads it. Nothing public
/// tells that the user is talking, or that the provider thinks about what it
/// heard: the voice turn shows with the first words of its answer. So a short
/// quiet comes before each notice.
@MainActor
final class ZenLiveNotices {
    /// What happens in this time goes in one notice.
    private static let gathering: Duration = .milliseconds(500)
    private static let quiet: Duration = .seconds(1)
    /// The waits after the attempts that failed; the notices are given up
    /// after the last one.
    var retryDelays: [Duration] = [.seconds(2), .seconds(4), .seconds(8), .seconds(15), .seconds(30)]
    /// The notices held at most, beside those never left out
    /// (``ZenLiveNotice/isAlwaysTold``).
    private static let capacity = 20

    /// The owner, set once it is composed.
    weak var live: ZenLiveController?
    /// Of each guided session; none while Live is off.
    private var watches: [UUID: SessionToolWatch] = [:]
    /// Oldest first.
    private var held: [ZenLiveNotice] = [] {
        didSet { countDidChange() }
    }
    /// How many notices of each session were left out for newer ones: Live
    /// tells their number alone.
    private var leftOut: [UUID: Int] = [:] {
        didSet { countDidChange() }
    }
    private var leftOutCount: Int { leftOut.values.reduce(0, +) }
    /// Live hears of what is held, so none of it is left out meanwhile.
    private var isTelling = false
    /// The notices whose session the app showed: it moves the screen once for
    /// each request.
    private var shownNotices: Set<UUID> = []
    /// Runs while notices are held.
    private var delivery: Task<Void, Never>?

    // MARK: - What happens

    /// Live guides `session` from now on.
    func watch(_ session: ZenWindowSession) {
        watches[session.id] = SessionToolWatch(session.snapshot)
    }

    /// Live opened `session`, which it guides: what the session asked as it
    /// opened is news too.
    func sessionDidOpen(_ session: ZenWindowSession) {
        guard watches[session.id] != nil else { return }
        watches[session.id] = SessionToolWatch(nil)
        if let snapshot = session.snapshot {
            sessionDidChange(session, to: snapshot)
        }
    }

    /// `session` closed.
    func forget(_ session: ZenWindowSession) {
        watches[session.id] = nil
        leftOut[session.id] = nil
        dropStale()
    }

    /// Live stopped: nothing is held any more.
    func stop() {
        delivery?.cancel()
        delivery = nil
        watches = [:]
        held = []
        leftOut = [:]
        isTelling = false
        shownNotices = []
    }

    /// `session` shows `snapshot`; nothing for a session Live does not guide. A
    /// request that a command of the user opened is no news: the user sees it.
    func sessionDidChange(_ session: ZenWindowSession, to snapshot: ChatSessionSnapshot) {
        guard var news = watches[session.id]?.news(in: snapshot) else { return }
        news.removeAll { event in
            if case let .request(request) = event { session.lines.origin(ofRequest: request.id) == .user } else { false }
        }
        dropStale()
        hold(news.map(ZenLiveNotice.Event.init), of: session)
    }

    /// `messages` are new in the shared chat of `session`.
    func sharedChatDidGrow(_ messages: [AgentSharedChat.Message], in session: ZenWindowSession) {
        hold(watches[session.id]?.news(in: messages).map(ZenLiveNotice.Event.init) ?? [], of: session)
    }

    /// The `line` that Live sent to `session` ended without a turn.
    func lineDidEnd(_ line: String, reply: ZenLineReply, in session: ZenWindowSession) {
        guard watches[session.id] != nil else { return }
        hold([.lineEnded(line, reply)], of: session)
    }

    /// Live is about to stop the turn of `session`.
    func liveStopsTurn(of session: ZenWindowSession) {
        watches[session.id]?.controllerStopsTurn(of: session.snapshot)
    }

    /// The user is about to stop the turn of `session`.
    func userStopsTurn(of session: ZenWindowSession) {
        watches[session.id]?.userStopsTurn(of: session.snapshot)
    }

    /// `opening` ended after its call was answered.
    func openingDidEnd(_ opening: ZenLiveSessionTools.Opening) {
        guard opening.failure != nil, opening.liveSessionID == live?.session?.id else { return }
        hold([.openingFailed(opening)], of: nil)
    }

    private func hold(_ news: [ZenLiveNotice.Event], of session: ZenWindowSession?) {
        guard !news.isEmpty, let live = live?.session else { return }
        for event in news {
            let notice = ZenLiveNotice(session: session, event: event)
            held = held.filter { !$0.isReplaced(by: notice) } + [notice]
        }
        leaveOutOldest()
        if delivery == nil {
            delivery = Task { [weak self] in
                await self?.deliver(to: live)
            }
        }
    }

    private func dropStale() {
        guard !held.isEmpty, let tools = live?.runtime?.liveTools else { return }
        let current = held.filter { $0.isCurrent(for: tools) }
        if current.count < held.count {
            held = current
        }
    }

    /// Leaves out the oldest notices above ``capacity``: a voice may stay
    /// paused for long.
    private func leaveOutOldest() {
        guard !isTelling else { return }
        let oldest = held.filter { !$0.isAlwaysTold }.dropLast(Self.capacity)
        guard !oldest.isEmpty else { return }
        for session in oldest.compactMap(\.session) {
            leftOut[session.id, default: 0] += 1
        }
        let ids = Set(oldest.map(\.id))
        held.removeAll { ids.contains($0.id) }
    }

    private func countDidChange() {
        let count = held.count + leftOutCount
        if let live, live.heldNoticeCount != count {
            live.heldNoticeCount = count
        }
    }

    // MARK: - When Live hears of it

    /// Tells `live` what is held, until nothing is left.
    private func deliver(to live: ZenWindowSession) async {
        var failures = 0
        var wait = Self.gathering
        while true {
            try? await Task.sleep(for: wait)
            await waitForQuiet(of: live)
            guard !Task.isCancelled, let tools = self.live?.runtime?.liveTools else { return }
            // From here to the turn nothing suspends.
            dropStale()
            guard !held.isEmpty || !leftOut.isEmpty else {
                delivery = nil
                return
            }
            let notices = held
            let leftOutCount = leftOutCount
            showRequest(of: notices, in: tools)
            isTelling = true
            let outcome = await live.tell(ZenLiveNotice.prompt(for: notices, leftOut: leftOutCount, tools: tools))
            guard !Task.isCancelled else { return }
            isTelling = false
            if outcome != .told {
                if outcome == .notTaken, let delay = retryDelays.dropFirst(failures).first {
                    leaveOutOldest()
                    failures += 1
                    wait = delay
                    continue
                }
                var labels = ZenLiveNotice.labels(of: notices.filter { $0.isCurrent(for: tools) }, tools: tools)
                if leftOutCount > 0 {
                    labels.append(leftOutCount == 1 ? "1 older notice" : "\(leftOutCount) older notices")
                }
                if !labels.isEmpty {
                    live.appendLocalNow(.local(
                        text: (["Live could not be told:"] + labels.map { "- \($0)" }).joined(separator: "\n"),
                        isFailure: true
                    ))
                }
            }
            failures = 0
            wait = Self.gathering
            let told = Set(notices.map(\.id))
            held.removeAll { told.contains($0.id) }
            leftOut = [:]
            leaveOutOldest()
            for case let .openingFailed(opening) in notices.map(\.event) {
                tools.openings.removeAll { $0 === opening }
            }
        }
    }

    /// Returns once Live can listen and nothing changed in it for ``quiet``, or
    /// once the task is cancelled.
    private func waitForQuiet(of live: ZenWindowSession) async {
        while !Task.isCancelled {
            for await canListen in Observations({ [weak self] in self?.canListen(live) ?? false }) where canListen {
                break
            }
            let entry = live.snapshot?.log.last?.sequence
            try? await Task.sleep(for: Self.quiet)
            // A turn that came and went left entries.
            if canListen(live), live.snapshot?.log.last?.sequence == entry { return }
        }
    }

    /// Whether `live` does nothing, a voice turn included, and its voice either
    /// listens or is off.
    private func canListen(_ live: ZenWindowSession) -> Bool {
        guard !live.isLineRunningOrWaiting, !live.isGenerating else { return false }
        return self.live?.voiceStatus == .listening || self.live?.voiceStatus == .muted
    }

    /// Shows the session of the oldest request that only the user can answer
    /// (``ZenLiveSessionTools/selectForUser(_:)``).
    private func showRequest(of notices: [ZenLiveNotice], in tools: ZenLiveSessionTools) {
        guard let notice = notices.first(where: { $0.needsApp && !shownNotices.contains($0.id) }),
              let session = notice.session, tools.selectForUser(session) == nil else { return }
        shownNotices.insert(notice.id)
    }
}
