//
//  VoiceModeController.swift
//  ZenCODE
//
//  The platform-neutral contract of voice mode. macOS runs local
//  dictation with Apple speech frameworks; Linux runs the downloaded
//  sherpa-onnx programs. Both turn utterances into ordinary prompts and read
//  final answers aloud; audio is never persisted.
//

import Foundation

/// What a voice controller recognized and sends.
public enum VoiceModeUtterance: Sendable, Equatable {
    /// The final words of dictation `id`. The channel sends them after the
    /// typed draft, as one prompt, unless an edit already turned the
    /// dictation into ordinary draft text. The text may be empty when nothing
    /// was recognized.
    case dictation(id: UInt64, text: String)
    /// A bare yes or no the live-chat dialogue awaits, sent alone: the typed
    /// draft stays as it is.
    case answer(String)

    /// Whether `speech` is a bare yes or no while the live-chat dialogue
    /// awaits one.
    static func isAwaitedAnswer(_ speech: String, awaitingShortAnswer: Bool) -> Bool {
        awaitingShortAnswer && VoiceChatPhrases.affirmation(in: speech) != nil
    }
}

/// Where a voice controller reports what happens. Only ``VoiceModeSession``
/// builds them, and hands them to the controller it creates; a test
/// controller calls them to pretend it heard or read something.
public struct VoiceModeCallbacks: Sendable {
    /// A notice of the controller, e.g. that it listens; ends with a newline.
    public let systemMessage: @Sendable (String) async -> Void
    /// A failure of the controller; ends with a newline.
    public let failureMessage: @Sendable (String) async -> Void
    public let utteranceRecognized: @Sendable (VoiceModeUtterance) async -> Void
    /// The speech recognized but not sent yet for dictation `id`, shown live
    /// at the end of the prompt draft; an empty text removes the preview.
    public let dictationChanged: @Sendable (UInt64, String) async -> Void
    /// The controller started (`true`) or stopped (`false`) reading an
    /// answer aloud, so `Esc` can stop the reading.
    public let speakingChanged: @Sendable (Bool) async -> Void
    /// The controller hears the microphone (`true`) or does not although
    /// voice mode is on and not paused (`false`): while it starts and, on
    /// Linux, while the speech recognizer loads again after a reading. A
    /// controller that never reports it is taken to listen from the moment
    /// ``VoiceModeController/start()`` returns.
    public let listeningChanged: @Sendable (Bool) async -> Void

    init(
        systemMessage: @escaping @Sendable (String) async -> Void,
        failureMessage: @escaping @Sendable (String) async -> Void,
        utteranceRecognized: @escaping @Sendable (VoiceModeUtterance) async -> Void,
        dictationChanged: @escaping @Sendable (UInt64, String) async -> Void,
        speakingChanged: @escaping @Sendable (Bool) async -> Void,
        listeningChanged: @escaping @Sendable (Bool) async -> Void = { _ in }
    ) {
        self.systemMessage = systemMessage
        self.failureMessage = failureMessage
        self.utteranceRecognized = utteranceRecognized
        self.dictationChanged = dictationChanged
        self.speakingChanged = speakingChanged
        self.listeningChanged = listeningChanged
    }
}

/// How a text handed to ``VoiceModeController/speak(_:rendering:)`` is
/// turned into speech.
public enum VoiceModeSpeechRendering: Sendable, Equatable {
    /// An assistant answer: Markdown becomes plain text and the whole answer
    /// is read, however long.
    case answer
    /// Already-spoken text, read whole and unchanged: the announcements and
    /// questions of the live chat.
    case plainText
}

/// One platform's voice mode: dictation into ordinary prompts and spoken
/// answers. ``VoiceModeSession`` drives it; a host app implements it only
/// to give the session a test controller (see
/// ``VoiceModeSession/init(makeController:)``), which records and plays
/// nothing.
public protocol VoiceModeController: Actor {
    /// `false` once the controller failed or was stopped; `/voice on` then
    /// starts a new one.
    var isActive: Bool { get }
    /// A paused voice mode neither listens nor reads answers aloud.
    var isPaused: Bool { get }
    /// `true` while something is being read aloud.
    var isSpeaking: Bool { get }
    /// The language answers are read in, e.g. `it`. Fixed for the
    /// controller's lifetime, so it is readable without an actor hop.
    nonisolated var languageCode: String { get }

    /// Starts listening. It may wait on the system permission prompts or on
    /// loading the speech models; the session never awaits it on the
    /// channel's path.
    func start() async
    func stop() async
    /// Reads `text` aloud, replacing anything still being read. Returns
    /// `false` when nothing was started: voice mode not listening or paused,
    /// no synthesizer, or nothing left to say.
    @discardableResult
    func speak(_ text: String, rendering: VoiceModeSpeechRendering) async -> Bool
    /// Stops the answer being read, e.g. after `Esc`.
    func interruptPlayback() async
    /// Returns `false` when already in the requested state.
    @discardableResult
    func setPaused(_ paused: Bool) async -> Bool
    /// Whether the live-chat dialogue awaits a yes or no. A bare answer is
    /// then sent alone, without the draft.
    func setAwaitingShortAnswer(_ awaiting: Bool) async
    /// An edit turned dictation `id` into ordinary draft text: forget the
    /// speech collected for it and start a new dictation, without reporting
    /// a preview (the channel already ended it). Nothing happens when the
    /// controller has moved past `id`.
    ///
    /// Dictation ids start at 1 and advance after every dictation sent and
    /// every discard, so the channel can ignore stale previews and sends.
    func discardDictation(through id: UInt64) async
}

/// A controller that opens its microphone only during a keyboard hold.
protocol WalkieTalkieController: VoiceModeController {
    nonisolated var usesWalkieTalkie: Bool { get }
    func setTalkKey(_ pressed: Bool) async
    func cancelTalkKey() async
}

/// The voice mode options chosen in `zen --setup` > Voice mode, resolved against
/// the built-in defaults; shared by both platforms.
package struct VoiceModeOptions: Sendable, Equatable {
    static let defaultUtteranceSilence = VoiceDictationSegmenter.defaultSilence
    /// How an utterance is sent.
    package enum SendMode: Sendable, Equatable {
        /// After `utteranceSilence`.
        case pause
        case walkieTalkie
    }

    /// Silence that ends an utterance in `.pause` mode.
    let utteranceSilence: Duration
    let sendMode: SendMode

    package init(
        utteranceSilence: Duration = Self.defaultUtteranceSilence,
        sendMode: SendMode = .pause
    ) {
        self.utteranceSilence = utteranceSilence
        self.sendMode = sendMode
    }

    /// The legacy keyword mode migrates to explicit holds, never a hot mic.
    package init(voice: AgentVoiceSettingsManifest?) {
        self.init(
            utteranceSilence: voice?.utteranceSilenceSeconds.map { .seconds($0) }
                ?? Self.defaultUtteranceSilence,
            sendMode: voice?.sendMode == .walkieTalkie ? .walkieTalkie : .pause
        )
    }

    /// Whole seconds of silence, as the sherpa-onnx recognizer takes them.
    package var utteranceSilenceSeconds: Int {
        Int(utteranceSilence.components.seconds)
    }

}

/// What a controller factory of ``VoiceModeSession`` returns.
public enum VoiceModeControllerCreation: Sendable {
    /// The controller to run; the session starts it.
    case ready(any VoiceModeController)
    /// Voice mode cannot run here; the message, which ends with a newline,
    /// explains why.
    case unavailable(String)
}

enum VoiceModePlatform {
    static let unsupportedMessage = "ZenCODE: voice mode requires macOS or Linux.\n"

    /// Builds the controller for this platform. On Linux it requires the
    /// files downloaded from `zen --setup` > Voice mode. `readingVoiceIdentifier`
    /// is the macOS reading voice chosen there; Linux reads with its installed
    /// Piper voice and ignores it. `options` are the voice mode options chosen
    /// there on either platform.
    static func makeController(
        languageCode: String,
        readingVoiceIdentifier: String? = nil,
        options: VoiceModeOptions = VoiceModeOptions(),
        callbacks: VoiceModeCallbacks
    ) -> VoiceModeControllerCreation {
        #if os(macOS)
        guard DictationVoiceModeController.isSupported else {
            return .unavailable(unsupportedMessage)
        }
        return .ready(DictationVoiceModeController(
            languageCode: languageCode,
            locale: AgentVoiceTranscriptionService.locale(for: languageCode),
            readingVoiceIdentifier: readingVoiceIdentifier,
            options: options,
            callbacks: callbacks
        ))
        #elseif os(Linux)
        switch SherpaOnnxVoiceInstallation.standard().runtimePaths() {
        case let .success(paths):
            return .ready(SherpaVoiceModeController(paths: paths, options: options, callbacks: callbacks))
        case let .failure(error):
            return .unavailable("ZenCODE: \(error.localizedDescription)\n")
        }
        #else
        return .unavailable(unsupportedMessage)
        #endif
    }
}
