//
//  RealtimeVoiceModeController.swift
//  ZenCODE
//
//  Live voice mode: the microphone audio goes to the live provider of
//  ``RealtimeVoiceLink``, its audio is played as it arrives, and the tools it
//  asks for run in the session that owns the link. Nothing is persisted.
//

import Foundation

/// Voice mode on a live voice provider.
///
/// The provider hears the microphone and answers with audio, so the controller
/// neither recognizes nor synthesizes speech: it forwards the captured blocks
/// to the link and plays what the provider sends. The session presents the
/// conversation, and the platform selects the audio device in
/// ``creation(link:callbacks:)``.
package actor RealtimeVoiceModeController: VoiceModeController {
    enum Phase: Sendable, Equatable {
        case idle
        case starting
        case listening
        case failed
        case stopped
    }

    /// Shown when the provider connection does not become ready in time.
    static let readyTimeoutMessage = "Voice: live voice could not start: the provider connection did not become ready. Run /voice on to retry.\n"
    /// Shown when nobody speaks and nothing is read aloud for too long, as live
    /// voice pauses. Only the audio is suspended: the conversation, its tools and
    /// the agents it started go on.
    static let idleTimeoutMessage = "Voice: live voice paused after 5 minutes without speech. Running tools and agents are not interrupted. /voice resume resumes it.\n"
    static let sessionEndedMessage = "Voice: live voice stopped: the session ended.\n"
    static let unsupportedMessage = "ZenCODE: live voice is not available on this platform; this model still answers typed prompts.\n"

    let link: RealtimeVoiceLink
    let audio: any RealtimeVoiceAudio
    let callbacks: VoiceModeCallbacks
    package nonisolated let languageCode: String
    private let idleTimeout: Duration
    private let readyTimeout: Duration

    private(set) var phase: Phase = .idle
    package private(set) var isPaused = false
    package private(set) var isSpeaking = false
    /// Whether the microphone is reported as heard.
    private var isListeningReported = false
    /// Whether the audio device last started with echo cancellation.
    var hasEchoCancellation = true
    /// Capture was disabled for a reading and has to be enabled again.
    var isCaptureSuspended = false
    /// A turn of the provider started with audio and has to complete.
    var isTurnOpen = false
    /// `interruptPlayback` discarded the rest of the open turn.
    var isTurnDiscarded = false
    /// How much of the provider's audio was heard, for a cut playback.
    var playbackPosition = RealtimePlaybackPosition()

    private var isLinkReady = false
    private var readyWaiter: CheckedContinuation<Bool, Never>?
    private var readyTimeoutTask: Task<Void, Never>?
    var eventTask: Task<Void, Never>?
    private var audioEventTask: Task<Void, Never>?
    private var audioEventsContinuation: AsyncStream<RealtimeVoiceAudioEvent>.Continuation?
    private var idleTask: Task<Void, Never>?
    private var lastActivity = ContinuousClock.now

    /// The controller runs a live voice conversation with the provider instead
    /// of dictating: it is not a dictation controller.
    package nonisolated var isRealtime: Bool { true }

    package init(
        link: RealtimeVoiceLink,
        audio: any RealtimeVoiceAudio,
        languageCode: String,
        callbacks: VoiceModeCallbacks,
        idleTimeout: Duration = .seconds(300),
        readyTimeout: Duration = .seconds(30)
    ) {
        self.link = link
        self.audio = audio
        self.languageCode = languageCode
        self.callbacks = callbacks
        self.idleTimeout = idleTimeout
        self.readyTimeout = readyTimeout
    }

    /// The live voice controller of this platform: macOS runs the system audio
    /// device, Linux the audio programs installed here. Elsewhere live voice is
    /// unavailable and the model still answers typed prompts.
    package static func creation(
        link: RealtimeVoiceLink,
        callbacks: VoiceModeCallbacks
    ) -> VoiceModeControllerCreation {
        let languageCode = VoiceLanguage.resolvedCode(manifest: AgentSettingsManifestStore.load())
        #if os(macOS)
        return .ready(RealtimeVoiceModeController(
            link: link,
            audio: MacRealtimeVoiceAudio(),
            languageCode: languageCode,
            callbacks: callbacks
        ))
        #elseif os(Linux)
        switch RealtimeAudioPrograms.resolveForCurrentSystem() {
        case let .success(programs):
            return .ready(RealtimeVoiceModeController(
                link: link,
                audio: ProcessRealtimeVoiceAudio(programs: programs),
                languageCode: languageCode,
                callbacks: callbacks
            ))
        case let .failure(error):
            return .unavailable(error.message)
        }
        #else
        return .unavailable(unsupportedMessage)
        #endif
    }

    // MARK: - Lifecycle

    package func start() async {
        guard phase == .idle else {
            return
        }
        phase = .starting
        isListeningReported = false
        await callbacks.listeningChanged(false)
        // A stop during the callback ended the start.
        guard phase == .starting else {
            return
        }
        startEventTask()
        guard await waitForLinkReady() else {
            // A stop during the wait cancelled it: it is not a timeout.
            guard phase == .starting else {
                return
            }
            await fail(Self.readyTimeoutMessage)
            return
        }
        guard phase == .starting else {
            return
        }
        if !isPaused {
            guard await startAudio() else {
                return
            }
        }
        guard phase == .starting else {
            return
        }
        phase = .listening
        await callbacks.systemMessage(Self.listeningMessage(
            provider: link.providerDisplayName,
            model: link.modelDisplayName,
            audio: audio.description
        ))
        if !isPaused {
            await reportListening(true)
        }
        touch()
    }

    package func stop() async {
        guard phase != .stopped else {
            return
        }
        phase = .stopped
        await shutdown()
        await link.close()
        await reportSpeaking(false)
    }

    /// Pausing stops the audio device, which releases the microphone, and the
    /// rest of the turn being read is dropped. Resuming starts the device and
    /// hears the provider again. Returns `false` when already in that state.
    @discardableResult
    package func setPaused(_ paused: Bool) async -> Bool {
        guard paused != isPaused else {
            return false
        }
        isPaused = paused
        if paused {
            idleTask?.cancel()
            idleTask = nil
            // A turn still arriving is not read aloud once paused.
            if isTurnOpen {
                isTurnDiscarded = true
            }
            playbackPosition.interrupted(at: .now)
            await reportSpeaking(false)
            isCaptureSuspended = false
            await audio.stop()
            link.endAudioStream()
        } else {
            guard phase == .starting || phase == .listening else {
                return true
            }
            touch()
            guard await startAudio(restarting: true) else {
                return true
            }
            await reportListening(true)
        }
        return true
    }

    /// The provider speaks what it answers: nothing is read by the controller.
    @discardableResult
    package func speak(_ text: String, rendering: VoiceModeSpeechRendering) async -> Bool {
        false
    }

    /// The rest of the turn being read is dropped: what still arrives of it is
    /// ignored until the turn completes. The provider stops the answer it is
    /// still generating and forgets the part that was not heard.
    package func interruptPlayback() async {
        guard isActive else {
            return
        }
        await cutPlayback(cancelsResponse: true)
    }

    package func setAwaitingShortAnswer(_ awaiting: Bool) async {}

    package func discardDictation(through id: UInt64) async {}

    /// `false` once the controller failed or was stopped; `/voice on` then
    /// starts a new one.
    package var isActive: Bool {
        switch phase {
        case .idle, .starting, .listening:
            return true
        case .failed, .stopped:
            return false
        }
    }

    // MARK: - Readiness

    /// Waits for the link's `.ready`, at most `readyTimeout`. Returns `false`
    /// when the wait ended without one, by timeout or by a stop.
    private func waitForLinkReady() async -> Bool {
        if isLinkReady {
            return true
        }
        return await withCheckedContinuation { continuation in
            readyWaiter = continuation
            let readyTimeout = self.readyTimeout
            readyTimeoutTask = Task(name: "ZenCODE.realtime-voice-ready") { [weak self] in
                try? await Task.sleep(for: readyTimeout)
                guard !Task.isCancelled else {
                    return
                }
                await self?.readyTimedOut()
            }
        }
    }

    /// The link became ready, also after a reconnection: only the wait ends, no
    /// message is shown.
    func linkBecameReady() {
        isLinkReady = true
        readyTimeoutTask?.cancel()
        readyTimeoutTask = nil
        guard let waiter = readyWaiter else {
            return
        }
        readyWaiter = nil
        waiter.resume(returning: true)
    }

    private func readyTimedOut() {
        readyTimeoutTask = nil
        guard let waiter = readyWaiter else {
            return
        }
        readyWaiter = nil
        waiter.resume(returning: false)
    }

    private func cancelReadyWait() {
        readyTimeoutTask?.cancel()
        readyTimeoutTask = nil
        guard let waiter = readyWaiter else {
            return
        }
        readyWaiter = nil
        waiter.resume(returning: false)
    }

    // MARK: - Audio device

    /// Starts the audio device, feeding the link and taking its events.
    /// Returns `false` when the device did not start or the controller stopped
    /// meanwhile.
    private func startAudio(restarting: Bool = false) async -> Bool {
        audioEventTask?.cancel()
        audioEventsContinuation?.finish()
        let (events, continuation) = AsyncStream.makeStream(
            of: RealtimeVoiceAudioEvent.self,
            bufferingPolicy: .unbounded
        )
        audioEventsContinuation = continuation
        audioEventTask = Task(name: "ZenCODE.realtime-voice-audio-events") { [weak self] in
            for await event in events {
                guard let self else {
                    return
                }
                await self.handle(audioEvent: event)
            }
        }
        let link = self.link
        do {
            let isEchoCancelling = try await audio.start(
                onCapture: { block in link.sendAudio(block) },
                onEvent: { event in continuation.yield(event) }
            )
            guard phase == .starting || phase == .listening else {
                return false
            }
            guard !isPaused else {
                // Paused while the device was starting: it is not heard.
                await audio.stop()
                return false
            }
            hasEchoCancellation = isEchoCancelling
            isCaptureSuspended = false
            return true
        } catch {
            guard phase == .starting || phase == .listening else {
                return false
            }
            guard !isPaused else {
                // Paused while the device was starting: resuming starts it.
                return false
            }
            await fail(Self.audioFailureMessage(error.localizedDescription, restarting: restarting))
            return false
        }
    }

    static func audioFailureMessage(_ description: String, restarting: Bool) -> String {
        restarting
            ? "ZenCODE: live voice audio could not restart: \(description)\n"
            : "ZenCODE: live voice audio could not start: \(description)\n"
    }

    // MARK: - Inactivity

    /// Records activity: the wait before the controller pauses starts over.
    func touch() {
        lastActivity = .now
        scheduleIdleCheck()
    }

    /// Whether the wait before the controller pauses for inactivity runs.
    var isIdleCheckScheduled: Bool {
        idleTask != nil
    }

    private func scheduleIdleCheck() {
        idleTask?.cancel()
        idleTask = nil
        guard isActive, !isPaused else {
            return
        }
        idleTask = Task(name: "ZenCODE.realtime-voice-idle") { [weak self] in
            while !Task.isCancelled {
                guard let remaining = await self?.idleRemaining() else {
                    return
                }
                guard remaining > .zero else {
                    await self?.idleTimeoutElapsed()
                    return
                }
                try? await Task.sleep(for: remaining)
            }
        }
    }

    /// How long the voice may stay quiet before it pauses.
    private func idleRemaining() -> Duration {
        guard isActive, !isPaused else {
            return .zero
        }
        let activity = max(lastActivity, link.lastConversationActivity ?? lastActivity)
        let quietFor = activity.duration(to: .now)
        return quietFor < idleTimeout ? idleTimeout - quietFor : .zero
    }

    /// The voice stayed quiet for the whole idle timeout: it pauses itself.
    /// Only the audio device is released and the microphone stream ends; the
    /// link stays open, so the conversation, the tools of the live model and the
    /// agents they started run on, and `/voice resume` hears the provider again.
    private func idleTimeoutElapsed() async {
        guard isActive, !isPaused else {
            return
        }
        if idleRemaining() > .zero {
            // Conversation activity can arrive between checking and expiring.
            scheduleIdleCheck()
            return
        }
        guard !isSpeaking else {
            // A reading in progress is activity: the wait starts over.
            touch()
            return
        }
        // This runs inside the idle task, which ends here: forget it instead of
        // cancelling it, so that the pause is not awaited from a cancelled task
        // (a cancelled stop kills the audio programs without the grace they get).
        idleTask = nil
        await setPaused(true)
        // A stop or a resume while the audio device stopped has the last word.
        guard isActive, isPaused else {
            return
        }
        await callbacks.autoPaused(Self.idleTimeoutMessage)
    }

    // MARK: - Shutdown

    /// Stops the tasks and the audio device: nothing more is heard or played.
    private func shutdown() async {
        cancelReadyWait()
        idleTask?.cancel()
        idleTask = nil
        isTurnOpen = false
        isTurnDiscarded = false
        isCaptureSuspended = false
        // Before cancelling the tasks: a cancelled stop kills the audio
        // programs without the grace they get.
        await audio.stop()
        audioEventsContinuation?.finish()
        audioEventsContinuation = nil
        audioEventTask?.cancel()
        audioEventTask = nil
        eventTask?.cancel()
        eventTask = nil
    }

    /// Stops everything and reports `message` as the failure of the controller,
    /// which is then inactive.
    func fail(_ message: String) async {
        guard phase == .starting || phase == .listening else {
            return
        }
        phase = .failed
        await shutdown()
        await link.close()
        await reportSpeaking(false)
        await callbacks.failureMessage(Self.endingWithNewline(message))
    }

    /// `message` with the newline every voice message ends with.
    static func endingWithNewline(_ message: String) -> String {
        message.hasSuffix("\n") ? message : message + "\n"
    }

    // MARK: - Reporting

    private func reportListening(_ listening: Bool) async {
        guard isListeningReported != listening else {
            return
        }
        isListeningReported = listening
        await callbacks.listeningChanged(listening)
    }

    /// Whether an answer is being read, reported only when it changes.
    func reportSpeaking(_ speaking: Bool) async {
        guard isSpeaking != speaking else {
            return
        }
        isSpeaking = speaking
        await callbacks.speakingChanged(speaking)
    }

    /// The microphone is heard again, if a reading suspended it.
    func enableCapture() {
        guard isCaptureSuspended else {
            return
        }
        isCaptureSuspended = false
        audio.setCaptureEnabled(true)
    }
}
