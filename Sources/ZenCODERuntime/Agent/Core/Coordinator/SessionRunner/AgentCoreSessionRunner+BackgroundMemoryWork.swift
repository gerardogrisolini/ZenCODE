//
//  AgentCoreSessionRunner+BackgroundMemoryWork.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The memory work a turn leaves running after its response has returned:
//  the automatic consolidation of a session and the recall-maintenance flush
//  of a headless run. Every task is tracked here so the next turn of the same
//  session, the session lifecycle, and the runner shutdown can wait for it or
//  cancel it.
//

import Foundation

/// Runner-owned registry of the background memory tasks.
struct AgentCoreBackgroundMemoryWork {
    struct Consolidation {
        let id: UUID
        let task: Task<Void, Never>
    }

    /// At most one consolidation per session: the one of its latest turn.
    var consolidations: [String: Consolidation] = [:]
    var recallFlushes: [UUID: Task<Void, Never>] = [:]
}

extension AgentCoreSessionRunner {
    // MARK: - Automatic consolidation

    /// Runs `operation`, the automatic consolidation of a completed turn, as
    /// background work tracked for `sessionID`. It is registered before the
    /// turn returns, so the next turn of the session, which waits for it
    /// under the same turn lease, always finds it.
    func startMemoryConsolidation(
        sessionID: String,
        _ operation: @escaping @Sendable () async -> Void
    ) {
        let id = UUID()
        let task = Task(name: "Automatic memory consolidation") {
            await operation()
            self.finishMemoryConsolidation(sessionID: sessionID, id: id)
        }
        backgroundMemoryWork.consolidations[sessionID] = .init(id: id, task: task)
    }

    private func finishMemoryConsolidation(sessionID: String, id: UUID) {
        guard backgroundMemoryWork.consolidations[sessionID]?.id == id else { return }
        backgroundMemoryWork.consolidations.removeValue(forKey: sessionID)
    }

    /// Waits for the consolidation the previous turn of `sessionID` left
    /// running, if any. Cancelling the waiter cancels the consolidation, and
    /// the wait ends as soon as the consolidation stops, so a cancelled turn
    /// does not sit out the wait; the caller checks for cancellation once it
    /// returns. Only the proposal request has a deadline of its own (8 s,
    /// `AgentCoreBackend.proposeMemory`): the wait as a whole does not.
    /// `consolidateMemory` also awaits the authorization of the write, which
    /// has none. The built-in authorizers approve `memory.write` and
    /// `memory.update` at once; a custom interactive `authorizeTool` has no
    /// bound, and the wait lasts as long as it does, or until it observes the
    /// cancellation. The headless runner calls it before closing the session,
    /// which would otherwise cancel the consolidation.
    package func waitForMemoryConsolidation(sessionID: String) async {
        guard let task = backgroundMemoryWork.consolidations[sessionID]?.task else { return }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Cancels the consolidation of `sessionID`: its session is closed,
    /// reset, or rebuilt. The generation and permit checks of
    /// `consolidateMemory` still fence a commit that is already under way.
    func cancelMemoryConsolidation(sessionID: String) {
        backgroundMemoryWork.consolidations.removeValue(forKey: sessionID)?.task.cancel()
    }

    /// Cancels the consolidation of every session: the backend is reset or
    /// rebuilt, or every session is reset.
    func cancelAllMemoryConsolidations() {
        for consolidation in backgroundMemoryWork.consolidations.values {
            consolidation.task.cancel()
        }
        backgroundMemoryWork.consolidations.removeAll()
    }

    // MARK: - Recall-maintenance flush (headless runs)

    /// Opts this runner in to flushing the recall maintenance in the
    /// background as soon as each turn's recall has completed, while the
    /// model is awaited, instead of leaving the rewrite of the graph to the
    /// close and the shutdown. Only the headless runner sets it.
    package func enableRecallMaintenanceFlushAfterRecall() {
        flushesRecallMaintenanceAfterRecall = true
    }

    /// Flushes the recall maintenance of every open store as tracked
    /// background work. A failure is only logged: the maintenance stays
    /// pending, and the close and shutdown flushes write it as before.
    func startRecallMaintenanceFlush() {
        let id = UUID()
        let registry = memoryGraphStoreRegistry
        let task = Task(name: "Recall maintenance flush") {
            do {
                try await registry.flushAll()
            } catch {
                ZenLogger.warning(
                    .memory,
                    "background recall-maintenance flush failed: \(error.localizedDescription)"
                )
            }
            self.finishRecallMaintenanceFlush(id: id)
        }
        backgroundMemoryWork.recallFlushes[id] = task
    }

    private func finishRecallMaintenanceFlush(id: UUID) {
        backgroundMemoryWork.recallFlushes.removeValue(forKey: id)
    }

    // MARK: - Shutdown

    /// Waits for every background memory task registered so far: the
    /// consolidations and the recall-maintenance flushes. A consolidation's
    /// proposal request has a deadline of 8 s, but its authorization has none:
    /// the built-in authorizers approve the write at once, a custom
    /// interactive `authorizeTool` can hold the shutdown for as long as it
    /// takes to answer.
    func waitForBackgroundMemoryWork() async {
        let tasks = backgroundMemoryWork.consolidations.values.map(\.task)
            + Array(backgroundMemoryWork.recallFlushes.values)
        for task in tasks {
            await task.value
        }
    }
}
