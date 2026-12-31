//
//  DirectExecJobTranscript.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Lock-protected, bounded transcript of the interleaved output of one
//  background job.
//

import Foundation
import Synchronization

#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#endif

/// Accumulates interleaved stdout/stderr output for one background job.
/// Appended from pipe readability handlers (dispatch queues) and read from
/// the runtime actor, so access is lock-protected. Retains a bounded tail of
/// the transcript; earlier bytes are dropped but remain accounted for so poll
/// offsets stay stable.
final class DirectExecJobTranscript: Sendable {
    struct Snapshot: Sendable {
        let text: String
        let nextOffset: Int
        let outputWasDropped: Bool
    }

    private struct State: Sendable {
        var data = Data()
        var droppedBytes = 0
    }

    /// A run of the output, with the secrets hidden.
    struct Slice: Sendable {
        /// Where it starts in the job's full output: after the requested offset
        /// when the bytes there are not shown any more.
        let offset: Int
        let data: Data
        /// Where the output that follows it starts. A hidden secret makes `data`
        /// shorter or longer than the run it stands for.
        let nextOffset: Int
    }

    private let state = Mutex(State())
    private let maxRetainedBytes: Int
    /// Told, on the queue of the pipe, that there is new output.
    private let onAppend: (@Sendable () -> Void)?

    init(maxRetainedBytes: Int, onAppend: (@Sendable () -> Void)? = nil) {
        self.maxRetainedBytes = max(maxRetainedBytes, 1)
        self.onAppend = onAppend
    }

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else {
            return
        }
        state.withLock { state in
            state.data.append(chunk)
            if state.data.count > maxRetainedBytes {
                let overflow = state.data.count - maxRetainedBytes
                state.data = Data(state.data.dropFirst(overflow))
                state.droppedBytes += overflow
            }
        }
        onAppend?()
    }

    /// The first bytes at or after `offset`, from at most `maximumBytes` of the
    /// raw output, or a few more so that a secret is not split.
    func bytes(
        from offset: Int,
        maximumBytes: Int,
        hiding secrets: ToolOutputSecretMatcher,
        isComplete: Bool
    ) -> Slice {
        slice(hiding: secrets, isComplete: isComplete) { shown in
            let start = min(max(offset, shown.lowerBound), shown.upperBound)
            return start..<min(start + maximumBytes, shown.upperBound)
        }
    }

    /// The last `maximumBytes` bytes of the raw output.
    func tail(maximumBytes: Int, hiding secrets: ToolOutputSecretMatcher, isComplete: Bool) -> Slice {
        slice(hiding: secrets, isComplete: isComplete) { shown in
            max(shown.upperBound - maximumBytes, shown.lowerBound)..<shown.upperBound
        }
    }

    /// Returns the transcript text at or after `offset` (a byte offset into
    /// the job's full output), the next offset to poll from, and whether any
    /// requested bytes were already dropped from the retained tail.
    func read(from offset: Int, hiding secrets: ToolOutputSecretMatcher, isComplete: Bool) -> Snapshot {
        var outputWasDropped = false
        let slice = slice(hiding: secrets, isComplete: isComplete) { shown in
            outputWasDropped = max(offset, 0) < shown.lowerBound
            return min(max(offset, shown.lowerBound), shown.upperBound)..<shown.upperBound
        }
        return Snapshot(
            text: String(decoding: slice.data, as: UTF8.self),
            nextOffset: slice.nextOffset,
            outputWasDropped: outputWasDropped
        )
    }

    /// The run `choose` picks from the output that can be shown.
    ///
    /// A secret may be only partly in the run, or partly written yet, or its
    /// beginning may be dropped: none of its parts is shown.
    ///
    /// - The bytes around the run are searched too.
    /// - After a drop, the first bytes that are left could be the end of a secret
    ///   nothing recognizes any more: as many as the longest one has are dropped
    ///   too.
    /// - While the job runs (`isComplete` is `false`), what could be the beginning
    ///   of a secret at the end of the output is left for the next reader, as if
    ///   it had not arrived.
    private func slice(
        hiding secrets: ToolOutputSecretMatcher,
        isComplete: Bool,
        choose: (_ shown: Range<Int>) -> Range<Int>
    ) -> Slice {
        let margin = secrets.longestPatternByteCount
        let (searched, searchStart, run, reachesEnd) = state.withLock { state in
            let end = state.droppedBytes + state.data.count
            let hidden = state.droppedBytes == 0 ? 0 : max(margin - 1, 0)
            let run = choose(min(state.droppedBytes + hidden, end)..<end)
            let searchStart = max(run.lowerBound - margin, state.droppedBytes)
            let searchEnd = min(run.upperBound + margin, end)
            let searched = state.data
                .dropFirst(searchStart - state.droppedBytes)
                .prefix(searchEnd - searchStart)
            return (Data(searched), searchStart, run, searchEnd == end)
        }
        let excerpt = secrets.excerpt(
            of: searched,
            in: (run.lowerBound - searchStart)..<(run.upperBound - searchStart),
            isComplete: isComplete || !reachesEnd
        )
        return Slice(offset: run.lowerBound, data: excerpt.data, nextOffset: searchStart + excerpt.end)
    }
}
