//
//  TerminalTelegramTurnProgressReporter+ResponseBuffer.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore

extension TerminalTelegramTurnProgressReporter {
    // MARK: - Root response buffer

    /// `true` when aggregated root response text is waiting for its boundary.
    var hasPendingAgentResponse: Bool {
        !pendingAgentResponse.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Aggregates one visible root response delta.
    ///
    /// Nothing is queued here: a delta is not yet a response. The buffer is
    /// bounded by ``maximumRichTextLength`` so a long block cannot grow
    /// unbounded.
    func appendAgentResponseDelta(_ delta: String) async {
        guard !delta.isEmpty else {
            return
        }
        let remainingCount = Self.maximumRichTextLength - pendingAgentResponseLength
        guard remainingCount > 0 else {
            return
        }
        let accepted = delta.prefix(remainingCount)
        pendingAgentResponse.append(contentsOf: accepted)
        pendingAgentResponseLength += accepted.count
        if let draftStreamer { await draftStreamer.append(delta) }
    }

    /// Publishes the aggregated root response as one intermediate message.
    ///
    /// Called at the boundary that proves the block complete, so the remote
    /// chat receives the same response the terminal rendered before the tool.
    ///
    /// - Returns: `true` when a message was queued.
    @discardableResult
    func publishPendingAgentResponseAtBoundary() async -> Bool {
        let text = pendingAgentResponse
            .trimmingCharacters(in: .whitespacesAndNewlines)
        pendingAgentResponse.removeAll(keepingCapacity: true)
        pendingAgentResponseLength = 0
        await rotateDraftStreamer()
        guard !text.isEmpty else {
            return false
        }
        enqueue(.agentResponse(text))
        return true
    }

    /// Returns the aggregated trailing root response without queueing it.
    ///
    /// The finalization path reads it to send the turn's final response
    /// alone, instead of the accumulated turn text that already contains every
    /// intermediate response published at its own boundary.
    func pendingAgentResponseText() -> String {
        pendingAgentResponse.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Drops the aggregated root response without publishing it.
    ///
    /// Trailing content that no tool call followed belongs to the turn's final
    /// response, which is delivered once by the finalization path; discarding
    /// it here is what keeps that response from being sent twice.
    func discardPendingAgentResponse() async {
        pendingAgentResponse.removeAll(keepingCapacity: false)
        pendingAgentResponseLength = 0
        await rotateDraftStreamer()
    }

    func ownsStoppedDraft(chatID: Int64, draftID: Int) async -> Bool {
        await draftStreamer?.owns(chatID: chatID, draftID: draftID) == true
    }

    /// Fences draft/card activity for finish, error, cancellation, rebind and
    /// teardown. Progress cards are deleted; persistent turn messages remain,
    /// the activity and sub-agent status messages included, which receive no
    /// further edit: a call still running keeps its neutral marker and gets
    /// no time, since only its result would carry one.
    func retire() async {
        guard !isRetired else { return }
        isRetired = true
        // Synchronous epoch invalidation happens before any suspension in retire,
        // so an already-extracted delayed send is fenced at service admission.
        wireFence.invalidate()
        pendingAgentResponse.removeAll()
        pendingAgentResponseLength = 0
        let abandoned = queue
        queue.removeAll()
        for item in abandoned {
            item.abandon()
        }
        let task = drainTask
        task?.cancel()
        let editableMessages = activityBlocks.map(\.ledger) + (subAgentStatus.map { [$0] } ?? [])
        openActivityBlock = nil
        runningToolCallRows.removeAll()
        for ledger in editableMessages {
            await ledger.retire()
        }
        await draftStreamer?.finish()
        draftStreamer = nil
        await progressCards?.retire()
    }

    /// Replacement/invalidation barrier. Revocation happens synchronously in
    /// `retire()`; this join is deliberately separate so ordinary completion can
    /// retire without waiting on a stale producer, while a new turn cannot adopt
    /// ownership until the old reporter has no send in flight.
    func revokeAndWait() async {
        await retire()
        await waitForWireQuiescence?(wireFence)
    }

    private func rotateDraftStreamer() async {
        let previous = draftStreamer
        if let previous { await previous.finish() }
        if let sendDraft {
            draftStreamer = TerminalTelegramDraftStreamer(chatID: chatID, sendDraft: sendDraft)
        } else {
            draftStreamer = nil
        }
    }

    /// Queues an authorization payload and waits for its delivery result.
    ///
    /// - Returns: `true` when Telegram accepted the message.
    @discardableResult
    func send(_ payload: TerminalTelegramTurnPayload) async -> Bool {
        guard !payload.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        return await withCheckedContinuation { continuation in
            enqueue(payload.text, deliveryContinuation: continuation)
        }
    }

    /// Waits until every queued payload has been delivered.
    func flush() async {
        guard isDraining || !queue.isEmpty else {
            return
        }
        await withCheckedContinuation { continuation in
            idleWaiters.append(continuation)
        }
    }

    /// Queues a text message, closing the activity message: it is a new
    /// message in the chat. The text is bounded by
    /// ``maximumRichTextLength``: the send splits it into as many messages as
    /// it needs.
    func enqueue(
        _ message: String,
        deliveryContinuation: CheckedContinuation<Bool, Never>?
    ) {
        guard !isRetired else {
            deliveryContinuation?.resume(returning: false)
            return
        }
        guard let text = message.nilIfBlank else {
            deliveryContinuation?.resume(returning: false)
            return
        }
        closeActivityMessage()
        append(.message(
            text: String(text.prefix(Self.maximumRichTextLength)),
            deliveryContinuation: deliveryContinuation
        ))
    }

    func append(_ item: QueuedItem) {
        queue.append(item)
        startDrainingIfNeeded()
    }

    private func startDrainingIfNeeded() {
        guard !isDraining else {
            return
        }
        isDraining = true
        drainTask = Task(name: "ZenCODE.Telegram.progress-drain") { [weak self] in
            await self?.drain()
        }
    }

    private func drain() async {
        while let item = nextItem() {
            guard !Task.isCancelled, !isRetired else {
                item.abandon()
                continue
            }
            switch item {
            case let .message(text, deliveryContinuation):
                let delivered = await sendMessage(text, chatID)
                deliveryContinuation?.resume(returning: delivered)
            case let .progressCard(text):
                if let progressCards {
                    await progressCards.update(text: text)
                }
            case let .thought(text):
                _ = await activityWire?.sendThought(text, chatID)
            case let .editable(ledger, text):
                if await !ledger.update(text: text) {
                    editableMessageWasFenced(ledger)
                }
            }
        }
    }

    private func nextItem() -> QueuedItem? {
        guard !queue.isEmpty else {
            isDraining = false
            drainTask = nil
            let waiters = idleWaiters
            idleWaiters.removeAll()
            for waiter in waiters {
                waiter.resume()
            }
            return nil
        }
        return queue.removeFirst()
    }
}
