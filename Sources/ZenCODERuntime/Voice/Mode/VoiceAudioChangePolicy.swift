//
//  VoiceAudioChangePolicy.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  How live voice reacts to audio device changes: the settling of a burst of
//  change notifications and the restart policy of the voice device.
//

import Foundation

/// Groups a burst of change notifications, e.g. the audio configuration
/// changes posted while headphones connect: each change waits a short
/// settling time, and only the last one of the burst then proceeds.
struct VoiceChangeSettler: Sendable, Equatable {
    /// How long a change waits before it proceeds, so the later changes of
    /// the same burst replace it.
    static let settling = Duration.milliseconds(300)

    private var latest: UInt64 = 0

    /// Records a change and returns its token.
    mutating func begin() -> UInt64 {
        latest &+= 1
        return latest
    }

    /// Whether no change was recorded after the one with `token`.
    func isLatest(_ token: UInt64) -> Bool {
        token == latest
    }
}

/// Decides what follows a restart of the voice device after an audio device
/// change: the engine may stop again right away, e.g. when it never stays
/// running on the new hardware, and restarting must not go on forever.
struct VoiceAudioRestartPolicy: Sendable, Equatable {
    enum Decision: Sendable, Equatable {
        /// The engine runs: listen again and tell the user.
        case announce
        /// The engine stopped again: show nothing, another restart follows.
        case retry
        /// The engine keeps stopping: give up.
        case fail
    }

    /// The restarts in a row after which the engine was stopped again.
    static let maximumConsecutiveAudioRestarts = 3

    private(set) var consecutiveAudioRestarts = 0

    /// Records a restart of the device and returns what follows it.
    /// `isEngineRunning` is whether the engine runs right after the restart.
    mutating func restarted(isEngineRunning: Bool) -> Decision {
        guard !isEngineRunning else {
            consecutiveAudioRestarts = 0
            return .announce
        }
        consecutiveAudioRestarts += 1
        return consecutiveAudioRestarts >= Self.maximumConsecutiveAudioRestarts ? .fail : .retry
    }

    mutating func reset() {
        consecutiveAudioRestarts = 0
    }
}
