//
//  RealtimePlaybackTracker.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

/// Decides when the playback of live voice is drained.
///
/// Playback is handed over in chunks. Every chunk queued returns the
/// generation to give back when it was played, so the completions of chunks
/// dropped by an interruption are ignored. Each of the other calls returns
/// whether `RealtimeVoiceAudioEvent.playbackDrained` has to be reported: that
/// happens once per turn, when the turn ended or was interrupted and no chunk
/// is left to play.
package struct RealtimePlaybackTracker: Sendable, Equatable {
    /// Advances at every interruption.
    package private(set) var generation: UInt64 = 0
    /// Chunks queued in the current generation and not yet played.
    package private(set) var queuedChunks = 0
    /// The turn ended while chunks were still playing.
    private var isTurnEnding = false

    package init() {}

    /// Whether some chunk is queued and not yet played.
    package var hasPendingPlayback: Bool {
        queuedChunks > 0
    }

    /// Records a chunk handed to playback and returns its generation. A chunk
    /// queued while the previous turn is still ending starts a new turn,
    /// which reports its own end.
    package mutating func chunkQueued() -> UInt64 {
        isTurnEnding = false
        queuedChunks += 1
        return generation
    }

    /// Records that a chunk of `generation` was played. Returns `true` when it
    /// was the last one of an ended turn. Completions of an earlier
    /// generation, dropped by an interruption, are ignored.
    package mutating func chunkPlayed(generation: UInt64) -> Bool {
        guard generation == self.generation, queuedChunks > 0 else {
            return false
        }
        queuedChunks -= 1
        guard queuedChunks == 0, isTurnEnding else {
            return false
        }
        isTurnEnding = false
        return true
    }

    /// Records that no more chunks follow in this turn. Returns `true` when
    /// nothing is left to play, so playback is drained at once.
    package mutating func turnEnded() -> Bool {
        guard queuedChunks > 0 else {
            return true
        }
        isTurnEnding = true
        return false
    }

    /// Drops the queued chunks and starts a new generation. The queue is empty
    /// at once, so this always returns `true`; the late completions of the
    /// dropped chunks report nothing.
    package mutating func interrupted() -> Bool {
        generation &+= 1
        queuedChunks = 0
        isTurnEnding = false
        return true
    }
}
