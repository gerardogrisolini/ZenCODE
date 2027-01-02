//
//  LiveCallController.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 02/01/27.
//
//  A conversation by voice with GPT-Live about the session of a chat: when the
//  call is open, paused, opened again, and over. The controller never writes the
//  audio or what is said anywhere, the logs included: only what it asks the
//  session for reaches the chat, which is saved as usual.
//

import Foundation
import Synchronization
import ToolCore

/// What a live call reads of the session it is about.
struct LiveCallSessionReading: Sendable {
    var transcript: [AgentRuntimeMessage] = []
    /// The screen the session shares now.
    var screen: LiveCallScreen?
    var isDrivenByTelegram = false
}

/// Whether the server takes calls with video. It is asked once: a refusal holds
/// until `zen`, or the app, ends.
final class LiveCallVideoSupport: Sendable {
    static let shared = LiveCallVideoSupport()

    private let refused = Mutex(false)

    var isRefused: Bool { refused.withLock { $0 } }

    func refuse() {
        refused.withLock { $0 = true }
    }
}

/// Voice mode on a GPT-Live call, and the engine of the call.
///
/// **Calls.** A call is the media (``LiveCallMedia``), which run in the process
/// of a feature, and the control channel (``LiveCallControlChannel``). At most
/// one is open. Pausing ends it, which releases the microphone, and resuming
/// opens a new one that starts from the recent conversation. A call that ends on
/// its own is opened again, at most ``maximumReopenings`` times in a row.
///
/// **Ordering.** The actor may be entered again at every suspension, so whoever
/// suspended looks for its own call or opening before it changes anything.
/// ``closeCall()`` forgets both before it suspends, and the next opening starts
/// only when the closing ended: two calls never have the microphone together.
///
/// **Session.** What the model delegates is a ``ChatSpokenRequest`` for the
/// session, which works on its own: neither a pause nor the end of the
/// controller stops it. Its events come back through ``receive(_:)``. Requests
/// and events are handled one at a time and in order, whatever the call does.
///
/// **Lifetime.** No task of the controller holds it, so a controller that is
/// dropped without ``stop()`` closes its call too.
package actor LiveCallController: VoiceModeController {
    /// The waits of the controller, which tests shorten.
    struct Timing: Sendable {
        /// How long the opening may take once the microphone is open.
        var opening: Duration = .seconds(30)
        /// The pace at which the session is read.
        var polling: Duration = .seconds(1)
        /// How long an interrupted answer stays silent after its last words.
        var silence: Duration = .seconds(3)
        /// How long nobody speaks before the call pauses.
        var idlePause: Duration = .seconds(5 * 60)
        /// The wait before a call that ended on its own is opened again.
        var reopening: Duration = .seconds(1)
        /// How long a call lasts before the count of the reopenings starts over.
        var stability: Duration = .seconds(30)
    }

    /// What the controller works with.
    struct Services: Sendable {
        let media: any LiveCallMedia
        let calls: any LiveCallCreating
        let makeChannel: @Sendable (LiveCall) -> any LiveCallControlChannel
        /// Reads the session; `nil` when it ended.
        let readSession: @Sendable () async -> LiveCallSessionReading?
        /// Hands a request to the session, and returns what the session did with
        /// it as soon as that is known, without waiting for the work. Until then
        /// no other request is made, and no event of the session is handled.
        /// The work must go on when the task that called this is cancelled, as
        /// the end of the call does.
        let submitRequest: @Sendable (ChatSpokenRequest) async -> ChatSpokenRequestOutcome
        /// Hands over what happens in the session, in order, until the task that
        /// called this is cancelled, as the end of the controller does.
        var observeSession: @Sendable (@escaping @Sendable (LiveCallSessionEvent) -> Void) async -> Void = { _ in }
    }

    private enum Phase {
        case idle
        case running
        case ended
    }

    private struct Opening: Sendable {
        let id: UUID
        let task: Task<Void, Never>
    }

    /// Whether the control channel can take texts for the model.
    enum Reach: Sendable {
        /// Not yet: the session of the server may not run.
        case starting
        case ready
        /// The channel is connecting again. A call that ends then loses the
        /// texts that wait in its channel.
        case reconnecting
    }

    /// A connected call.
    struct Call: Sendable {
        let id: UUID
        let channel: any LiveCallControlChannel
        /// Whether the provider takes the video.
        let sendsVideo: Bool
        let connectedAt = ContinuousClock.now
        var tasks: [Task<Void, Never>] = []
        /// The model that the server named.
        var model: String?
        /// The last image handed to the media, which may not show it yet.
        var screen: LiveCallScreen?
        /// Whether the media show an image.
        var isScreenShown = false
        /// Whether the model was told that the screen is shared.
        var isSharingAnnounced = false
        /// What the media were last asked about the voice of the model.
        var isPlaying = true
        /// The problems of the server that the user was told about.
        var shownProblems: Set<String> = []
        var reach = Reach.starting
        /// The delegations that were received.
        var delegationIDs: Set<String> = []
        /// What the user said in the turn that did not end yet, and that no
        /// request took.
        var unfinishedWords = ""
        /// Whether a request took the beginning of that turn.
        var isTurnShared = false
    }

    static let maximumReopenings = 3

    let services: Services
    let instructions: String
    let videoSupport: LiveCallVideoSupport
    let timing: Timing
    let callbacks: VoiceModeCallbacks

    private var phase = Phase.idle
    package private(set) var isPaused = false
    package private(set) var isSpeaking = false
    private var isListeningReported = false

    private var opening: Opening?
    var call: Call?
    /// The end of the last call, or of the last opening.
    private var closing: Task<Void, Never>?
    private var reopenings = 0
    /// Whether the calls offer video: no longer, once the media stopped working
    /// while they were sending it.
    private var offersVideo = true
    /// Whether the last start notice said that the model sees the screen.
    var announcedVideo: Bool?

    /// What was said, for the next call of this controller. Only in memory.
    var spokenTurns: [SpokenTurn] = []
    /// What was said since the last request, for the next one. Only in memory.
    var exchange: [SpokenTurn] = []
    private var lastActivity = ContinuousClock.now

    /// The voice of the model is heard.
    var isVoiceHeard = false
    /// The model started an answer and did not finish it.
    var isAnswering = false
    /// The rest of the answer is not heard: the user interrupted it.
    var isSilenced = false
    var lastAnswerText = ContinuousClock.now
    var silenceTask: Task<Void, Never>?
    private var isApplyingPlayback = false

    /// What is to be done about the session, in order.
    let sessionWork: AsyncStream<SessionWork>.Continuation
    private let sessionWorks: AsyncStream<SessionWork>
    private var sessionTask: Task<Void, Never>?
    private var observationTask: Task<Void, Never>?
    /// The requests whose turn did not start yet, by ``ChatSpokenRequest/id``.
    var requests: [UUID: PendingRequest] = [:]
    /// The turn of the session that runs now.
    var turn: Turn?
    /// What the model still has to be told, the next text first.
    var waitingTexts: [WaitingText] = []
    var isSendingTexts = false

    init(
        services: Services,
        instructions: String,
        videoSupport: LiveCallVideoSupport = .shared,
        timing: Timing = Timing(),
        callbacks: VoiceModeCallbacks
    ) {
        self.services = services
        self.instructions = instructions
        self.videoSupport = videoSupport
        self.timing = timing
        self.callbacks = callbacks
        // The requests and the events of a session are few, and none may be lost.
        (sessionWorks, sessionWork) = AsyncStream.makeStream()
    }

    deinit {
        // Otherwise there is nothing open.
        guard phase == .running else {
            return
        }
        opening?.task.cancel()
        silenceTask?.cancel()
        sessionTask?.cancel()
        observationTask?.cancel()
        call?.tasks.forEach { $0.cancel() }
        Task(name: "Live call release") { [media = services.media, channel = call?.channel] in
            await media.close()
            await channel?.close()
        }
    }

    // MARK: - Contract

    /// `false` once the controller failed or was stopped.
    package var isActive: Bool { phase != .ended }

    /// Starts opening the call and returns. ``VoiceModeCallbacks/listeningChanged``
    /// tells when the microphone is heard.
    package func start() async {
        guard phase == .idle else {
            return
        }
        phase = .running
        followSession()
        await callbacks.listeningChanged(false)
        open()
    }

    /// Returns once the microphone is released.
    package func stop() async {
        guard phase != .ended else {
            await closing?.value
            return
        }
        end()
        await closeCall()
    }

    /// Pausing ends the call and returns once the microphone is released.
    /// Resuming returns at once, while a new call opens.
    @discardableResult
    package func setPaused(_ paused: Bool) async -> Bool {
        guard paused != isPaused else {
            return false
        }
        isPaused = paused
        if paused {
            // The next call starts from the recent conversation, which has it.
            waitingTexts.removeAll()
            await closeCall()
        } else {
            reopenings = 0
            await reportListening(false)
            open()
        }
        return true
    }

    /// What the session already started goes on.
    private func end() {
        phase = .ended
        sessionWork.finish()
        sessionTask?.cancel()
        sessionTask = nil
        observationTask?.cancel()
        observationTask = nil
    }

    // MARK: - Session

    /// Starts to hand the requests to the session and to handle its events, one
    /// at a time. It goes on while the call is paused or opens again.
    private func followSession() {
        observationTask = Task(name: "Live call session observation") { [weak self, services] in
            await services.observeSession { [weak self] event in
                self?.receive(event)
            }
        }
        sessionTask = Task(name: "Live call session work") { [weak self, sessionWorks, services] in
            for await work in sessionWorks {
                // A cancelled task still gets what the stream holds.
                guard !Task.isCancelled else {
                    return
                }
                switch work {
                case let .request(request):
                    let outcome = await services.submitRequest(request)
                    await self?.handle(outcome, of: request.id)
                case let .event(event):
                    await self?.handle(event)
                }
            }
        }
    }

    // MARK: - Opening

    /// Whether a call has to be opened.
    private var needsCall: Bool {
        phase == .running && !isPaused && opening == nil && call == nil
    }

    /// Opens a call after `delay`, in a task of its own, if one is needed.
    private func open(after delay: Duration = .zero) {
        guard needsCall else {
            return
        }
        let id = UUID()
        let request = OpeningRequest(
            services: services,
            instructions: instructions,
            spokenTurns: spokenTurns,
            offersVideo: offersVideo,
            videoSupport: videoSupport,
            limit: timing.opening
        )
        let task = Task(name: "Live call opening") { [weak self, closing] in
            await closing?.value
            do {
                try await Task.sleep(for: delay)
                let connection = try await Self.connect(request)
                guard await self?.opened(connection, by: id) == true else {
                    await connection.channel.close()
                    await request.services.media.close()
                    return
                }
            } catch {
                await self?.openingFailed(error, of: id)
            }
        }
        opening = Opening(id: id, task: task)
    }

    /// Takes the connected call; `false` when it is not wanted any more.
    private func opened(_ connection: Connection, by id: UUID) async -> Bool {
        guard opening?.id == id else {
            return false
        }
        opening = nil
        call = Call(id: id, channel: connection.channel, sendsVideo: connection.sendsVideo)
        // Before what waited for this call.
        waitingTexts = Self.openingTexts(sendsVideo: connection.sendsVideo, isSessionWorking: turn != nil)
            .map { WaitingText(text: $0, channel: .commentary, delegation: nil) } + waitingTexts
        touch()
        call?.tasks = [
            Task(name: "Live call media events") { [weak self] in
                for await event in connection.mediaEvents {
                    await self?.handle(event, in: id)
                }
            },
            Task(name: "Live call events") { [weak self, events = connection.channel.events] in
                for await event in events {
                    await self?.handle(event, in: id)
                }
            },
            Task(name: "Live call session") { [weak self, polling = timing.polling] in
                while (try? await Task.sleep(for: polling)) != nil {
                    await self?.readSession(in: id)
                }
            }
        ]
        await reportListening(true)
        return true
    }

    private func openingFailed(_ error: any Error, of id: UUID) async {
        guard opening?.id == id else {
            return
        }
        opening = nil
        if let obstacle = error as? Obstacle {
            await fail(obstacle.message)
        } else if reopenings > 0, Self.mayRecover(from: error) {
            await reopen(reason: Self.description(of: error))
        } else {
            await fail(Self.failureMessage("could not start", reason: Self.description(of: error)))
        }
    }

    // MARK: - Closing

    /// The call `id` ended without being asked to: opens another one.
    func callDropped(_ id: UUID, reason: String, withoutVideo: Bool = false) async {
        guard let call, call.id == id else {
            return
        }
        if withoutVideo {
            offersVideo = false
        }
        if call.connectedAt.duration(to: .now) >= timing.stability {
            reopenings = 0
        }
        await reopen(reason: reason)
    }

    private func reopen(reason: String) async {
        guard reopenings < Self.maximumReopenings else {
            await fail(Self.failureMessage("ended", reason: reason))
            return
        }
        reopenings += 1
        await closeCall()
        // The user may have paused or stopped meanwhile.
        guard needsCall else {
            return
        }
        await reportListening(false)
        open(after: timing.reopening)
    }

    /// Ends the controller and tells why with `message`.
    func fail(_ message: String) async {
        guard phase == .running else {
            return
        }
        end()
        await closeCall()
        await callbacks.failureMessage(message)
    }

    /// Ends the call, or the opening in progress, and returns once the
    /// microphone is released.
    private func closeCall() async {
        let opening = opening
        let call = call
        let previous = closing
        self.opening = nil
        self.call = nil
        isVoiceHeard = false
        isAnswering = false
        isSilenced = false
        // The next call hears only what has to be said.
        waitingTexts.removeAll { $0.channel == .commentary }
        silenceTask?.cancel()
        silenceTask = nil
        opening?.task.cancel()
        call?.tasks.forEach { $0.cancel() }
        // In a task of its own, because the caller may be one of the tasks just
        // cancelled, and a cancelled closing would be cut short.
        let task = Task(name: "Live call closing") { [media = services.media] in
            await previous?.value
            async let hangUp: Void? = call?.channel.close()
            // Also what ends an opening that waits for the permission request.
            await media.close()
            await hangUp
            await opening?.task.value
        }
        closing = task
        await reportSpeaking()
        await task.value
    }

    // MARK: - Inactivity

    /// Somebody spoke: the wait before the pause starts over.
    func touch() {
        lastActivity = .now
    }

    /// Pauses the call when nobody spoke for too long, unless the session works:
    /// the user waits for what it will say.
    func pauseIfIdle() async {
        guard !isSpeaking, turn == nil, lastActivity.duration(to: .now) >= timing.idlePause else {
            return
        }
        await setPaused(true)
        // A stop or a resume meanwhile has the last word.
        guard isActive, isPaused else {
            return
        }
        await callbacks.autoPaused(Self.idleMessage(after: timing.idlePause))
    }

    // MARK: - Reporting

    private func reportListening(_ isListening: Bool) async {
        guard isListeningReported != isListening else {
            return
        }
        isListeningReported = isListening
        await callbacks.listeningChanged(isListening)
    }

    /// Reports whether the user hears the model, when it changed.
    func reportSpeaking() async {
        let isSpeaking = isVoiceHeard && !isSilenced
        guard self.isSpeaking != isSpeaking else {
            return
        }
        self.isSpeaking = isSpeaking
        await callbacks.speakingChanged(isSpeaking)
    }

    /// Asks the media to play the voice, or to silence it, until they do what is
    /// wanted now: an answer may end while it is being silenced.
    func applyPlayback() async {
        guard !isApplyingPlayback else {
            return
        }
        isApplyingPlayback = true
        defer { isApplyingPlayback = false }
        while let call, call.isPlaying == isSilenced {
            let isPlaying = !isSilenced
            self.call?.isPlaying = isPlaying
            // In a task of its own: the caller may have been cancelled, and the
            // voice must come back anyway. Media that fail here are gone, and say
            // so with an event.
            await Task(name: "Live call playback") { [media = services.media] in
                try? await media.setPlayback(enabled: isPlaying)
            }.value
        }
    }
}
