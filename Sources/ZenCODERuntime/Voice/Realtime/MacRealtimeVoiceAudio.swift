//
//  MacRealtimeVoiceAudio.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

#if canImport(AVFoundation)
import Foundation
import Synchronization

/// Why live voice audio cannot start on macOS.
package enum MacRealtimeVoiceAudioError: LocalizedError, Equatable {
    case microphoneAccessDenied

    package var errorDescription: String? {
        switch self {
        case .microphoneAccessDenied:
            return "Microphone access is not granted for live voice. Allow your terminal app under System Settings > Privacy & Security > Microphone, then run /voice on."
        }
    }
}

/// Live voice audio on macOS, on top of `VoiceAudioDevice`: one audio engine
/// with system voice processing, so the echo of the playback is cancelled
/// from the microphone when the system allows it.
///
/// Captured samples reach `onCapture` as PCM16 blocks of 100 ms; playback
/// takes PCM16 and reports when it is drained. When the audio hardware
/// changes and the engine stops itself, the device starts again once the
/// changes settle (see `VoiceChangeSettler`), up to a limit; the
/// playback queue is dropped then. Audio never touches the disk.
package final class MacRealtimeVoiceAudio: RealtimeVoiceAudio {
    static let audioRestartFailedMessage = "ZenCODE: live voice audio could not restart after the audio device changed: the audio engine keeps stopping. Run /voice on to retry.\n"

    private struct State: Sendable {
        var onCapture: (@Sendable (Data) -> Void)?
        var onEvent: (@Sendable (RealtimeVoiceAudioEvent) -> Void)?
        /// The device was started and not stopped since.
        var isRunning = false
        /// Advances at every `stop()`, so a `start` that awaited the
        /// microphone permission in the meantime knows it was stopped.
        var lifecycle: UInt64 = 0
        var isCaptureEnabled = true
        /// Whether the device last started with echo cancellation.
        var hasEchoCancellation = false
        var accumulator = RealtimeVoicePCM.BlockAccumulator()
        /// A chunk can end in the middle of a sample: its odd byte waits for
        /// the next chunk of the turn.
        var playbackDecoder = RealtimeVoicePCM.PlaybackDecoder()
        var tracker = RealtimePlaybackTracker()
        /// Groups the audio configuration changes of one device change.
        var audioChanges = VoiceChangeSettler()
        /// Limits the restarts in a row after which the engine stopped again.
        var audioRestarts = VoiceAudioRestartPolicy()
    }

    private let device = VoiceAudioDevice()
    private let state = Mutex(State())
    /// Serializes starting, restarting and stopping the device. Never held
    /// while an event is reported, and never taken by the device callbacks.
    private let deviceLock = NSLock()

    package init() {}

    package var description: String {
        state.withLock { $0.hasEchoCancellation }
            ? "macOS audio, echo cancellation"
            : "macOS audio"
    }

    package func start(
        onCapture: @escaping @Sendable (Data) -> Void,
        onEvent: @escaping @Sendable (RealtimeVoiceAudioEvent) -> Void
    ) async throws -> Bool {
        let lifecycle = state.withLock { $0.lifecycle }
        guard await VoiceAudioDevice.requestMicrophoneAccess() else {
            throw MacRealtimeVoiceAudioError.microphoneAccessDenied
        }
        return try startDevice(lifecycle: lifecycle, onCapture: onCapture, onEvent: onEvent)
    }

    package func setCaptureEnabled(_ enabled: Bool) {
        state.withLock { state in
            guard state.isCaptureEnabled != enabled else {
                return
            }
            state.isCaptureEnabled = enabled
            // A remainder of before the change must not join later samples.
            state.accumulator.reset()
        }
        device.setCaptureEnabled(enabled)
    }

    package func enqueuePlayback(_ pcm16: Data) {
        let samples = state.withLock { $0.playbackDecoder.samples(from: pcm16) }
        guard !samples.isEmpty else {
            return
        }
        let generation = state.withLock { $0.tracker.chunkQueued() }
        let isScheduled = device.enqueuePlayback(samples) { [weak self] in
            self?.chunkPlayed(generation: generation)
        }
        if !isScheduled {
            // The device is not running: no completion will come.
            chunkPlayed(generation: generation)
        }
    }

    package func endPlaybackTurn() {
        let handler = state.withLock { state in
            // Half a sample left at the end of the turn is not played.
            state.playbackDecoder.reset()
            return state.tracker.turnEnded() ? state.onEvent : nil
        }
        handler?(.playbackDrained)
    }

    package func interruptPlayback() {
        let handler = state.withLock { state in
            state.playbackDecoder.reset()
            return state.tracker.interrupted() ? state.onEvent : nil
        }
        device.interruptPlayback()
        handler?(.playbackDrained)
    }

    package func stop() async {
        deviceLock.withLock {
            state.withLock { state in
                state.lifecycle &+= 1
                state.isRunning = false
                state.onCapture = nil
                state.onEvent = nil
                state.isCaptureEnabled = true
                state.accumulator.reset()
                state.playbackDecoder.reset()
                _ = state.tracker.interrupted()
                // A change waiting to settle finds nothing to restart.
                _ = state.audioChanges.begin()
            }
            device.stop()
        }
    }

    // MARK: - Device

    private func startDevice(
        lifecycle: UInt64,
        onCapture: @escaping @Sendable (Data) -> Void,
        onEvent: @escaping @Sendable (RealtimeVoiceAudioEvent) -> Void
    ) throws -> Bool {
        try deviceLock.withLock {
            let begin = state.withLock { state -> Bool? in
                guard state.lifecycle == lifecycle else {
                    return nil
                }
                guard !state.isRunning else {
                    return false
                }
                state.onCapture = onCapture
                state.onEvent = onEvent
                state.isCaptureEnabled = true
                state.accumulator.reset()
                state.playbackDecoder.reset()
                _ = state.tracker.interrupted()
                state.audioRestarts.reset()
                return true
            }
            guard let begin else {
                // `stop()` ran while the microphone permission was awaited.
                throw CancellationError()
            }
            guard begin else {
                return state.withLock { $0.hasEchoCancellation }
            }
            do {
                let isEchoCancelling = try startAudioDevice()
                state.withLock { state in
                    state.isRunning = true
                    state.hasEchoCancellation = isEchoCancelling
                }
                return isEchoCancelling
            } catch {
                state.withLock { state in
                    state.onCapture = nil
                    state.onEvent = nil
                }
                throw error
            }
        }
    }

    /// Starts the device with the callbacks of this object. Called with
    /// `deviceLock` held.
    private func startAudioDevice() throws -> Bool {
        try device.start(
            onSamples: { [weak self] samples in
                self?.captured(samples)
            },
            onConfigurationChange: { [weak self] in
                self?.audioConfigurationChanged()
            }
        )
    }

    /// Converts the captured samples to PCM16 blocks and delivers them while
    /// capture is enabled.
    private func captured(_ samples: [Float]) {
        let (blocks, handler) = state.withLock { state in
            guard state.isCaptureEnabled, let handler = state.onCapture else {
                return ([Data](), nil as (@Sendable (Data) -> Void)?)
            }
            return (state.accumulator.append(samples), handler)
        }
        guard let handler else {
            return
        }
        for block in blocks {
            handler(block)
        }
    }

    private func chunkPlayed(generation: UInt64) {
        let handler = state.withLock { state in
            state.tracker.chunkPlayed(generation: generation) ? state.onEvent : nil
        }
        handler?(.playbackDrained)
    }

    /// The audio hardware changed, e.g. headphones were connected, and the
    /// engine may have stopped itself. A device change posts a burst of
    /// notifications: once it settles, only the last one proceeds.
    private func audioConfigurationChanged() {
        let change = state.withLock { $0.audioChanges.begin() }
        Task(name: "ZenCODE.realtime-audio-change") { [weak self] in
            try? await Task.sleep(for: VoiceChangeSettler.settling)
            self?.restartDevice(after: change)
        }
    }

    /// Starts the device again if the engine really stopped and `change` is
    /// still the last change. The restart drops the scheduled playback, so a
    /// reading in progress is reported as drained. When the engine stops again
    /// right away, the device reports it and another restart follows, up to a
    /// limit.
    private func restartDevice(after change: UInt64) {
        let events = deviceLock.withLock { () -> [RealtimeVoiceAudioEvent] in
            let isPending = state.withLock { state in
                state.isRunning && state.audioChanges.isLatest(change)
            }
            guard isPending, device.hasStoppedItself else {
                return []
            }
            var events: [RealtimeVoiceAudioEvent] = []
            let hadPlayback = state.withLock { state in
                let hadPlayback = state.tracker.hasPendingPlayback
                _ = state.tracker.interrupted()
                return hadPlayback
            }
            device.interruptPlayback()
            if hadPlayback {
                events.append(.playbackDrained)
            }
            device.stop()
            do {
                let isEchoCancelling = try startAudioDevice()
                let isEngineRunning = !device.hasStoppedItself
                let (decision, isCaptureEnabled) = state.withLock { state in
                    state.hasEchoCancellation = isEchoCancelling
                    return (
                        state.audioRestarts.restarted(isEngineRunning: isEngineRunning),
                        state.isCaptureEnabled
                    )
                }
                // The restarted device captures again from the start.
                device.setCaptureEnabled(isCaptureEnabled)
                if decision == .fail {
                    device.stop()
                    state.withLock { $0.isRunning = false }
                    events.append(.failed(Self.audioRestartFailedMessage))
                }
            } catch {
                state.withLock { $0.isRunning = false }
                events.append(.failed("ZenCODE: live voice audio could not restart after the audio device changed: \(error.localizedDescription) Run /voice on to retry.\n"))
            }
            return events
        }
        guard !events.isEmpty, let handler = state.withLock({ $0.onEvent }) else {
            return
        }
        for event in events {
            handler(event)
        }
    }
}
#endif
