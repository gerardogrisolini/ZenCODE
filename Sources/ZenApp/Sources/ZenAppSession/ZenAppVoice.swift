//
//  ZenAppVoice.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The app's live voice: one `VoiceModeSession` for every window, owned by the
//  runtime and pointed at the active one, one of its own for Live, never both
//  at once (one microphone), and the app's serialized voice context, where
//  everything live voice is handed runs one at a time, in order. Each window
//  is a `VoiceModeSessionHost` (`ZenWindowVoiceHost`). Transient: nothing of
//  it is persisted.
//

import Foundation
import Synchronization
import ZenCODECore

/// One request of the app's serialized voice context (``ZenAppVoice``).
enum ZenVoiceRequest: Sendable {
    // From the voice controller, through a window's host.

    /// The controller started or stopped speaking an answer.
    case speakingChanged(Bool)

    // From a window.

    /// Esc in the window, while an answer is spoken or a line runs.
    case interruptPlayback(host: ZenWindowVoiceHost)
    /// A completed assistant block, read only for the active window in text-to-speech mode,
    /// while the window shows its conversation.
    case readAnswer(String, host: ZenWindowVoiceHost)
    /// A completed assistant block of the sub-agent `agentID`, read only for
    /// the active window in text-to-speech mode, while the window shows that
    /// agent's tab.
    case readSubAgentAnswer(String, agentID: String, host: ZenWindowVoiceHost)
    /// The window shows another tab: the answers read aloud are the
    /// sub-agent `agentID`'s from now on, or the conversation's when `nil`.
    /// The local reading of the previous tab stops; live voice does not.
    case readingSourceChanged(agentID: String?, host: ZenWindowVoiceHost)
    /// The window shows another session: the spoken answer stops.
    case targetDidChange(host: ZenWindowVoiceHost)
    /// The model of the session the window runs was loaded again, or the
    /// window runs another session: the model decides whether live voice
    /// runs, as in the terminal. Followed only while the window is the active
    /// one.
    case followModel(host: ZenWindowVoiceHost)
    /// The Live session is about to change model: its voice stops first.
    case liveModelWillChange(host: ZenWindowVoiceHost)
    /// The change ended, however it did: the voice it stopped starts again.
    case liveModelDidChange(host: ZenWindowVoiceHost)

    // From the runtime.

    /// The window became the active one; `nil` when no window is.
    case activate(ZenWindowVoiceHost?)
    /// The window closed; `fallbacks` are the active windows left, the most
    /// recent first.
    case windowClosed(ZenWindowVoiceHost, fallbacks: [ZenWindowVoiceHost])
    /// A `/voice` line the window runs: the window becomes the active one
    /// first.
    case command(String, host: ZenWindowVoiceHost)
    /// Live started: its voice takes the place of the windows' one.
    case liveDidStart(ZenWindowVoiceHost)
    /// Live stops: live voice goes back to the windows, at the first of
    /// `fallbacks`, the active ones, the most recent first.
    case liveWillEnd(ZenWindowVoiceHost, fallbacks: [ZenWindowVoiceHost])
    /// The runtime shuts down: live voice stops and the context ends.
    case shutdown
}

/// What the app's voice context tells the main actor, in order.
enum ZenVoiceUpdate: Sendable {
    /// The controller started (`true`) or stopped speaking an answer, as it
    /// reported it, before the session hears of it.
    case speaking(Bool)
    /// What live voice does and the window it follows (`nil` when none), read
    /// at once.
    case mode(VoiceModeSessionState, windowID: UUID?)
}

/// The way into the app's voice context: an unbounded stream with one
/// consumer, so a post never waits, from any context, and the requests are
/// handled in the order they were posted.
final class ZenVoiceRequestSink: Sendable {
    struct Envelope: Sendable {
        let request: ZenVoiceRequest
        /// Resumed once the request was handled, or dropped after the
        /// context ended.
        let done: CheckedContinuation<Void, Never>?
    }

    let requests: AsyncStream<Envelope>
    let updates: AsyncStream<ZenVoiceUpdate>
    private let requestContinuation: AsyncStream<Envelope>.Continuation
    private let updateContinuation: AsyncStream<ZenVoiceUpdate>.Continuation

    init() {
        (requests, requestContinuation) = AsyncStream.makeStream(of: Envelope.self)
        (updates, updateContinuation) = AsyncStream.makeStream(of: ZenVoiceUpdate.self)
    }

    /// Posts `request` without waiting; dropped once the context ended.
    func post(_ request: ZenVoiceRequest) {
        requestContinuation.yield(Envelope(request: request, done: nil))
    }

    /// Posts `request` and waits until it was handled; returns at once once
    /// the context ended. Runs on the caller's actor, so nothing suspends
    /// before the request is posted.
    nonisolated(nonsending) func perform(_ request: ZenVoiceRequest) async {
        await withCheckedContinuation { done in
            if case .terminated = requestContinuation.yield(Envelope(request: request, done: done)) {
                done.resume()
            }
        }
    }

    /// Tells the main actor something at once, without waiting.
    func update(_ update: ZenVoiceUpdate) {
        updateContinuation.yield(update)
    }

    /// Ends both streams; the requests already posted are still handled.
    func finish() {
        requestContinuation.finish()
        updateContinuation.finish()
    }
}

/// The app's live voice, one per runtime: one ``VoiceModeSession`` for every
/// window, pointed at the active one, and the serialized context where
/// everything handed to the session runs, one request at a time, in the order
/// the requests were posted (``ZenVoiceRequestSink``): the controller's
/// deliveries, Esc, the switches of the active window, and the `/voice` lines.
///
/// The model of the active window decides whether live voice runs, as in the
/// terminal: a window reports a model preload, or that it runs another
/// session, and live voice follows its model while it is the active one
/// (``ZenVoiceRequest/followModel(host:)``). Pointing live voice at another
/// window stops it and follows that window's model
/// (``VoiceModeSession/setHost(_:followingSessionModel:)``): a window on a
/// live model starts live voice as it becomes the active one, whether its
/// model was loaded before or after. Live voice switched off with
/// `/voice off`, or stopped by itself, stays off for every window until
/// `/voice on` or a window with another live model, as in the terminal. A
/// change of the tab a window shows is not live voice's concern: it only
/// chooses whose answers `/voice on` reads aloud on a model that is not live
/// (``ZenVoiceRequest/readingSourceChanged(agentID:host:)``), the
/// conversation's or those of the sub-agent whose tab is selected, and stops
/// the reading of the previous tab.
///
/// While Live runs, live voice is a session of its own, which only Live drives
/// (the runtime makes no other window the active one, nor runs `/voice` for
/// it). The windows' session has no host meanwhile: what it remembers, a
/// `/voice off` first of all, holds when Live ends. Each of the two stops, and
/// closes the microphone, before the other starts.
@ChatSessionActor
final class ZenAppVoice {
    /// The session of live voice now: the windows' one or, while Live runs,
    /// Live's.
    private(set) var session: VoiceModeSession
    private let windowsSession: VoiceModeSession
    /// The windows' live voice was paused when Live started.
    var wasPausedBeforeLive = false
    /// Live's voice while the app keeps it stopped, about to start it.
    var held: ZenHeldVoice? {
        didSet { publish() }
    }
    /// The end of the voice of the windows that closed
    /// (``ZenWindowVoiceHost/slotWillClose()``), which the next live voice
    /// waits for.
    fileprivate var closingStop: Task<Void, Never>?
    nonisolated let sink = ZenVoiceRequestSink()
    private let makeSession: @Sendable () -> VoiceModeSession
    private var isShutDown = false
    private var consumer: Task<Void, Never>?

    /// - Parameter makeSession: A new voice mode, for the windows and for each
    ///   start of Live.
    init(makeSession: @escaping @Sendable () -> VoiceModeSession) {
        self.makeSession = makeSession
        windowsSession = makeSession()
        session = windowsSession
        observe(windowsSession)
        let requests = sink.requests
        consumer = Task { [weak self] in
            for await envelope in requests {
                if let self {
                    await self.handle(envelope.request)
                }
                envelope.done?.resume()
            }
        }
    }

    /// The window live voice follows now, or `nil`.
    var activeHost: ZenWindowVoiceHost? {
        session.host as? ZenWindowVoiceHost
    }

    private func isActive(_ host: ZenWindowVoiceHost) -> Bool {
        session.host === host
    }

    func handle(_ request: ZenVoiceRequest) async {
        guard !isShutDown else { return }
        switch request {
        case let .speakingChanged(isSpeaking):
            // The controller's, whichever window reported it.
            await session.speakingChanged(isSpeaking)
        case let .interruptPlayback(host):
            guard isActive(host) else { return }
            await session.interruptPlayback()
        case let .readAnswer(text, host):
            guard isActive(host), host.readingAgentID == nil else { return }
            await session.readAnswerAloud(text)
        case let .readSubAgentAnswer(text, agentID, host):
            guard isActive(host), host.readingAgentID == agentID else { return }
            await session.readAnswerAloud(text)
        case let .readingSourceChanged(agentID, host):
            guard host.readingAgentID != agentID else { return }
            host.readingAgentID = agentID
            // Only the active window is read aloud. The reading stops, live
            // voice, its pause and its state do not change.
            guard isActive(host) else { return }
            await session.interruptReading()
        case let .targetDidChange(host):
            guard isActive(host) else { return }
            await session.targetDidChange()
        case let .followModel(host):
            // Only the active window's model counts: another window's is
            // followed when it becomes the active one, whatever the window
            // before it ran (`setHost` follows the model of the new host). A
            // held voice follows it at the end of the change.
            guard isActive(host), held == nil else { return }
            await session.followSessionModel(sessionChanged: true)
        case let .activate(host):
            if let host, await firstOpen(of: [host]) == nil { return }
            await activate(host)
        case let .windowClosed(host, fallbacks):
            guard isActive(host) else { return }
            await activate(firstOpen(of: fallbacks))
        case let .command(line, host):
            // For the voice about to start.
            guard held == nil else {
                held?.lines.append(line)
                return
            }
            // The line decides on live voice itself: the switch does not
            // follow the window's model first, which would start a live voice
            // that `/voice off` stops at once.
            await activate(host, followingModel: false)
            // A voice the operator drives from here on is announced as it is.
            host.silence = nil
            await session.handleCommand(line)
        case let .liveDidStart(host):
            await liveDidStart(host)
        case let .liveWillEnd(host, fallbacks):
            await liveWillEnd(host, fallbacks: fallbacks)
        case let .liveModelWillChange(host):
            await liveModelWillChange(host)
        case let .liveModelDidChange(host):
            await liveModelDidChange(host)
        case .shutdown:
            isShutDown = true
            await closingStop?.value
            await session.stop()
            await session.setHost(nil)
            held = nil
            sink.finish()
        }
    }

    /// Gives live voice to a new session, for Live, or back to the windows'
    /// one. The session in use must have no host any more: it stopped, so its
    /// microphone is closed.
    func switchSession(toLive isLive: Bool) {
        session = isLive ? makeSession() : windowsSession
        if isLive {
            observe(session)
        }
    }

    private func observe(_ session: VoiceModeSession) {
        let states = session.stateUpdates()
        // Ends with the session.
        Task { [weak self] in
            for await _ in states {
                self?.publish()
            }
        }
    }

    /// Tells the main actor what live voice does now.
    func publish() {
        sink.update(.mode(held?.state ?? session.state, windowID: activeHost?.windowID))
    }

    /// The first of `hosts` whose window is still open: it may have closed
    /// since the request was posted.
    func firstOpen(of hosts: [ZenWindowVoiceHost]) async -> ZenWindowVoiceHost? {
        for host in hosts {
            if await host.window.value?.isClosed == false { return host }
        }
        return nil
    }

    /// Points live voice at `host`: live voice that runs for the previous
    /// window stops, and the model of the new window is followed (live voice
    /// starts on a live model, unless it was switched off on it), unless
    /// `followingModel` is `false`.
    func activate(_ host: ZenWindowVoiceHost?, followingModel: Bool = true) async {
        if activeHost !== host {
            await session.setHost(host, followingSessionModel: followingModel)
        }
        publish()
    }
}

/// A window as the host of the app's voice session. The window holds it
/// (the session holds it weakly) and it holds the window weakly. Its texts
/// become message rows, and the controller's deliveries go into the app's
/// voice context (``ZenAppVoice``), never waiting.
@ChatSessionActor
final class ZenWindowVoiceHost: VoiceModeSessionHost {
    nonisolated let windowID: UUID
    nonisolated let window = ZenWeakWindow()
    nonisolated let sink: ZenVoiceRequestSink

    /// The sub-agent whose tab the window shows, whose answers are read aloud
    /// instead of the conversation's; `nil` while it shows the conversation.
    /// Set only by the app's voice context
    /// (``ZenVoiceRequest/readingSourceChanged(agentID:host:)``), in order
    /// with the reads.
    var readingAgentID: String?

    /// Which notices of live voice are not shown; `nil` when all are.
    var silence: Silence?

    enum Silence {
        /// All of them, during ``silently(_:)``.
        case all
        /// The next one, which announces the voice that started paused.
        case next
    }

    private weak var voice: ZenAppVoice?
    /// The slot of the window closes, or closed: no voice starts for it.
    private var isClosing = false

    nonisolated init(windowID: UUID, voice: ZenAppVoice) {
        self.windowID = windowID
        self.voice = voice
        self.sink = voice.sink
    }

    /// Posts `request` into the app's voice context, without waiting.
    nonisolated func post(_ request: ZenVoiceRequest) {
        sink.post(request)
    }

    /// The slot of the window closes next, in the same step of the chat actor,
    /// and live voice leaves it first: the Core takes the end of a session under
    /// a voice for a failure, and would keep live voice off on that model for
    /// the next window too. This is not a request, since those may wait for the
    /// turn that the close stops, and the close waits for nothing here, not even
    /// for the microphone.
    func slotWillClose() {
        isClosing = true
        guard let voice, voice.activeHost === self else { return }
        let session = voice.session
        let previous = voice.closingStop
        // It runs at once up to where it waits for the controller, which the
        // session forgot by then.
        voice.closingStop = Task.immediate {
            await session.stop()
            await previous?.value
        }
    }

    // MARK: Texts

    func voiceModeShowSystemMessage(_ text: String) async {
        switch silence {
        case .all: break
        case .next: silence = nil
        case nil: await window.value?.showVoiceMessage(text, isFailure: false)
        }
    }

    /// Runs `body`, a step of the app on live voice that nobody asked for,
    /// without its notices; failures still show. A voice that `body` starts
    /// starts paused: it never opens the microphone.
    func silently(_ body: @ChatSessionActor () async -> Void) async {
        silence = .all
        await body()
        if silence == .all {
            silence = nil
        }
    }

    func voiceModeShowFailureMessage(_ text: String) async {
        await window.value?.showVoiceMessage(text, isFailure: true)
    }

    // MARK: Lifecycle

    func voiceModeDidStart() async {
        guard silence == .all, let voice else {
            silence = nil
            return
        }
        // The session awaits this before it starts the controller: paused now,
        // the controller never opens the microphone.
        await voice.session.handleCommand("\(ZenAppCommands.voice.command) pause")
        // The controller announces it also when it starts paused.
        silence = .next
    }

    func voiceModeDidStop() async {
        // Nothing is spoken for this window any more.
        sink.update(.speaking(false))
    }

    // MARK: Live voice

    /// Whether this window's current session uses live voice.
    func voiceModeUsesRealtimeModel() async -> Bool {
        await window.value?.usesRealtimeVoiceModel() ?? false
    }

    /// Attaches live voice through this window's current session, once the
    /// voice of a window that closed ended (one microphone); `nil` when this one
    /// closes, which ends the link too.
    func voiceModeAttachRealtimeVoice() async throws -> RealtimeVoiceLink? {
        await voice?.closingStop?.value
        let link = try await window.value?.attachRealtimeVoice()
        return isClosing ? nil : link
    }

    /// The model of this window's current session.
    func voiceModeModelIdentifier() async -> String? {
        await window.value?.voiceModelIdentifier()
    }

    // MARK: From the controller's context

    nonisolated func voiceModeDeliverSpeakingChanged(_ isSpeaking: Bool) async {
        // Shown at once (Esc stops a spoken answer), then handed to the
        // session in order; neither waits.
        sink.update(.speaking(isSpeaking))
        sink.post(.speakingChanged(isSpeaking))
    }
}

/// A weak reference to a window, readable from any context.
final class ZenWeakWindow: Sendable {
    private struct Reference {
        weak var window: ZenWindowSession?
    }

    private let reference = Mutex(Reference())

    var value: ZenWindowSession? {
        reference.withLock { $0.window }
    }

    func set(_ window: ZenWindowSession?) {
        reference.withLock { $0.window = window }
    }
}
