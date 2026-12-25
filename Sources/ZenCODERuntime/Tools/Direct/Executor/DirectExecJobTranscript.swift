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

    /// A run of the raw output, at most as long as the reader asked for.
    struct Slice: Sendable {
        /// Where `data` starts in the job's full output: after the requested
        /// offset when the bytes there were already dropped.
        let offset: Int
        let data: Data

        var nextOffset: Int { offset + data.count }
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

    /// The first `maximumBytes` bytes at or after `offset`.
    func bytes(from offset: Int, maximumBytes: Int) -> Slice {
        state.withLock { state in
            let start = min(max(offset, state.droppedBytes), state.droppedBytes + state.data.count)
            let data = state.data.dropFirst(start - state.droppedBytes).prefix(maximumBytes)
            return Slice(offset: start, data: Data(data))
        }
    }

    /// The last `maximumBytes` bytes of the output.
    func tail(maximumBytes: Int) -> Slice {
        state.withLock { state in
            let data = state.data.suffix(maximumBytes)
            return Slice(offset: state.droppedBytes + state.data.count - data.count, data: Data(data))
        }
    }

    /// Returns the transcript text at or after `offset` (a byte offset into
    /// the job's full output), the next offset to poll from, and whether any
    /// requested bytes were already dropped from the retained tail.
    func read(from offset: Int) -> Snapshot {
        state.withLock { state in
            let total = state.droppedBytes + state.data.count
            let clamped = min(max(offset, 0), total)
            let outputWasDropped = clamped < state.droppedBytes
            let localStart = max(clamped - state.droppedBytes, 0)
            let chunk = Data(state.data.dropFirst(localStart))
            return Snapshot(
                text: String(decoding: chunk, as: UTF8.self),
                nextOffset: total,
                outputWasDropped: outputWasDropped
            )
        }
    }
}
