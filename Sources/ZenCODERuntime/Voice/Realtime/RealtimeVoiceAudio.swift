//
//  RealtimeVoiceAudio.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation

/// What a live voice audio device reports besides the captured audio.
package enum RealtimeVoiceAudioEvent: Sendable, Equatable {
    /// The queued playback finished, after `endPlaybackTurn()` or
    /// `interruptPlayback()`: the reading is over and the microphone can be
    /// heard again.
    case playbackDrained
    /// The device failed and stopped working. The text is ready to show and
    /// ends with a newline.
    case failed(String)
}

/// Microphone capture and speaker playback of live voice: mono 24 kHz PCM16
/// little-endian in both directions.
///
/// The callbacks given to `start` run on the device's own threads and must
/// not block. The methods other than `start` and `stop` can be called from
/// any thread.
package protocol RealtimeVoiceAudio: AnyObject, Sendable {
    /// Starts capture and playback. `onCapture` receives the captured audio in
    /// blocks of `RealtimeVoicePCM.blockSampleCount` samples, only while
    /// capture is enabled. Returns whether echo cancellation is active.
    func start(
        onCapture: @escaping @Sendable (Data) -> Void,
        onEvent: @escaping @Sendable (RealtimeVoiceAudioEvent) -> Void
    ) async throws -> Bool

    /// Enables or disables the delivery of captured audio. The capture itself
    /// keeps running: its samples are dropped while disabled.
    func setCaptureEnabled(_ enabled: Bool)

    /// Queues PCM16 audio for playback, after what is already queued.
    func enqueuePlayback(_ pcm16: Data)

    /// No more audio follows in this turn: reports `.playbackDrained` once the
    /// queue is empty.
    func endPlaybackTurn()

    /// Drops the queued playback and reports `.playbackDrained`.
    func interruptPlayback()

    /// Stops capture and playback. No event is reported afterwards.
    func stop() async

    /// A short description of the audio in use, shown in the voice status,
    /// e.g. "macOS audio, echo cancellation".
    var description: String { get }
}
