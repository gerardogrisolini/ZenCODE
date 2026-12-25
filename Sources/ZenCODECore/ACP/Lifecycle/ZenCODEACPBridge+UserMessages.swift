//
//  ZenCODEACPBridge+UserMessages.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import Foundation
import ZenCODERuntime

extension ZenCODEACPBridge {
    /// Settles the ledger of the messages ACP v2 prompts inserted, once a turn
    /// of the live incarnation `epoch` of `sessionID` has ended: from here on
    /// no message is in flight, and the ones the history does not hold have no
    /// id in a replay (see ``ACPUserMessageLedger/dropUnretained(from:)``).
    ///
    /// The one call every turn owes before its idle `state_update`, however it
    /// ended and whether or not it was saved; calling it again changes nothing.
    /// Never while a turn runs, whose message the history may not hold yet.
    func settleUserMessages(sessionID: String, epoch: UInt64) async {
        guard liveSession(id: sessionID, epoch: epoch) != nil,
              let snapshot = await sessionRunner.snapshotSession(id: sessionID) else {
            return
        }
        settleUserMessages(sessionID: sessionID, epoch: epoch, snapshot: snapshot)
    }

    /// ``settleUserMessages(sessionID:epoch:)`` with the runner's `snapshot`,
    /// without suspending.
    func settleUserMessages(sessionID: String, epoch: UInt64, snapshot: AgentRuntimeSessionSnapshot) {
        let conversation = AgentRuntimeDynamicContext.separating(from: snapshot.history).history
        updateLiveSession(id: sessionID, epoch: epoch) { live in
            live.userMessages.dropUnretained(from: conversation)
        }
    }
}
