//
//  ACPPromptQueue.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// The `session/prompt` requests of an ACP v2 connection whose message is not
/// inserted yet, in the order they arrived.
///
/// A prompt joins in the first synchronous step of its request, so the order
/// of the queue is the order of arrival. It leaves exactly once, and whoever
/// takes it out answers its requests: the turn that inserts its message, the
/// failure that prevents it, the cancellation that drops it, or the delivery of
/// a message for a sub-agent, which waits for no turn. No request is therefore
/// answered twice, whichever of them comes first.
///
/// The queue also keeps who waits for the foreground of a session, a queued
/// prompt, a turn from Telegram, or the request that closes the session (see
/// ``ZenCODEACPBridge/waitForForeground(until:)``).
struct ACPPromptQueue {
    struct Prompt: Sendable {
        let id: UUID
        let session: ZenCODEACPBridge.SessionBinding
        /// The id the message gets if it is inserted.
        let messageID: String
        /// The content blocks of the message, as the client sent them.
        let content: JSONValue
        let idempotencyKey: String?
        /// The requests that wait for the outcome: the first one, and its
        /// retries with the same key.
        fileprivate(set) var requestIDs: [JSONValue]
        /// The wait for the prompt's turn, cancelled when the prompt is
        /// dropped.
        fileprivate(set) var admission: Task<ChatPromptReservation, any Error>?
    }

    private var prompts: [Prompt] = []
    /// The prompts that left the queue and are on their way to a sub-agent: no
    /// cancellation reaches them, but a retry still joins them.
    private var deliveries: [Prompt] = []
    private var foregroundWaiters: [CheckedContinuation<Void, Never>] = []

    // MARK: - Joining

    /// Adds the request `requestID` to the prompt that already holds its key.
    /// `false` when none does.
    mutating func join(
        requestID: JSONValue?,
        idempotencyKey: String,
        session: ZenCODEACPBridge.SessionBinding
    ) -> Bool {
        let requestIDs = requestID.map { [$0] } ?? []
        func holdsKey(_ prompt: Prompt) -> Bool {
            prompt.session == session && prompt.idempotencyKey == idempotencyKey
        }
        if let index = prompts.firstIndex(where: holdsKey) {
            prompts[index].requestIDs += requestIDs
        } else if let index = deliveries.firstIndex(where: holdsKey) {
            deliveries[index].requestIDs += requestIDs
        } else {
            return false
        }
        return true
    }

    /// Adds a prompt at the end of the queue.
    mutating func append(
        requestID: JSONValue?,
        messageID: String,
        content: JSONValue,
        idempotencyKey: String?,
        session: ZenCODEACPBridge.SessionBinding
    ) -> Prompt {
        let prompt = Prompt(
            id: UUID(),
            session: session,
            messageID: messageID,
            content: content,
            idempotencyKey: idempotencyKey,
            requestIDs: requestID.map { [$0] } ?? []
        )
        prompts.append(prompt)
        return prompt
    }

    mutating func setAdmission(_ admission: Task<ChatPromptReservation, any Error>, of id: UUID) {
        guard let index = prompts.firstIndex(where: { $0.id == id }) else { return }
        prompts[index].admission = admission
    }

    // MARK: - Reading

    func contains(_ id: UUID) -> Bool {
        prompts.contains { $0.id == id }
    }

    /// Whether no prompt of the same session arrived before the prompt `id`.
    func isFirst(_ id: UUID) -> Bool {
        guard let prompt = prompts.first(where: { $0.id == id }) else { return false }
        return prompts.first { $0.session == prompt.session }?.id == id
    }

    // MARK: - Leaving

    /// Takes the prompt `id` out; `nil` when it already left.
    mutating func take(_ id: UUID) -> Prompt? {
        takeAll { $0.id == id }.first
    }

    /// Takes out the prompts one of whose requests is `requestID`: one, unless
    /// the client used the id twice.
    mutating func takeAll(requestID: JSONValue) -> [Prompt] {
        takeAll { $0.requestIDs.contains(requestID) }
    }

    mutating func takeAll(of session: ZenCODEACPBridge.SessionBinding) -> [Prompt] {
        takeAll { $0.session == session }
    }

    mutating func takeAll(where condition: (Prompt) -> Bool = { _ in true }) -> [Prompt] {
        let taken = prompts.filter(condition)
        prompts.removeAll(where: condition)
        return taken
    }

    /// Takes the prompt `id` out to deliver it to a sub-agent. `false` when it
    /// already left: whoever took it answers it, and nothing is delivered.
    mutating func beginDelivery(_ id: UUID) -> Bool {
        guard let prompt = take(id) else { return false }
        deliveries.append(prompt)
        return true
    }

    /// Ends the delivery of the prompt `id`, and returns it with every request
    /// that waits for its outcome, the retries that came meanwhile included.
    mutating func endDelivery(_ id: UUID) -> Prompt? {
        guard let index = deliveries.firstIndex(where: { $0.id == id }) else { return nil }
        return deliveries.remove(at: index)
    }

    // MARK: - Waiting

    mutating func addForegroundWaiter(_ waiter: CheckedContinuation<Void, Never>) {
        foregroundWaiters.append(waiter)
    }

    mutating func takeForegroundWaiters() -> [CheckedContinuation<Void, Never>] {
        defer { foregroundWaiters.removeAll() }
        return foregroundWaiters
    }
}

extension ZenCODEACPBridge {
    /// Suspends until `condition` holds, or the bridge shuts down. The
    /// condition is checked again whenever a prompt leaves the queue, the
    /// foreground work of a session ends, a session starts to close, or a
    /// restore ends (``foregroundDidChange()``).
    func waitForForeground(until condition: () -> Bool) async {
        while !isShutDown, !condition() {
            await withCheckedContinuation { promptQueue.addForegroundWaiter($0) }
        }
    }

    /// Wakes whoever waits in ``waitForForeground(until:)``.
    func foregroundDidChange() {
        for waiter in promptQueue.takeForegroundWaiters() {
            waiter.resume()
        }
    }

    /// Drops the queued prompts of the incarnation `session`, without
    /// suspending: nothing of them is inserted. The caller answers them
    /// (``answerDroppedPrompts(_:)``).
    func dropQueuedPrompts(of session: SessionBinding) -> [ACPPromptQueue.Prompt] {
        drop(promptQueue.takeAll(of: session))
    }

    /// Drops every queued prompt and ends every wait, for `shutdown()`: nobody
    /// answers them, the transport is closing.
    func dropQueuedPrompts() {
        _ = drop(promptQueue.takeAll())
    }

    func drop(_ prompts: [ACPPromptQueue.Prompt]) -> [ACPPromptQueue.Prompt] {
        for prompt in prompts {
            prompt.admission?.cancel()
        }
        foregroundDidChange()
        return prompts
    }

    /// Answers the prompts a cancellation dropped before their message was
    /// inserted.
    func answerDroppedPrompts(_ prompts: [ACPPromptQueue.Prompt]) async {
        for prompt in prompts {
            await answer(prompt, failure: CancellationError())
        }
    }

    /// Answers every request of a prompt whose message is not inserted.
    func answer(_ prompt: ACPPromptQueue.Prompt, failure: any Error) async {
        for requestID in prompt.requestIDs {
            await answerFailure(failure, id: requestID)
        }
    }
}
