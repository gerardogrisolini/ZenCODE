//
//  SessionLinkPeer.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  The other `zen` of a link as the controller sees it: the calls it asks, the
//  results it waits for, and the news it gets.
//

import Foundation
import NIOCore
import Synchronization

/// The peer of a controller, which runs its calls.
package final class SessionLinkPeer: Sendable {
    /// The most events held for the reader; the oldest are dropped.
    static let eventCapacity = 64

    /// The news of the peer, in order, for one reader only. Those that come
    /// before it reads wait for it, up to the latest ``eventCapacity``. It
    /// ends once the link is closed, by either side.
    package let events: AsyncStream<SessionToolEvent>

    private let channel: any Channel
    private let calls: SessionLinkPendingCalls

    init(channel: any Channel, calls: SessionLinkPendingCalls, events: AsyncStream<SessionToolEvent>) {
        self.channel = channel
        self.calls = calls
        self.events = events
    }

    deinit {
        close()
    }

    /// Runs `call` on the peer and returns what the model reads. Calls may run
    /// at the same time.
    ///
    /// Cancelling the task returns at once and asks the peer to cancel the
    /// call, as does a result that does not come within 25 seconds.
    ///
    /// - Throws: ``SessionToolError`` with the text of the peer when the call
    ///   failed there, ``SessionLinkError`` when the link failed, and
    ///   `CancellationError` when the task is cancelled.
    package func call(_ call: SessionLinkCall) async throws -> String {
        try await calls.run(call, on: channel)
    }

    /// Sends what the user decided about the request `id` of the peer
    /// (``SessionToolEvent/userRequest``). Only an answer that the user gave in
    /// person goes this way, never one of a `sessions.*` call. Nothing answers:
    /// the peer tells the end of the request as news, or ignores a decision that
    /// comes too late. Once the link is closed, it goes nowhere.
    package func sendDecision(_ answer: SessionToolUserAnswer, forRequest id: UUID) {
        // It holds no more than ids of the request, which came in a frame.
        try? SessionLinkChannel.send(.decision(request: id, answer: answer), on: channel)
    }

    /// Asks the peer to end. Nothing answers: ``waitUntilClosed()`` returns once
    /// the peer is done. Once the link is closed, it goes nowhere.
    package func requestExit() {
        // A message without fields always fits in a frame.
        try? SessionLinkChannel.send(.exit, on: channel)
    }

    /// Closes the link and fails the calls in progress. May be called again.
    package func close() {
        calls.close()
        channel.close(promise: nil)
    }

    /// Returns once the link is closed, by either side, or the task is
    /// cancelled. Any number of tasks may wait.
    package func waitUntilClosed() async {
        await SessionLinkChannel.waitUntilClosed(channel)
    }
}

/// The calls of a controller that wait for their result.
final class SessionLinkPendingCalls: Sendable {
    private static let timeout: TimeAmount = .seconds(25)

    private struct Waiting {
        let continuation: CheckedContinuation<String, any Error>
        let timeout: Scheduled<Void>
    }

    private struct State {
        var lastID = 0
        var waiting: [Int: Waiting] = [:]
        var isClosed = false
    }

    private let state = Mutex(State())

    func run(_ call: SessionLinkCall, on channel: any Channel) async throws -> String {
        let id = state.withLock { state in
            state.lastID += 1
            return state.lastID
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                do {
                    // Under the lock, so the peer never reads the cancellation
                    // of a call before the call, nor a result comes before the
                    // call waits for it.
                    try state.withLock { state in
                        try Task.checkCancellation()
                        guard !state.isClosed else {
                            throw SessionLinkError.notConnected
                        }
                        let message = SessionLinkMessage.call(
                            id: id,
                            tool: call.tool.rawValue,
                            session: call.session,
                            arguments: call.arguments
                        )
                        try SessionLinkChannel.send(message, on: channel)
                        let timeout: Scheduled<Void> = channel.eventLoop.scheduleTask(in: Self.timeout) { [weak self] in
                            self?.giveUp(id, on: channel, throwing: SessionLinkError.noAnswer)
                        }
                        state.waiting[id] = Waiting(continuation: continuation, timeout: timeout)
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            giveUp(id, on: channel, throwing: CancellationError())
        }
    }

    /// Ends the call `id` with the result of the peer.
    func receive(id: Int, text: String, isError: Bool) {
        take(id)?.continuation.resume(with: isError ? .failure(SessionToolError(text)) : .success(text))
    }

    /// Fails the calls that wait, and those that would come.
    func close() {
        let waiting = state.withLock { state in
            state.isClosed = true
            defer { state.waiting = [:] }
            return Array(state.waiting.values)
        }
        for call in waiting {
            call.timeout.cancel()
            call.continuation.resume(throwing: SessionLinkError.connectionLost)
        }
    }

    /// Stops waiting for the call `id` and asks the peer to cancel it.
    private func giveUp(_ id: Int, on channel: any Channel, throwing error: any Error) {
        guard let waiting = take(id) else { return }
        try? SessionLinkChannel.send(.cancel(id: id), on: channel)
        waiting.continuation.resume(throwing: error)
    }

    private func take(_ id: Int) -> Waiting? {
        let waiting = state.withLock { $0.waiting.removeValue(forKey: id) }
        waiting?.timeout.cancel()
        return waiting
    }
}
