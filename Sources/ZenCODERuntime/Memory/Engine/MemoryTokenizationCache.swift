//
//  MemoryTokenizationCache.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The in-process, bounded cache of the lexical tokenizations of the memory
//  texts, shared by every BM25 corpus of the process.
//

import Foundation
import Synchronization

/// The tokenization of one text as the lexical retrieval reads it: how many
/// times each ``MemoryTokenizer`` token occurs in it, and how many tokens it
/// has. A pure function of the text.
struct MemoryTextTokenization: Sendable, Equatable {
    let termFrequencies: [String: Int]
    let length: Int

    init(text: String) {
        let tokens = MemorySearch.tokens(text)
        var frequencies: [String: Int] = [:]
        for token in tokens { frequencies[token, default: 0] += 1 }
        termFrequencies = frequencies
        length = tokens.count
    }
}

/// A text as a key of ``MemoryTokenizationCache``: two keys are equal only
/// when their UTF-8 bytes are identical, so a cached tokenization is always
/// that of exactly the text looked up (a canonically equivalent text with
/// other bytes is another key). The hash of the bytes is computed once, when
/// the key is made, outside the cache lock.
struct MemoryTokenizationKey: Hashable, Sendable {
    let text: String
    private let digest: Int

    init(_ text: String) {
        var text = text
        text.makeContiguousUTF8()
        var hasher = Hasher()
        hasher.combine(text.utf8.count)
        text.withUTF8 { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
        self.text = text
        digest = hasher.finalize()
    }

    static func == (lhs: MemoryTokenizationKey, rhs: MemoryTokenizationKey) -> Bool {
        guard lhs.digest == rhs.digest else { return false }
        var left = lhs.text
        var right = rhs.text
        return left.withUTF8 { leftBytes in
            right.withUTF8 { rightBytes in
                bytesEqual(UnsafeRawBufferPointer(leftBytes), UnsafeRawBufferPointer(rightBytes))
            }
        }
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(digest)
    }

    /// Byte equality in plain Swift (no libc import), eight bytes at a time.
    private static func bytesEqual(_ lhs: UnsafeRawBufferPointer, _ rhs: UnsafeRawBufferPointer) -> Bool {
        guard lhs.count == rhs.count else { return false }
        // Both empty, or the same storage.
        if lhs.count == 0 || lhs.baseAddress == rhs.baseAddress { return true }
        let wordSize = MemoryLayout<UInt64>.size
        var offset = 0
        while offset + wordSize <= lhs.count {
            guard lhs.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
                    == rhs.loadUnaligned(fromByteOffset: offset, as: UInt64.self) else { return false }
            offset += wordSize
        }
        while offset < lhs.count {
            guard lhs[offset] == rhs[offset] else { return false }
            offset += 1
        }
        return true
    }
}

/// The tokenizations of the memory texts, kept in process between lexical
/// retrievals so an unchanged entry is tokenized and stemmed once rather than
/// by every BM25 corpus built over it: by both branches of the automatic
/// recall race, by every turn, by `memory.search`.
///
/// - **Key.** The text itself, byte for byte (``MemoryTokenizationKey``): a
///   tokenization is a pure function of the text, so the cache is correct by
///   construction. An edited entry has another text and is tokenized again; the
///   old text is never looked up again and leaves the cache by eviction.
/// - **Limits.** At most ``maximumEntries`` texts and about
///   ``maximumEstimatedBytes`` bytes (``estimatedBytes(text:tokenization:)``:
///   the retained text plus each distinct term). Whenever an insertion exceeds
///   either limit, the least recently used texts (looked up or stored least
///   recently) are evicted until *both* counts are back at the low-water mark of
///   their limit, 90% of it (``lowWaterMark(of:)``): evicting only just below
///   the limit would sort every entry by recency on nearly every insertion once
///   the cache is full, under the lock, while evicting to the mark leaves room
///   for the next tenth of the limit to be stored without any eviction. A limit
///   below 10 has no margin and evicts exactly down to the limit; a limit of
///   `0` retains nothing: every lookup tokenizes.
/// - **Coalescing.** ``tokenizations(of:)`` tokenizes the texts that are neither
///   cached nor already being tokenized in one unstructured task and records
///   them as in flight; a concurrent call that needs one of them awaits that
///   task instead of tokenizing it again. Nothing blocks a thread: the lock is
///   held only to look up and record, never while tokenizing, and a waiter
///   suspends on the task's value. The task is not a child of any caller, so
///   cancelling one caller does not cancel the work another awaits, and a
///   cancelled caller returns when the work completes. The synchronous
///   ``tokenizationsWithoutCoalescing(of:)`` reads and fills the same cache but
///   does not wait for work in flight.
///
/// Nothing is persisted: the cache lives in memory only, and the graph files,
/// their format and `graph_version` are unaffected.
final class MemoryTokenizationCache: Sendable {
    /// Default ``maximumEntries``. Every entry of a graph takes two texts (its
    /// searchable text for the corpus, its content for the entity ranking), so
    /// this holds the tokenizations of a graph of about 16 000 entries: a limit
    /// below the size of the graph would evict the oldest texts before the
    /// next retrieval looks them up again, a cyclic least-recently-used pattern
    /// with no hit at all. The real memory bound is the estimated byte budget
    /// below, not this count.
    static let defaultMaximumEntries = 32_768
    /// Default ``maximumEstimatedBytes``: 32 MiB.
    static let defaultMaximumEstimatedBytes = 32 * 1_024 * 1_024

    /// The process-wide cache every BM25 index and lexical pass uses unless
    /// another is injected.
    static let shared = MemoryTokenizationCache()

    /// What one cache instance did since it was created, and what it holds.
    struct Statistics: Sendable, Equatable {
        /// Texts this instance tokenized (cache misses actually tokenized).
        var tokenizations = 0
        /// Lookups served from the cache.
        var hits = 0
        /// Lookups that awaited a tokenization already in flight.
        var coalescedWaits = 0
        /// Texts evicted to respect the limits.
        var evictions = 0
        /// Texts currently cached.
        var entryCount = 0
        /// Estimated bytes of the cached texts and tokenizations.
        var estimatedBytes = 0
        /// Coalesced tokenization tasks still running.
        var buildsInFlight = 0
    }

    let maximumEntries: Int
    let maximumEstimatedBytes: Int
    /// Test seam: awaited by every coalesced tokenization task before it
    /// tokenizes, so a test can hold a build in flight. `nil` in production.
    private let coalescedBuildHook: (@Sendable () async -> Void)?
    private let state = Mutex(State())

    init(
        maximumEntries: Int = defaultMaximumEntries,
        maximumEstimatedBytes: Int = defaultMaximumEstimatedBytes,
        coalescedBuildHook: (@Sendable () async -> Void)? = nil
    ) {
        self.maximumEntries = max(0, maximumEntries)
        self.maximumEstimatedBytes = max(0, maximumEstimatedBytes)
        self.coalescedBuildHook = coalescedBuildHook
    }

    var statistics: Statistics {
        state.withLock { state in
            var statistics = state.statistics
            statistics.entryCount = state.entries.count
            statistics.estimatedBytes = state.estimatedBytes
            statistics.buildsInFlight = Set(state.inFlight.values.map(\.buildID)).count
            return statistics
        }
    }

    /// Whether `text` is cached, without counting a lookup or refreshing its
    /// recency.
    func contains(_ text: String) -> Bool {
        let key = MemoryTokenizationKey(text)
        return state.withLock { $0.entries[key] != nil }
    }

    /// The tokenization of each of `texts`, in order, from the cache or
    /// tokenized now; a text being tokenized by a concurrent call is awaited
    /// rather than tokenized twice. See the type documentation.
    func tokenizations(of texts: [String]) async -> [MemoryTextTokenization] {
        guard !texts.isEmpty else { return [] }
        let keys = texts.map(MemoryTokenizationKey.init)
        let plan = state.withLock { state -> CoalescedPlan in
            var resolved = [MemoryTextTokenization?](repeating: nil, count: keys.count)
            var awaited: [UInt64: AwaitedBuild] = [:]
            var ownKeys: [MemoryTokenizationKey] = []
            var ownIndices: [MemoryTokenizationKey: Int] = [:]
            var ownSlots: [(position: Int, index: Int)] = []
            for (position, key) in keys.enumerated() {
                if let cached = state.lookUp(key) {
                    resolved[position] = cached
                } else if let flight = state.inFlight[key] {
                    state.statistics.coalescedWaits += 1
                    awaited[flight.buildID, default: AwaitedBuild(task: flight.task)]
                        .slots.append((position, flight.index))
                } else if let index = ownIndices[key] {
                    ownSlots.append((position, index))
                } else {
                    ownIndices[key] = ownKeys.count
                    ownSlots.append((position, ownKeys.count))
                    ownKeys.append(key)
                }
            }
            if !ownKeys.isEmpty {
                let buildID = state.nextBuildID
                state.nextBuildID &+= 1
                // Unstructured on purpose: it must outlive a cancelled caller
                // that another caller is waiting with.
                let task = Task { [self, ownKeys] in
                    await self.build(ownKeys, buildID: buildID)
                }
                for (index, key) in ownKeys.enumerated() {
                    state.inFlight[key] = InFlight(buildID: buildID, task: task, index: index)
                }
                awaited[buildID] = AwaitedBuild(task: task, slots: ownSlots)
            }
            return CoalescedPlan(resolved: resolved, awaited: Array(awaited.values))
        }

        var results = plan.resolved
        for build in plan.awaited {
            let values = await build.task.value
            for slot in build.slots {
                results[slot.position] = values[slot.index]
            }
        }
        return Self.complete(results)
    }

    /// The tokenization of each of `texts`, in order, from the cache or
    /// tokenized now on the calling thread, for the synchronous lexical
    /// passes. It does not wait for a tokenization in flight: a text being
    /// tokenized by a concurrent ``tokenizations(of:)`` is tokenized again.
    func tokenizationsWithoutCoalescing(of texts: [String]) -> [MemoryTextTokenization] {
        guard !texts.isEmpty else { return [] }
        let keys = texts.map(MemoryTokenizationKey.init)
        let cached = state.withLock { state -> [MemoryTextTokenization?] in
            keys.map { state.lookUp($0) }
        }

        var missingKeys: [MemoryTokenizationKey] = []
        var missingIndices: [MemoryTokenizationKey: Int] = [:]
        for (position, key) in keys.enumerated() where cached[position] == nil && missingIndices[key] == nil {
            missingIndices[key] = missingKeys.count
            missingKeys.append(key)
        }
        guard !missingKeys.isEmpty else { return Self.complete(cached) }

        let built = missingKeys.map { MemoryTextTokenization(text: $0.text) }
        let costs = zip(missingKeys, built).map { Self.estimatedBytes(text: $0.text, tokenization: $1) }
        state.withLock { state in
            state.store(missingKeys, built, costs: costs, limits: limits)
        }
        return Self.complete(keys.enumerated().map { position, key in
            cached[position] ?? missingIndices[key].map { built[$0] }
        })
    }

    /// The estimated memory a cached tokenization keeps alive: the UTF-8 bytes
    /// of the retained text, the bytes of each distinct term plus 48 for its
    /// dictionary slot (string and count), and 128 of fixed overhead. An
    /// estimate, not a measurement: it only has to grow with what is retained.
    static func estimatedBytes(text: String, tokenization: MemoryTextTokenization) -> Int {
        var bytes = 128 + text.utf8.count
        for term in tokenization.termFrequencies.keys {
            bytes += 48 + term.utf8.count
        }
        return bytes
    }

    /// The level an eviction brings a limit down to: 90% of it, rounded up, so
    /// a limit below 10 evicts exactly down to the limit and `0` stays `0`.
    static func lowWaterMark(of limit: Int) -> Int {
        let limit = max(0, limit)
        return limit - limit / 10
    }

    // MARK: - Private

    /// The slots of a lookup, once every one is resolved. A slot still `nil`
    /// would silently shorten the result and shift every later tokenization
    /// against the texts the caller zips it with, so it is a programmer error.
    private static func complete(_ slots: [MemoryTextTokenization?]) -> [MemoryTextTokenization] {
        slots.map { slot in
            guard let slot else {
                preconditionFailure("MemoryTokenizationCache left a text without a tokenization")
            }
            return slot
        }
    }

    private var limits: Limits {
        Limits(entries: maximumEntries, bytes: maximumEstimatedBytes)
    }

    /// Tokenizes `keys` (the body of a coalesced task), stores the results and
    /// releases their in-flight records.
    private func build(_ keys: [MemoryTokenizationKey], buildID: UInt64) async -> [MemoryTextTokenization] {
        if let coalescedBuildHook {
            await coalescedBuildHook()
        }
        let built = keys.map { MemoryTextTokenization(text: $0.text) }
        let costs = zip(keys, built).map { Self.estimatedBytes(text: $0.text, tokenization: $1) }
        state.withLock { state in
            for key in keys where state.inFlight[key]?.buildID == buildID {
                state.inFlight[key] = nil
            }
            state.store(keys, built, costs: costs, limits: limits)
        }
        return built
    }

    private struct Limits: Sendable {
        let entries: Int
        let bytes: Int
    }

    private struct Entry: Sendable {
        let tokenization: MemoryTextTokenization
        let estimatedBytes: Int
        /// Recency stamp: the cache clock at the last lookup or store.
        var lastUse: UInt64
    }

    private struct InFlight: Sendable {
        let buildID: UInt64
        let task: Task<[MemoryTextTokenization], Never>
        /// Position of the text in the task's result.
        let index: Int
    }

    private struct AwaitedBuild: Sendable {
        let task: Task<[MemoryTextTokenization], Never>
        var slots: [(position: Int, index: Int)] = []
    }

    private struct CoalescedPlan: Sendable {
        let resolved: [MemoryTextTokenization?]
        let awaited: [AwaitedBuild]
    }

    private struct State: Sendable {
        var entries: [MemoryTokenizationKey: Entry] = [:]
        var inFlight: [MemoryTokenizationKey: InFlight] = [:]
        var estimatedBytes = 0
        /// Monotonic: every lookup hit and every store takes the next value,
        /// so recency stamps are unique and eviction order is total.
        var clock: UInt64 = 0
        var nextBuildID: UInt64 = 0
        var statistics = Statistics()

        mutating func lookUp(_ key: MemoryTokenizationKey) -> MemoryTextTokenization? {
            guard let index = entries.index(forKey: key) else { return nil }
            clock &+= 1
            entries.values[index].lastUse = clock
            statistics.hits += 1
            return entries.values[index].tokenization
        }

        mutating func store(
            _ keys: [MemoryTokenizationKey],
            _ tokenizations: [MemoryTextTokenization],
            costs: [Int],
            limits: Limits
        ) {
            statistics.tokenizations += keys.count
            for (offset, key) in keys.enumerated() {
                clock &+= 1
                let entry = Entry(tokenization: tokenizations[offset], estimatedBytes: costs[offset], lastUse: clock)
                if let previous = entries.updateValue(entry, forKey: key) {
                    estimatedBytes -= previous.estimatedBytes
                }
                estimatedBytes += entry.estimatedBytes
            }
            evict(limits: limits)
        }

        /// Evicts the least recently used texts until both counts are at the
        /// low-water mark of their limit, once either limit is exceeded. Nothing
        /// happens, and nothing is sorted, while both limits hold.
        mutating func evict(limits: Limits) {
            guard entries.count > limits.entries || estimatedBytes > limits.bytes else { return }
            let targetEntries = MemoryTokenizationCache.lowWaterMark(of: limits.entries)
            let targetBytes = MemoryTokenizationCache.lowWaterMark(of: limits.bytes)
            let byRecency = entries
                .map { (key: $0.key, lastUse: $0.value.lastUse) }
                .sorted { $0.lastUse < $1.lastUse }
            for candidate in byRecency {
                guard entries.count > targetEntries || estimatedBytes > targetBytes else { break }
                if let removed = entries.removeValue(forKey: candidate.key) {
                    estimatedBytes -= removed.estimatedBytes
                    statistics.evictions += 1
                }
            }
        }
    }
}
