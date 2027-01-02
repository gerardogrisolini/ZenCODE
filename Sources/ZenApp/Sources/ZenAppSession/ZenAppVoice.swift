//
//  ZenAppVoice.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The app's voice (`/voice` and `/live`): one `VoiceModeSession` for the whole
//  app (one microphone), owned by the runtime and pointed at the active window,
//  and the app's serialized voice context, where everything voice is handed
//  runs one at a time, in order. Each window is a `VoiceModeSessionHost`
//  (`ZenWindowVoiceHost`). Transient: nothing of it is persisted.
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

    // From the runtime.

    /// The window became the active one; `nil` when no window is. Live voice
    /// may stay where it is (``ZenAppVoice``).
    case activate(ZenWindowVoiceHost?)
    /// The window closed; `fallbacks` are the active windows left, the most
    /// recent first.
    case windowClosed(ZenWindowVoiceHost, fallbacks: [ZenWindowVoiceHost])
    /// A `/voice` or `/live` line the window runs: the window becomes the
    /// active one first, unless voice stays on another one and the line does
    /// not turn it on here.
    case command(String, host: ZenWindowVoiceHost)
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

/// The app's voice, one per runtime: one ``VoiceModeSession`` (one
/// microphone) for every window, pointed at the active one, and the
/// serialized context where everything handed to the session runs, one
/// request at a time, in the order the requests were posted
/// (``ZenVoiceRequestSink``): the controller's deliveries, Esc, the switches
/// of the active window, and the `/voice` and `/live` lines.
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
/// Live voice stays on a session with the `sessions.*` tools while the window
/// shows the sessions it guides (``isKept(from:)``): it is on, paused or not,
/// and moves only when it goes off, when that session loses the tools or
/// closes, or with `/voice on`, `/live`, or `/live on` in another one. The
/// other lines act on it where it is. A `/live` call stays on the session it
/// was started in in the same way, whatever tools that session has, and ends
/// when it closes. Once it is kept no more because it went off, it does not move
/// by itself: the window on screen takes it when it follows a model again, when
/// another session shows, or with a `/voice` or `/live` line.
@ChatSessionActor
final class ZenAppVoice {
    let session: VoiceModeSession
    /// The end of the voice of the windows that closed
    /// (``ZenWindowVoiceHost/slotWillClose()``), which the next live voice
    /// waits for.
    fileprivate var closingStop: Task<Void, Never>?
    nonisolated let sink = ZenVoiceRequestSink()
    /// The window on screen that live voice did not move to, as it stays on
    /// another one (``isKept(from:)``); `nil` once live voice moves.
    private weak var waitingHost: ZenWindowVoiceHost?
    private var isShutDown = false
    private var consumer: Task<Void, Never>?

    init(session: VoiceModeSession) {
        self.session = session
        let states = session.stateUpdates()
        // Ends with the session.
        Task { [weak self] in
            for await _ in states {
                self?.publish()
            }
        }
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

    private func handle(_ request: ZenVoiceRequest) async {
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
            // The window on screen that live voice did not move to takes it
            // once it is kept no more.
            if host === waitingHost, await firstOpen(of: [host]) != nil, await !isKept(from: host) {
                await activate(host, followingModel: false)
            }
            // Only the active window's model counts: another window's is
            // followed when it becomes the active one, whatever the window
            // before it ran (`setHost` follows the model of the new host).
            guard isActive(host) else { return }
            await session.followSessionModel(sessionChanged: true)
        case let .activate(host):
            // The screen shows another window now, or none.
            waitingHost = nil
            if let host {
                guard await firstOpen(of: [host]) != nil else { return }
                if await isKept(from: host) {
                    waitingHost = host
                    return
                }
            }
            await activate(host)
        case let .windowClosed(host, fallbacks):
            guard isActive(host) else { return }
            await activate(firstOpen(of: fallbacks))
        case let .command(line, host):
            if !Self.turnsVoiceOn(line), await isKept(from: host), let activeHost {
                await activeHost.answering(in: host.window) {
                    await session.handleCommand(line)
                }
                return
            }
            // The line decides on voice itself: the switch does not follow the
            // window's model first, which would start a live voice that
            // `/voice off` stops at once.
            var followsModel = false
            // `/live` does not start on a live model and answers that the model
            // speaks: moving there follows it, so that it does (unless an
            // earlier `/voice off` still holds on that model).
            if VoiceModeCommand(line: line)?.mode == .live, Self.turnsVoiceOn(line) {
                followsModel = await host.voiceModeUsesRealtimeModel()
            }
            await activate(host, followingModel: followsModel)
            await session.handleCommand(line)
        case .shutdown:
            isShutDown = true
            await closingStop?.value
            await session.stop()
            await session.setHost(nil)
            publish()
            sink.finish()
        }
    }

    /// Whether voice stays on the window it follows when `host` becomes the
    /// active one: a `/live` call does, and live voice on a session that can
    /// guide other sessions.
    private func isKept(from host: ZenWindowVoiceHost) async -> Bool {
        guard let activeHost, activeHost !== host else { return false }
        let isLiveCall = session.state.isLiveCall
        guard await activeHost.window.value?.keepsVoice(isLiveCall: isLiveCall) == true else {
            return false
        }
        // Read last: it may go off by itself meanwhile.
        return session.state.isOn && !session.state.isTextToSpeech
    }

    /// Whether `line` turns voice on in the window that runs it, which voice
    /// then moves to: `/voice on`, `/live on`, and `/live` alone, which never
    /// pauses the call of another window.
    private static func turnsVoiceOn(_ line: String) -> Bool {
        guard let command = VoiceModeCommand(line: line) else { return false }
        return switch command.action {
        case .turnOn: true
        case .toggle: command.mode == .live
        case .turnOff, .pause, .resume, .usage: false
        }
    }

    /// Tells the main actor what live voice does now.
    private func publish() {
        sink.update(.mode(session.state, windowID: activeHost?.windowID))
    }

    /// The first of `hosts` whose window is still open: it may have closed
    /// since the request was posted.
    private func firstOpen(of hosts: [ZenWindowVoiceHost]) async -> ZenWindowVoiceHost? {
        for host in hosts {
            if await host.window.value?.isClosed == false { return host }
        }
        return nil
    }

    /// Points live voice at `host`: live voice that runs for the previous
    /// window stops, and the model of the new window is followed (live voice
    /// starts on a live model, unless it was switched off on it), unless
    /// `followingModel` is `false`.
    private func activate(_ host: ZenWindowVoiceHost?, followingModel: Bool = true) async {
        if activeHost !== host {
            waitingHost = nil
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

    /// The window that shows the texts of live voice in place of this one,
    /// during ``answering(in:_:)``; `nil` otherwise.
    private var answeredWindow: ZenWeakWindow?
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
        await (answeredWindow ?? window).value?.showVoiceMessage(text, isFailure: false)
    }

    func voiceModeShowFailureMessage(_ text: String) async {
        await (answeredWindow ?? window).value?.showVoiceMessage(text, isFailure: true)
    }

    /// Runs `command`, a `/voice` line the operator wrote in `other`, which
    /// shows its answer; live voice stays on this window.
    func answering(in other: ZenWeakWindow, _ command: @ChatSessionActor () async -> Void) async {
        answeredWindow = other
        await command()
        answeredWindow = nil
    }

    // MARK: Lifecycle

    func voiceModeDidStart() async {}

    func voiceModeDidStop() async {
        // Nothing is spoken for this window any more.
        sink.update(.speaking(false))
    }

    // MARK: Live voice

    /// The chat session this window runs, once the voice of a window that
    /// closed ended (one microphone); `nil` when this one closes. A `/live`
    /// call is about it, and the defaults of the host read its model.
    func voiceModeChatSession() async -> ChatSessionController? {
        await voice?.closingStop?.value
        let chatSession = await window.value?.voiceChatSession()
        return isClosing ? nil : chatSession
    }

    /// Attaches live voice to this window's current session; `nil` when this
    /// one closes, which ends the link too.
    func voiceModeAttachRealtimeVoice() async throws -> RealtimeVoiceLink? {
        let link = try await voiceModeChatSession()?.attachRealtimeVoice()
        return isClosing ? nil : link
    }

    // MARK: Requests by voice

    /// Puts what the user asked for in a live call among the lines of this
    /// window (``ZenWindowSession/submit(_:origin:)``), also once the call is
    /// over and while the window shows another session. It waits for no turn:
    /// it may be called from inside the one that runs.
    func voiceModeSubmit(_ request: ChatSpokenRequest) async -> SessionToolSubmission {
        await window.value?.submit(request.text, origin: .live(request))
            ?? .refused("This session is closed, so it takes no more requests.")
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
