//
//  ACPWriter+Replay.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  The replay of a history on an ACP v2 connection: what is written meanwhile,
//  and what waits for its end. `sessionID` is always the session the client
//  resumes, never a child session. An ACP v1 connection holds nothing back: only
//  what a client that loads a session hears of its children is decided here.
//

import Foundation
import ToolCore

extension ACPWriter {
    /// Starts the replay of the history of `sessionID`: on a v2 connection,
    /// every live message of the session, and of its child sessions, is held
    /// back until ``endReplay(sessionID:)`` or ``discardReplay(sessionID:)``, and
    /// only ``replayChildSessions(of:unansweredIDs:)`` and
    /// ``sendReplayUpdate(sessionID:update:)`` write to it. A v1 connection holds
    /// nothing back.
    ///
    /// From here to the answer, each child session the client is told of gets a
    /// `replay_complete` of its own (``ACPChildAnnouncements``). Until then the
    /// session takes no other replay, also when nothing is held back any more:
    /// `false` when the request of an earlier one is not answered yet.
    func beginReplay(sessionID: String) -> Bool {
        guard version == .v2, !isClosed else {
            return true
        }
        guard heldMessages[sessionID] == nil, childAnnouncements[sessionID]?.isReplaying != true else {
            return false
        }
        heldMessages[sessionID] = []
        childAnnouncements[sessionID, default: ACPChildAnnouncements()].beginReplay()
        return true
    }

    /// Forgets which child sessions the client knows: it resumes `sessionID`
    /// without its history, and need not remember them. Each is announced again
    /// before the next message that names it.
    func forgetChildSessions(of sessionID: String) {
        childAnnouncements[sessionID]?.forget()
    }

    /// Starts the `session/load` `load` of `sessionID` on a v1 connection: until
    /// it is answered, no child says what it does or what can be sent for it.
    func beginLoad(_ load: UInt64, of sessionID: String) {
        guard writesChildSessions else {
            return
        }
        childAnnouncements[sessionID, default: ACPChildAnnouncements()].beginLoad(load)
    }

    /// Answers the request `id`, which is the `session/load` `load` of `sessionID`:
    /// what a child says from here on is current.
    func answerLoad(_ load: UInt64, of sessionID: String, id: JSONValue?, result: JSONValue) async {
        childAnnouncements[sessionID]?.endLoad(load)
        await sendResultIfRequest(id: id, result: result)
    }

    /// Ends a `session/load` that failed.
    func failLoad(_ load: UInt64, of sessionID: String) {
        childAnnouncements[sessionID]?.endLoad(load)
    }

    /// Writes the history of the child sessions of `sessionID`, whose replay
    /// began, in one step: whatever they do meanwhile is held back, so what is
    /// repeated of a turn is what the messages held back go on from. Nobody
    /// answers the last messages of `unansweredIDs`, which are no turn to repeat.
    func replayChildSessions(of sessionID: String, unansweredIDs: Set<String> = []) {
        guard !isClosed, !endedSessionIDs.contains(sessionID) else {
            return
        }
        for message in childAnnouncements[sessionID]?.replay(unansweredIDs: unansweredIDs) ?? [] {
            sendSessionUpdateNotification(message.update, sessionID: message.sessionID)
        }
    }

    /// Forgets the child session `childID` for good: nothing more is written of
    /// it. Its last messages can still be held back by a replay, and then it goes
    /// after them.
    func removeChildSession(_ childID: String) {
        let sessionID = ACPChildSessionID.rootSessionID(of: childID)
        guard heldMessages[sessionID] == nil else {
            heldMessages[sessionID]?.append(.removal(childID: childID))
            return
        }
        childAnnouncements[sessionID]?.remove(childID)
        if version == .v1 {
            // From here on its requests are refused because nobody knows it. On
            // ACP v2 nothing else refuses them until the root ends.
            silentSessionIDs.remove(childID)
        }
    }

    /// Answers the `session/resume` that asked for the replay of `sessionID`.
    /// A child announced from here on is not part of it: no other marker is
    /// written.
    func answerReplay(sessionID: String, id: JSONValue?, result: JSONValue) async {
        childAnnouncements[sessionID]?.endReplay()
        await sendResultIfRequest(id: id, result: result)
    }

    /// Answers with `error` the `session/resume` that asked for the replay of
    /// `sessionID`, once it began: no other marker is written. `nil` writes no
    /// answer.
    func failReplay(sessionID: String, id: JSONValue?, error: ACPError?) async {
        childAnnouncements[sessionID]?.endReplay()
        guard let error else {
            return
        }
        await sendErrorIfRequest(id: id, code: error.code, message: error.message, data: error.data)
    }

    /// Writes an update of the replay itself, without holding it back.
    func sendReplayUpdate(sessionID: String, update: JSONValue) {
        guard !isClosed, !endedSessionIDs.contains(sessionID), let update = encoded(update) else {
            return
        }
        writeAnnounced(update, sessionID: sessionID)
    }

    /// What the replay of `sessionID` in progress has to repeat of the turn the
    /// session is running, as it was when the replay started, and the ids of
    /// the user messages held back since then that open a turn. A turn the
    /// client meets among the messages held back is no part of the replay.
    func replayedTurn(sessionID: String) -> (turn: ACPV2LiveTurn, laterMessageIDs: Set<String>) {
        let turn = liveTurns[sessionID] ?? ACPV2LiveTurn()
        var later = turn
        var laterMessageIDs: Set<String> = []
        for case let .update(update, updatedSessionID) in heldMessages[sessionID] ?? []
        where updatedSessionID == sessionID {
            later.record(update)
            if let messageID = later.messageID, messageID != turn.messageID {
                laterMessageIDs.insert(messageID)
            }
        }
        return (turn, laterMessageIDs)
    }

    /// Ends the replay of `sessionID` and writes what it held back, in arrival
    /// order: the updates of the session and of its children, and the requests
    /// still waited for.
    func endReplay(sessionID: String) {
        for message in heldMessages.removeValue(forKey: sessionID) ?? [] {
            switch message {
            case let .update(update, sessionID):
                writeLive(update, sessionID: sessionID)
            case let .notification(notification):
                send(notification)
            case let .request(key, payload):
                guard let request = pendingRequests[key] else {
                    continue
                }
                pendingRequests[key]?.isWritten = true
                writeRequest(payload, sessionID: request.sessionID)
            case let .removal(childID):
                removeChildSession(childID)
            }
        }
        resumeReplayEndWaiters(sessionID: sessionID)
    }

    /// Ends the replay of `sessionID` and drops what it held back: the resume
    /// of a session that was not active failed, so the client must hear
    /// nothing more of it. The requests held back fail.
    func discardReplay(sessionID: String) {
        liveTurns[sessionID] = nil
        for case let .request(key, _) in heldMessages.removeValue(forKey: sessionID) ?? [] {
            pendingRequests.removeValue(forKey: key)?
                .continuation.resume(throwing: ACPError.sessionNotFound(sessionID))
        }
        resumeReplayEndWaiters(sessionID: sessionID)
    }

    /// Waits until no replay of `sessionID` is in progress. The request that
    /// closes a session waits for it before it answers: the replay the close
    /// interrupts ends with its own request, and what it held back belongs on
    /// the wire before the answer of the close.
    func waitForReplayEnd(sessionID: String) async {
        guard heldMessages[sessionID] != nil else {
            return
        }
        await withCheckedContinuation { continuation in
            replayEndWaiters[sessionID, default: []].append(continuation)
        }
    }

    func resumeReplayEndWaiters(sessionID: String) {
        for waiter in replayEndWaiters.removeValue(forKey: sessionID) ?? [] {
            waiter.resume()
        }
    }
}
