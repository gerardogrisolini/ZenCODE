//
//  ZenSessionGuide+Telegram.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 31/12/26.
//
//  What a session that guides others hands to its slot for Telegram, whose user
//  is not at the computer: the requests of the guided sessions that only the
//  user can decide, which the chat asks, and where the turns that tell of those
//  sessions come from. The slot asks and tells only while Telegram drives it.
//

import Foundation
import ZenCODECore

extension ZenSessionGuide {
    /// Hands the slot of this session what only the user can decide in
    /// `session`, also while Telegram does not drive it, so that a later
    /// `/telegram on` asks it; takes it back once it ended. The answer goes to
    /// the request of `session` as the user's own, which may give a consent: it
    /// is not a ``SessionToolAnswer``, the model's.
    func forwardRequest(of event: SessionToolEvent, from session: ZenWindowSession) {
        if event.kind == .requestEnded, let requestID = event.request.flatMap(UUID.init(uuidString:)) {
            onSlot { $0.removeGuidedRequest(requestID, in: $1) }
        }
        guard let request = event.userRequest else { return }
        let key = id(of: session)
        let name = SessionToolNoticeText.screenName(
            project: session.workspace.lastPathComponent,
            title: session.sessionTitle
        )
        let (guidedHost, guidedSlotID) = (session.sessionHost, session.slotID)
        onSlot { sessionHost, slotID in
            sessionHost.addGuidedRequest(request, of: key, named: name, in: slotID) { answer in
                await ZenWindowSteps.answer(
                    request.id, with: answer.requestAnswer, in: guidedHost, slotID: guidedSlotID
                )
            }
        }
    }

    /// Where the channel of Telegram takes the turns that tell the notices
    /// from, while it drives the slot of this session.
    var noticeSource: SessionToolNoticeSource {
        SessionToolNoticeSource(
            begin: { [weak self] in await self?.beginTelling() },
            end: { [weak self] outcome in await self?.endTelling(outcome, isOfTelegram: true) }
        )
    }

    /// Tells the slot that there is news, once what comes at once is gathered:
    /// while Telegram drives it, its channel starts the turn that tells it.
    func announceNews() {
        guard announcement == nil else { return }
        announcement = Task { [weak self] in
            try? await Task.sleep(for: SessionToolNotices.gatheringTime)
            guard !Task.isCancelled, let self else { return }
            announcement = nil
            onSlot { $0.noticesAreReady(in: $1) }
        }
    }

    /// Asks `step` of the slot of this session, after what was asked before: a
    /// request added and then removed at once must not swap places.
    func onSlot(_ step: @escaping @Sendable @ChatSessionActor (ChatSessionHost, ChatSlotID) -> Void) {
        guard let session else { return }
        let (sessionHost, slotID, previous) = (session.sessionHost, session.slotID, lastSlotStep)
        lastSlotStep = Task { @ChatSessionActor in
            await previous?.value
            step(sessionHost, slotID)
        }
    }
}
