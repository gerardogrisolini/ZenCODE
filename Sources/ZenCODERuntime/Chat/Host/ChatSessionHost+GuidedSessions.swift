//
//  ChatSessionHost+GuidedSessions.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 31/12/26.
//
//  What the slot of a session that guides others keeps for Telegram: the
//  requests of the guided sessions that only the user can decide, and where the
//  notices about those sessions come from. While Telegram drives the slot its
//  channel asks the requests in the chat and starts the turns that tell the
//  notices (`TelegramChannel+GuidedSessions.swift`).
//

import Foundation

/// Where the turns that tell the model about the sessions it guides come from
/// (``ChatSessionHost/setNoticeSource(_:in:)``).
public struct SessionToolNoticeSource: Sendable {
    /// How the turn that tells the notices ended.
    public enum Outcome: Sendable, Equatable {
        /// The model got its prompt, or the user stopped the turn: the notices
        /// are not told again.
        case told
        /// The turn failed before the model answered: the notices wait for the
        /// next ones.
        case failed
        /// The turn did not start: Telegram asks for the notices again as soon
        /// as it can, or whoever drives the slot by then tells them.
        case notStarted
    }

    let begin: @Sendable () async -> String?
    let end: @Sendable (Outcome) async -> Void

    /// - Parameters:
    ///   - begin: The prompt of the turn that tells what is held now, or `nil`
    ///     when there is nothing to tell.
    ///   - end: Called once for each prompt that `begin` gave, also when the
    ///     slot was taken back meanwhile.
    public init(
        begin: @escaping @Sendable () async -> String?,
        end: @escaping @Sendable (Outcome) async -> Void
    ) {
        self.begin = begin
        self.end = end
    }
}

/// A request of a guided session, kept by the slot of the session that guides it
/// until it ends.
struct ChatGuidedRequest: Sendable {
    let request: SessionToolUserRequest
    /// The guided session, as the host of the `sessions.*` tools knows it.
    let session: String
    /// How the chat names it, such as `[website · Fix the links]`.
    let name: String
    let answer: @Sendable (SessionToolUserAnswer) async -> Void
}

extension ChatSessionHost {
    // MARK: - Requests of the guided sessions

    /// Hands `request`, of a session that the one of `slotID` guides, to the
    /// slot, which keeps it in order: the chat asks it while Telegram drives the
    /// slot, now or from the next `/telegram on`, until it ends.
    ///
    /// The request stays open in its own session too, and the first answer
    /// counts: remove it here once it ended there.
    ///
    /// - Parameters:
    ///   - session: The guided session, by a key of the caller
    ///     (``removeGuidedRequests(of:in:)``).
    ///   - name: How the chat names it (``SessionToolNoticeText/screenName(project:title:)``).
    ///   - answer: Called at most once, with what the user decided in the chat, or
    ///     a refusal when a permission got no reply in time. The slot no longer
    ///     keeps the request then.
    /// - Returns: Whether Telegram drives the slot now, so that the chat asks it.
    @discardableResult
    public func addGuidedRequest(
        _ request: SessionToolUserRequest,
        of session: String,
        named name: String,
        in slotID: ChatSlotID,
        answer: @escaping @Sendable (SessionToolUserAnswer) async -> Void
    ) -> Bool {
        guard let slot = slots[slotID] else { return false }
        if !holdsGuidedRequest(request.id, in: slotID) {
            slot.guidedRequests.append(ChatGuidedRequest(
                request: request,
                session: session,
                name: name,
                answer: answer
            ))
            slot.telegramChannel?.askGuidedRequests()
        }
        return slot.activeChannel == .telegram
    }

    /// Removes the request `requestID`, which no longer waits in its session: a
    /// chat that shows it says so. Nothing happens when the slot does not keep
    /// it, as once the chat answered it.
    public func removeGuidedRequest(_ requestID: UUID, in slotID: ChatSlotID) {
        removeGuidedRequests(in: slotID) { $0.request.id == requestID }
    }

    /// Removes the requests of the guided `session`, which closed or is guided no
    /// more.
    public func removeGuidedRequests(of session: String, in slotID: ChatSlotID) {
        removeGuidedRequests(in: slotID) { $0.session == session }
    }

    /// Removes every request: the session of `slotID` guides no other any more.
    public func removeGuidedRequests(in slotID: ChatSlotID) {
        removeGuidedRequests(in: slotID) { _ in true }
    }

    private func removeGuidedRequests(in slotID: ChatSlotID, where isOver: (ChatGuidedRequest) -> Bool) {
        guard let slot = slots[slotID] else { return }
        let over = slot.guidedRequests.filter(isOver)
        slot.guidedRequests.removeAll(where: isOver)
        for guided in over {
            slot.telegramChannel?.withdrawGuidedRequest(guided.request.id)
        }
    }

    func guidedRequests(in slotID: ChatSlotID) -> [ChatGuidedRequest] {
        slots[slotID]?.guidedRequests ?? []
    }

    func holdsGuidedRequest(_ requestID: UUID, in slotID: ChatSlotID) -> Bool {
        guidedRequests(in: slotID).contains { $0.request.id == requestID }
    }

    /// Takes the request `requestID`, which the user answered in the chat, out of
    /// the slot; `false` when it ended first.
    func takeGuidedRequest(_ requestID: UUID, in slotID: ChatSlotID) -> Bool {
        guard let slot = slots[slotID],
              let index = slot.guidedRequests.firstIndex(where: { $0.request.id == requestID }) else {
            return false
        }
        slot.guidedRequests.remove(at: index)
        return true
    }

    // MARK: - Notices about the guided sessions

    /// Sets where the notices about the sessions that the one of `slotID` guides
    /// come from; `nil` for a session that guides none any more. A turn that
    /// tells them already ends with the source that started it.
    public func setNoticeSource(_ source: SessionToolNoticeSource?, in slotID: ChatSlotID) {
        slots[slotID]?.noticeSource = source
    }

    /// The source of the notices of `slotID` has some to tell: while Telegram
    /// drives the slot, its channel starts the turn that tells them once it is
    /// free. Otherwise nothing happens: whoever drives the slot tells them, and
    /// a later `/telegram on` asks the source by itself. After
    /// ``SessionToolNoticeSource/Outcome/failed`` call it only for a new notice,
    /// or the failing turn starts over and over.
    public func noticesAreReady(in slotID: ChatSlotID) {
        slots[slotID]?.telegramChannel?.noticesAreReady()
    }

    func noticeSource(in slotID: ChatSlotID) -> SessionToolNoticeSource? {
        slots[slotID]?.noticeSource
    }
}
