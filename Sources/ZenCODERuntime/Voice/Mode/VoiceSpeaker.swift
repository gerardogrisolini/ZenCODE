//
//  VoiceSpeaker.swift
//  ZenCODE
//
//  Speaks assistant answers with the system synthesizer through the voice
//  device, converting its buffers to the device samples, with the stub that
//  stays silent on platforms without Speech.
//

#if canImport(AVFoundation)
import AVFoundation
#endif

#if canImport(Speech) && canImport(AVFoundation)
import Synchronization

/// Speaks assistant answers with the system synthesizer. Speech is rendered to
/// buffers and played through the voice device, whose echo cancellation hears
/// it as its own output and keeps it out of the microphone signal; voice mode
/// drops that signal while an answer is read.
///
/// A synthesizer writes one utterance at a time. `stopSpeaking(at:)` does not
/// stop `write(_:toBufferCallback:)`, which `isSpeaking` never reports, and a
/// write started while another one is still being synthesized mixes the two
/// up: the new callback can receive the earlier text's audio while the new
/// text is never synthesized. A reading stopped or replaced before its
/// synthesis ended therefore leaves its synthesizer behind, and releasing it
/// stops the synthesis; the next reading writes on a new one. An idle
/// synthesizer is reused, since a new one delivers its first buffer later.
@MainActor
final class VoiceSpeaker {
    nonisolated let state = VoiceSpeechState()
    private let device: VoiceAudioDevice
    private let voice: AVSpeechSynthesisVoice?
    private var synthesizer: AVSpeechSynthesizer
    /// The delegate of `synthesizer`: whether it is still writing.
    private var synthesis: VoiceSynthesisMonitor

    init(localeIdentifier: String, readingVoiceIdentifier: String?, device: VoiceAudioDevice) {
        self.device = device
        voice = Self.preferredVoice(
            localeIdentifier: localeIdentifier,
            readingVoiceIdentifier: readingVoiceIdentifier
        )
        (synthesizer, synthesis) = Self.makeSynthesizer()
    }

    func speak(_ text: String) {
        stop()
        let generation = state.begin(text: text)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        synthesis.writingStarted()
        synthesizer.write(
            utterance,
            toBufferCallback: Self.bufferCallback(generation: generation, state: state, device: device)
        )
    }

    func stop() {
        if synthesis.isWriting {
            // Releasing the synthesizer is what stops its synthesis.
            (synthesizer, synthesis) = Self.makeSynthesizer()
        }
        state.cancel()
    }

    private static func makeSynthesizer() -> (AVSpeechSynthesizer, VoiceSynthesisMonitor) {
        let synthesizer = AVSpeechSynthesizer()
        let monitor = VoiceSynthesisMonitor()
        // The synthesizer holds its delegate weakly: `VoiceSpeaker` keeps it.
        synthesizer.delegate = monitor
        return (synthesizer, monitor)
    }

    /// Built outside the main actor: the synthesizer calls it on its own queue.
    private nonisolated static func bufferCallback(
        generation: UInt64,
        state: VoiceSpeechState,
        device: VoiceAudioDevice
    ) -> @Sendable (AVAudioBuffer) -> Void {
        let converter = VoiceSampleConverter()
        return { buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else {
                state.synthesisFinished(generation: generation)
                return
            }
            let samples = converter.convert(pcm)
            guard !samples.isEmpty, state.bufferScheduled(generation: generation) else {
                return
            }
            let scheduled = device.enqueuePlayback(samples) {
                state.bufferPlayed(generation: generation)
            }
            if !scheduled {
                state.bufferPlayed(generation: generation)
            }
        }
    }

    /// The voice saved in `zen --setup` > Voice mode when it is installed and reads
    /// the locale's language; otherwise the best installed non-novelty voice
    /// for the locale, preferring premium and enhanced voices.
    static func preferredVoice(
        localeIdentifier: String,
        readingVoiceIdentifier: String?
    ) -> AVSpeechSynthesisVoice? {
        let identifier = SystemSpeechVoiceCatalog.normalizedLocaleIdentifier(localeIdentifier)
        let choice = SystemSpeechVoiceCatalog.preferredVoice(
            savedIdentifier: readingVoiceIdentifier,
            localeIdentifier: identifier,
            installedVoices: SystemSpeechVoiceCatalog.installedVoices(),
            lookup: SystemSpeechVoiceCatalog.installedVoice(identifier:)
        )
        return choice.flatMap { AVSpeechSynthesisVoice(identifier: $0.identifier) }
            ?? AVSpeechSynthesisVoice(language: identifier)
    }
}

/// Tells whether one synthesizer is still writing its utterance. Only the
/// delegate reports the end of a write: the buffer callback also receives an
/// empty buffer between the chunks of a long text.
private final class VoiceSynthesisMonitor: NSObject, AVSpeechSynthesizerDelegate, Sendable {
    private let writing = Mutex(false)

    var isWriting: Bool {
        writing.withLock { $0 }
    }

    func writingStarted() {
        writing.withLock { $0 = true }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        writing.withLock { $0 = false }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        writing.withLock { $0 = false }
    }
}

/// Reuses one converter while consecutive buffers share a format.
private final class VoiceSampleConverter: @unchecked Sendable {
    private var converter: AVAudioConverter?
    private var sourceFormat: AVAudioFormat?

    func convert(_ buffer: AVAudioPCMBuffer) -> [Float] {
        if sourceFormat != buffer.format {
            sourceFormat = buffer.format
            converter = VoiceAudioDevice.makeConverter(from: buffer.format)
        }
        guard let converter else {
            return []
        }
        return VoiceAudioDevice.monoSamples(from: buffer, converter: converter)
    }
}
#else
@MainActor
final class VoiceSpeaker {
    nonisolated let state = VoiceSpeechState()

    init(localeIdentifier: String, readingVoiceIdentifier: String?, device: VoiceAudioDevice) {}

    func speak(_ text: String) {}

    func stop() {
        state.cancel()
    }
}
#endif
