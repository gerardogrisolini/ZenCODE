import CoreAudio

/// Tells from the level of the received audio whether the model is speaking: a
/// pause shorter than `silence` does not end its speech.
struct SpeechActivity {
    /// About -40 dB of the full scale, above the noise of an idle voice.
    static let threshold = 0.01
    static let silence: Duration = .milliseconds(600)

    private var isSpeaking = false
    private var lastSound: ContinuousClock.Instant?

    /// The new state, or `nil` when `level` does not change it.
    mutating func update(level: Double, at now: ContinuousClock.Instant) -> Bool? {
        if level >= Self.threshold {
            lastSound = now
        }
        let speaks = lastSound.map { now - $0 < Self.silence } ?? false
        guard speaks != isSpeaking else {
            return nil
        }
        isSpeaking = speaks
        return speaks
    }
}

/// How long a condition has held without a break.
struct Streak {
    private var start: ContinuousClock.Instant?

    mutating func length(while holds: Bool, at now: ContinuousClock.Instant) -> Duration {
        guard holds else {
            start = nil
            return .zero
        }
        let start = start ?? now
        self.start = start
        return now - start
    }
}

/// The devices macOS uses for an app that chooses none, as WebRTC does when the
/// call connects. It does not follow a later change.
struct DefaultAudioDevices: Equatable {
    let input: AudioDeviceID
    let output: AudioDeviceID

    static var current: DefaultAudioDevices {
        DefaultAudioDevices(
            input: device(kAudioHardwarePropertyDefaultInputDevice),
            output: device(kAudioHardwarePropertyDefaultOutputDevice)
        )
    }

    private static func device(_ selector: AudioObjectPropertySelector) -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return device
    }
}
