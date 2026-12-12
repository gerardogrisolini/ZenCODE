//
//  RealtimePlaybackPosition.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

/// Estimates how much of the live voice audio was heard, so that an answer
/// cut short can be truncated where the user stopped hearing it.
///
/// Positions are byte offsets in the audio delivered on the link, counted from
/// its first `.audio` event, whether a chunk was played or dropped. A queued
/// chunk is taken to play in real time, from when it is queued or from the end
/// of the chunks queued before it. The device latency is not counted, so the
/// estimate is a little ahead of what was heard.
package struct RealtimePlaybackPosition: Sendable, Equatable {
    /// PCM16 mono bytes per second of the played audio.
    package let bytesPerSecond: Int
    /// The bytes of audio received, played or dropped.
    package private(set) var receivedBytes = 0
    /// The position after the last chunk queued for playback.
    private var queuedThrough = 0
    /// When the queued playback ends, if it was not dropped.
    private var playbackEnd: ContinuousClock.Instant?

    package init(sampleRate: Int = RealtimeVoicePCM.sampleRate) {
        bytesPerSecond = max(1, sampleRate) * 2
    }

    /// Records a chunk of `byteCount` bytes received at `now`; `queued` when
    /// it was handed to playback rather than dropped.
    package mutating func received(_ byteCount: Int, queued: Bool, at now: ContinuousClock.Instant) {
        receivedBytes += byteCount
        guard queued else {
            return
        }
        queuedThrough = receivedBytes
        let start = max(now, playbackEnd ?? now)
        playbackEnd = start + .nanoseconds(Int64(byteCount) * 1_000_000_000 / Int64(bytesPerSecond))
    }

    /// The position of the playback at `now`, on a whole sample: the audio
    /// before it was heard or dropped, none after it was heard. What is still
    /// queued counts as not heard.
    package func heardThrough(at now: ContinuousClock.Instant) -> Int {
        guard let playbackEnd, playbackEnd > now else {
            return queuedThrough - queuedThrough % 2
        }
        let (seconds, attoseconds) = (playbackEnd - now).components
        let nanoseconds = seconds * 1_000_000_000 + attoseconds / 1_000_000_000
        // Rounded up, so that the cut never keeps audio that was not heard.
        let unheard = (nanoseconds * Int64(bytesPerSecond) + 999_999_999) / 1_000_000_000
        let heard = max(0, queuedThrough - Int(unheard))
        return heard - heard % 2
    }

    /// The queued playback was dropped at `now`: what was not heard by then
    /// never will be.
    package mutating func interrupted(at now: ContinuousClock.Instant) {
        queuedThrough = heardThrough(at: now)
        playbackEnd = nil
    }
}
