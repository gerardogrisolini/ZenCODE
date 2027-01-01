//
//  UsageStatisticsRecorder.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Synchronization

/// In-memory accumulator of the usage statistics, flushed to ``UsageStatisticsStore`` off the
/// caller's path.
///
/// Collection is optional and off by default. `record` only updates a dictionary under a lock, and
/// `recordVerdict` only queues a binding verdict: no I/O, no `await`, and while disabled they return
/// without taking the lock. `scheduleFlush` hands both to a detached utility task that appends them
/// to the store; if the deltas fail, the task puts back only those the store reports as unwritten
/// and logs the failure. A month written in part is not put back, nor is a verdict: losing a line
/// beats counting it twice.
public final class UsageStatisticsRecorder: Sendable {
    /// Process-wide recorder, writing to ``UsageStatisticsStore/defaultDirectoryURL()``. Disabled
    /// until something calls ``setEnabled(_:)``.
    public static let shared = UsageStatisticsRecorder(
        directory: { UsageStatisticsStore.defaultDirectoryURL() }
    )

    /// The calendar that gives the `yyyy-MM-dd` day of a request: Gregorian, in the current time
    /// zone (autoupdating, so a long-lived recorder follows a change). Readers that build day
    /// ranges (`/stats`) must use it too.
    public static var dayCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.autoupdatingCurrent
        return calendar
    }

    /// Recorder the clients use. Tests scope their own instance here.
    @TaskLocal public static var current: UsageStatisticsRecorder = .shared

    private struct State {
        var pending: [UsageStatisticsKey: UsageStatisticsEntry] = [:]
        var verdicts: [BindingVerdict] = []
        var writers: [UUID: Task<Void, Never>] = [:]
    }

    private let directory: @Sendable () -> URL
    private let calendar: Calendar
    private let state = Mutex(State())
    private let enabled: Atomic<Bool>

    /// - Parameter directory: resolved synchronously in the caller's context at each
    ///   ``scheduleFlush()`` and ``store()``, so a task-local support directory is honoured.
    public init(
        directory: @escaping @Sendable () -> URL,
        calendar: Calendar = UsageStatisticsRecorder.dayCalendar,
        isEnabled: Bool = false
    ) {
        self.directory = directory
        self.calendar = calendar
        self.enabled = Atomic(isEnabled)
    }

    public var isEnabled: Bool { enabled.load(ordering: .relaxed) }

    /// Turns the collection on or off. What was already recorded is kept and still flushed.
    public func setEnabled(_ enabled: Bool) {
        self.enabled.store(enabled, ordering: .relaxed)
    }

    /// The store this recorder flushes to, in the directory resolved in the caller's context.
    public func store() -> UsageStatisticsStore { UsageStatisticsStore(directory: directory()) }

    /// Adds one request whose stream completed to the pending deltas, also when the round is then
    /// discarded or cancelled: those tokens were consumed. A stream that breaks off or fails has no
    /// usage and is never recorded. Synchronous and cheap.
    ///
    /// A request is grouped by day, `providerID` and `modelID`; `providerName` is a label and the
    /// last one recorded is kept.
    public func record(
        providerID: String,
        providerName: String,
        modelID: String,
        stats: RemoteGenerationStats
    ) {
        guard enabled.load(ordering: .relaxed) else {
            return
        }
        let key = UsageStatisticsKey(
            day: UsageStatisticsDay.string(of: stats.finishedAt, calendar: calendar),
            providerID: providerID,
            modelID: modelID
        )
        let usage = stats.usage
        let cachedInput = max(usage?.cachedPromptTokens ?? 0, 0)
        let input = usage?.promptTokens ?? ((usage?.processedPromptTokens ?? 0) + cachedInput)
        let delta = UsageStatisticsEntry(
            providerName: providerName,
            totals: UsageStatisticsTotals(
                requests: 1,
                inputTokens: max(input, 0),
                cachedInputTokens: cachedInput,
                outputTokens: max(usage?.completionTokens ?? 0, 0),
                requestSeconds: Self.seconds(stats.finishedAt.timeIntervalSince(stats.requestStartedAt)),
                firstTokenSeconds: Self.seconds(stats.prefillElapsed),
                generationSeconds: Self.seconds(stats.generationElapsed)
            )
        )
        state.withLock { state in
            state.pending[key, default: UsageStatisticsEntry(providerName: providerName)].add(delta)
        }
    }

    /// Queues one judgment of a sub-agent for the next flush, only while the collection is on.
    /// Synchronous and cheap, like ``record(providerID:providerName:modelID:stats:)``.
    func recordVerdict(accepted: Bool, complexity: Int, model: String, profile: String) {
        guard isEnabled else {
            return
        }
        let verdict = BindingVerdict(
            accepted: accepted,
            complexity: complexity,
            day: UsageStatisticsDay.string(of: Date(), calendar: calendar),
            model: model,
            profile: profile
        )
        state.withLock { $0.verdicts.append(verdict) }
    }

    /// Moves the pending deltas and verdicts into a background write and returns at once.
    public func scheduleFlush() {
        let (deltas, verdicts) = state.withLock { state in
            let taken = (state.pending, state.verdicts)
            state.pending = [:]
            state.verdicts = []
            return taken
        }
        guard !deltas.isEmpty || !verdicts.isEmpty else {
            return
        }
        // Resolved here: `Task.detached` does not inherit the task-local support directory.
        let writeStore = store()
        let id = UUID()
        // Registered under the lock, which the task takes to unregister: it cannot finish first.
        state.withLock { state in
            state.writers[id] = Task.detached(priority: .utility) { [self] in
                do throws(UsageStatisticsStore.AppendError) {
                    try writeStore.append(deltas)
                } catch {
                    restore(error.unwritten)
                    // Logged from the task, never from `record`: the hot path does not log.
                    ZenLogger.error(
                        .diagnostics,
                        Self.writeFailureMessage(directory: writeStore.directory, error: error)
                    )
                }
                do {
                    try writeStore.append(verdicts)
                } catch {
                    ZenLogger.error(
                        .diagnostics,
                        "\(verdicts.count) binding verdict(s) could not be written to "
                            + "\(writeStore.directory.path): \(error.localizedDescription)"
                    )
                }
                self.state.withLock { $0.writers[id] = nil }
            }
        }
    }

    /// Schedules a flush and waits for every write in progress. A failed write has put back its
    /// unwritten deltas by the time this returns.
    public func flush() async {
        scheduleFlush()
        for writer in state.withLock({ Array($0.writers.values) }) {
            await writer.value
        }
    }

    /// The deltas not yet handed to a write.
    public func pendingSnapshot() -> [UsageStatisticsKey: UsageStatisticsEntry] { state.withLock { $0.pending } }

    /// Puts back deltas that were not written. They are older than whatever was recorded since, so
    /// the provider name recorded in the meantime stays the one that wins.
    private func restore(_ deltas: [UsageStatisticsKey: UsageStatisticsEntry]) {
        state.withLock { state in
            for (key, older) in deltas {
                var merged = older
                if let newer = state.pending[key] {
                    merged.add(newer)
                }
                state.pending[key] = merged
            }
        }
    }

    /// The log line of a failed write. No provider, model, day or token count.
    static func writeFailureMessage(
        directory: URL,
        error: UsageStatisticsStore.AppendError
    ) -> String {
        let dropped = error.partiallyWrittenMonths.count
        return "Usage statistics could not be written to \(directory.path): "
            + "\(error.underlying.localizedDescription); "
            + "\(error.unwritten.count) group(s) kept for the next flush"
            + (dropped > 0 ? ", \(dropped) month(s) dropped after a partial write" : "")
    }

    /// A finite, non-negative time: anything else is 0, as the store would not accept it back.
    private static func seconds(_ value: TimeInterval) -> Double { value.isFinite ? max(value, 0) : 0 }
}
