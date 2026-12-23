//
//  AgentSharedChatCoordinator+Evaluation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

extension AgentSharedChatCoordinator {
    // MARK: - Monitor

    func startMonitorIfNeeded(roomID: String) {
        guard var room = rooms[roomID], room.monitorTask == nil else { return }
        let (signals, signalContinuation) = AsyncStream<Void>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        room.signal = signalContinuation
        // Safety net for a rebuilt backend: wake-up callbacks cannot survive every reset.
        room.tickerTask = Task(name: "ZenCODE.shared-chat.monitor-tick") { [pollInterval] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: pollInterval)
                } catch {
                    return
                }
                signalContinuation.yield()
            }
        }
        room.monitorTask = Task(name: "ZenCODE.shared-chat.monitor") { [weak self] in
            for await _ in signals {
                if Task.isCancelled { break }
                await self?.poll(roomID: roomID)
            }
        }
        rooms[roomID] = room
    }

    // MARK: - Internals

    /// Allocates a room instance with a fresh generation. Rooms are only ever
    /// created here, so no code path can hand out a room that an in-flight poll
    /// could confuse with the instance it started on.
    func allocateRoomGeneration() -> UInt64 {
        defer { nextRoomGeneration += 1 }
        return nextRoomGeneration
    }

    func makeRoom() -> Room {
        Room(generation: allocateRoomGeneration())
    }

    /// The single-flight decision. It is deliberately synchronous: no suspension
    /// happens between reading the busy state and publishing a trigger, so two
    /// concurrent callers cannot both decide that the room is idle.
    func evaluate(roomID: String) {
        guard var room = rooms[roomID],
              room.activeTrigger == nil,
              !room.isBusy,
              // A source being rebuilt cannot host a turn; the offer waits for `endReset`.
              !room.isAwaitingSourceRebuild,
              !room.pending.isEmpty,
              // Without a live consumer the batch stays queued.
              !room.subscribers.isEmpty else {
            return
        }
        let batch = Array(room.pending.prefix(AgentSharedChat.maximumMessagesPerInjectedPrompt))
        room.pending.removeFirst(batch.count)
        let trigger = AgentSharedChatAutoTrigger(
            roomID: roomID,
            messages: batch,
            prompt: Self.coordinatorPrompt(for: batch)
        )
        room.activeTrigger = trigger
        room.triggerReofferCount = 0
        rooms[roomID] = room
        emit(.autoTrigger(trigger), roomID: roomID)
    }

    func requeueActiveTrigger(_ room: inout Room) {
        guard let trigger = room.activeTrigger else { return }
        room.activeTrigger = nil
        room.triggerReofferCount = 0
        requeue(trigger.messages, in: &room)
    }

    /// Releases the room's claim.
    ///
    /// ``ClaimRelease/requeueingUnconsumedBatch`` is the safe default for every
    /// path that gives a turn back: it returns the batch only while no turn has
    /// injected it, so a claim released while its generation is running cannot
    /// deliver the same messages twice.
    func releaseClaim(_ room: inout Room, _ policy: ClaimRelease) {
        guard let claim = room.claim else { return }
        room.claim = nil
        guard policy == .requeueingUnconsumedBatch, !claim.isConsumed else { return }
        requeue(claim.messages, in: &room)
    }

    /// Returns undelivered messages to the head of the queue. The bound is
    /// enforced from the tail so the oldest live message survives a requeue.
    func requeue(_ messages: [AgentSharedChat.Message], in room: inout Room) {
        guard !messages.isEmpty else { return }
        room.pending.insert(contentsOf: messages, at: 0)
        if room.pending.count > Self.maximumPendingMessages {
            room.pending.removeLast(room.pending.count - Self.maximumPendingMessages)
        }
    }

    static func normalizedRoomID(_ rawValue: String) -> String {
        AgentSharedChat.boundedRoomIdentifier(rawValue)
    }

    /// Core-owned prompt text for a synthetic coordinator turn, shared by every
    /// consumer so terminal and headless drivers inject identical content.
    ///
    /// Message content is quoted by ``AgentSharedChat/promptTranscript(for:)``,
    /// so no sender name or message body can forge a second sender header.
    public static func coordinatorPrompt(
        for messages: [AgentSharedChat.Message]
    ) -> String {
        """
        [Live chat messages]
        \(AgentSharedChat.promptTranscript(for: messages))

        \(AgentSharedChat.promptTrustBoundaryNote)
        Reply to the sender through this chat using the `agent.message` tool: address a delegated agent by its `id`/`name`, or use `to: "all"` so the operator and every active agent see the reply. Your ordinary output does not reach this chat, so any reply to a chat message must be sent via `agent.message`. Coordinate the active work and do not claim that this transient message bus is persisted.
        """
    }
}
