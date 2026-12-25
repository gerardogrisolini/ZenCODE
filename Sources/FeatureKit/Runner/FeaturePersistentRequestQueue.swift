import Foundation
import Synchronization

/// The requests one persistent connection has read and not answered yet.
///
/// They run one at a time, in arrival order, each in its own task, so the reader
/// that owns the queue can cancel one while it keeps reading.
struct FeaturePersistentRequestQueue {
    private struct Entry {
        let id: UUID
        let progress: Progress
        let task: Task<Void, Never>
    }

    /// Settles who comes first, the start of a request or its cancellation.
    private final class Progress: Sendable {
        private enum Phase {
            case queued
            case running
            case ended
        }

        private let phase = Mutex(Phase.queued)

        var hasEnded: Bool {
            phase.withLock { $0 == .ended }
        }

        /// False when the request was cancelled while it was queued.
        func start() -> Bool {
            phase.withLock { phase in
                guard phase == .queued else {
                    return false
                }
                phase = .running
                return true
            }
        }

        /// True when the request had not started, and now never will.
        func drop() -> Bool {
            phase.withLock { phase in
                guard phase == .queued else {
                    return false
                }
                phase = .ended
                return true
            }
        }

        func end() {
            phase.withLock { $0 = .ended }
        }
    }

    private var entries: [Entry] = []

    var isIdle: Bool {
        entries.allSatisfy(\.progress.hasEnded)
    }

    /// Runs `body` after the requests appended before it.
    mutating func append(id: UUID, _ body: @escaping @Sendable () async -> Void) {
        entries.removeAll(where: \.progress.hasEnded)
        let previous = entries.last?.task
        let progress = Progress()
        let task = Task(name: "Persistent feature request") {
            // Not interrupted by a cancellation, so requests never overlap.
            await previous?.value
            guard progress.start() else {
                return
            }
            await body()
            progress.end()
        }
        entries.append(Entry(id: id, progress: progress, task: task))
    }

    /// Cancels the request `id`: a running one still answers by itself. Returns
    /// true when it had not started, so the caller has to answer it. An unknown
    /// or ended request is left alone.
    func cancel(_ id: UUID) -> Bool {
        guard let entry = entries.last(where: { $0.id == id }) else {
            return false
        }
        if entry.progress.drop() {
            return true
        }
        entry.task.cancel()
        return false
    }

    /// Drops the queued requests, cancels the running one, and waits for it no
    /// longer than `limit`.
    func cancelAll(waitingAtMost limit: Duration) async {
        for entry in entries where !entry.progress.drop() {
            entry.task.cancel()
        }
        let running = entries.map(\.progress)
        // In a task of its own: the caller may be cancelled, which must not
        // shorten the wait.
        await Task(name: "Persistent feature request end") {
            let deadline = ContinuousClock.now.advanced(by: limit)
            while !running.allSatisfy(\.hasEnded), ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(20))
            }
        }.value
    }
}
