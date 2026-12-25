//
//  ACPWireRecordingTransport.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 02/06/26.
//

import Foundation
import Synchronization
@testable import ZenCODECore
import Testing

final class ACPWireRecordingTransport: Sendable {
    private struct Wire {
        var messages: [Data] = []
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let wire = Mutex(Wire())
    private let promptCount = Mutex(0)

    /// Sends `line` as a prompt of `sessionID` and returns the agent messages it wrote.
    func prompt(_ line: String, sessionID: String, on bridge: ZenCODEACPBridge) async throws -> [String] {
        let requestID = promptCount.withLock { count in
            count += 1
            return count
        }
        let firstMessage = messageCount
        await bridge.handleMessage([
            "jsonrpc": "2.0",
            "id": requestID,
            "method": "session/prompt",
            "params": [
                "sessionId": sessionID,
                "prompt": [["type": "text", "text": line]] as [[String: Any]]
            ] as [String: Any]
        ])
        #expect(errorCode(id: requestID) == nil, "\(line.debugDescription)")
        let result = try #require(response(id: requestID)?["result"] as? [String: Any])
        #expect(result["stopReason"] as? String == "end_turn", "\(line.debugDescription)")
        return sessionUpdates(from: firstMessage)
            .filter { $0["sessionUpdate"] as? String == "agent_message_chunk" }
            .compactMap { ($0["content"] as? [String: Any])?["text"] as? String }
    }

    var sink: ACPWriter.Sink {
        { [self] data in
            wire.withLock { $0.messages.append(data) }
            resumeWaiters()
        }
    }

    private func resumeWaiters() {
        let waiters = wire.withLock { wire in
            defer { wire.waiters.removeAll() }
            return wire.waiters
        }
        waiters.forEach { $0.resume() }
    }

    /// Suspends until the messages written so far satisfy `condition`, which is
    /// checked again after every message, or the test is cancelled.
    func wait(until condition: () -> Bool) async {
        while !Task.isCancelled {
            let checkedCount = messageCount
            if condition() { return }
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let hasNews = wire.withLock { wire in
                        guard wire.messages.count == checkedCount, !Task.isCancelled else { return true }
                        wire.waiters.append(continuation)
                        return false
                    }
                    if hasNews { continuation.resume() }
                }
            } onCancel: {
                resumeWaiters()
            }
        }
    }

    /// The messages as they were written.
    var rawMessages: [Data] {
        wire.withLock { $0.messages }
    }

    var decodedMessages: [[String: Any]] {
        wire.withLock { wire in
            wire.messages.compactMap { data in
                guard let object = try? JSONSerialization.jsonObject(with: data) else {
                    return nil
                }
                return object as? [String: Any]
            }
        }
    }

    func response(id: Int) -> [String: Any]? {
        decodedMessages.first { message in
            guard let rawID = message["id"] as? NSNumber else {
                return false
            }
            return rawID.intValue == id
        }
    }

    func errorCode(id: Int) -> Int? {
        response(id: id)?["error"]
            .flatMap { ($0 as? [String: Any])?["code"] }
            .flatMap { ($0 as? NSNumber)?.intValue }
    }

    /// Payloads of the `session/update` notifications, in wire order, from
    /// the message at `index` on: of every session, or of `sessionID` alone.
    func sessionUpdates(from index: Int = 0, of sessionID: String? = nil) -> [[String: Any]] {
        decodedMessages.dropFirst(index).compactMap { message in
            guard message["method"] as? String == "session/update",
                  let params = message["params"] as? [String: Any],
                  sessionID == nil || params["sessionId"] as? String == sessionID else {
                return nil
            }
            return params["update"] as? [String: Any]
        }
    }

    /// How many messages reached the wire so far.
    var messageCount: Int {
        wire.withLock { $0.messages.count }
    }
}

/// One prompt's `session/update` stream, split the way the wire baseline
/// compares it: the exact order of every `sessionUpdate` kind except `plan`,
/// and the `plan` updates kept apart.
///
/// The position of `plan` is deliberately not part of the order. The task
/// graph observer publishes it from its own task, concurrently with the turn
/// that publishes every other update, so where it lands depends on actor
/// scheduling. When the observer loses the race, `finishTaskPresentation`
/// publishes it at the end of the turn, deduplicating on `lastPlan`, so it is
/// still published exactly once.
struct ACPSessionUpdateStream {
    /// `sessionUpdate` kinds in wire order, `plan` excluded.
    let orderedKinds: [String]
    /// The `plan` updates, in wire order.
    let plans: [[String: Any]]

    init(updates: [[String: Any]]) {
        var orderedKinds: [String] = []
        var plans: [[String: Any]] = []
        for update in updates {
            guard let kind = update["sessionUpdate"] as? String else { continue }
            if kind == "plan" {
                plans.append(update)
            } else {
                orderedKinds.append(kind)
            }
        }
        self.orderedKinds = orderedKinds
        self.plans = plans
    }
}
