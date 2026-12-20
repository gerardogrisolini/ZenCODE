//
//  ZenAppVoice.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The app's live voice: one `VoiceModeSession` for the whole app (one
//  microphone), owned by the runtime and pointed at the active window, and
//  the app's serialized voice context, where everything live voice is handed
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

    /// The window became the active one; `nil` when no window is.
    case activate(ZenWindowVoiceHost?)
    /// The window closed; `fallback` is the most recent active window left.
    case windowClosed(ZenWindowVoiceHost, fallback: ZenWindowVoiceHost?)
    /// A `/voice` line the window runs: the window becomes the active one
    /// first.
    case command(String, host: ZenWindowVoiceHost)
    /// The runtime shuts down: live voice stops and the context ends.
    case shutdown
    /// Nothing: done once every request before it was handled, for tests.
    case flush
}

/// What the app's voice context tells the main actor, in order.
enum ZenVoiceUpdate: Sendable {
    /// The controller started (`true`) or stopped speaking an answer, as it
    /// reported it, before the session hears of it.
    case speaking(Bool)
    /// The window live voice follows now; `nil` when none.
    case activeWindow(UUID?)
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
    /// the context ended.
    func perform(_ request: ZenVoiceRequest) async {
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

/// The app's live voice, one per runtime: one ``VoiceModeSession`` (one
/// microphone) for every window, pointed at the active one, and the
/// serialized context where everything handed to the session runs, one
/// request at a time, in the order the requests were posted
/// (``ZenVoiceRequestSink``): the controller's deliveries, Esc, the switches
/// of the active window, and the `/voice` lines.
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
@ChatSessionActor
final class ZenAppVoice {
    let session: VoiceModeSession
    nonisolated let sink = ZenVoiceRequestSink()
    /// Awaited before each request is handled, for tests.
    var requestWillHandle: (@Sendable (ZenVoiceRequest) async -> Void)?
    /// Sets ``requestWillHandle`` from outside the voice context, for tests.
    func setRequestWillHandle(_ handler: (@Sendable (ZenVoiceRequest) async -> Void)?) {
        requestWillHandle = handler
    }
    private var isShutDown = false
    private var consumer: Task<Void, Never>?

    init(session: VoiceModeSession) {
        self.session = session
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
        await requestWillHandle?(request)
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
            // before it ran (`setHost` follows the model of the new host).
            guard isActive(host) else { return }
            await session.followSessionModel(sessionChanged: true)
        case let .activate(host):
            await activate(host)
        case let .windowClosed(host, fallback):
            guard isActive(host) else { return }
            await activate(fallback)
        case let .command(line, host):
            // The line decides on live voice itself: the switch does not
            // follow the window's model first, which would start a live voice
            // that `/voice off` stops at once.
            await activate(host, followingModel: false)
            await session.handleCommand(line)
        case .shutdown:
            isShutDown = true
            await session.stop()
            await session.setHost(nil)
            sink.update(.activeWindow(nil))
            sink.finish()
        case .flush:
            break
        }
    }

    /// Points live voice at `host`: live voice that runs for the previous
    /// window stops, and the model of the new window is followed (live voice
    /// starts on a live model, unless it was switched off on it), unless
    /// `followingModel` is `false`.
    private func activate(_ host: ZenWindowVoiceHost?, followingModel: Bool = true) async {
        guard activeHost !== host else { return }
        await session.setHost(host, followingSessionModel: followingModel)
        sink.update(.activeWindow(host?.windowID))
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

    /// What the window says of its model instead of its session, for tests,
    /// which have no live model to run: ``voiceModeUsesRealtimeModel()`` and
    /// ``voiceModeModelIdentifier()`` answer with it, and the live voice
    /// attaches no link (``stubbedAttachRequests`` counts the attachments
    /// asked).
    struct ModelStub: Sendable, Equatable {
        var identifier: String?
        var isLive: Bool
    }

    private(set) var modelStub: ModelStub?
    private(set) var stubbedAttachRequests = 0
    /// The sub-agent whose tab the window shows, whose answers are read aloud
    /// instead of the conversation's; `nil` while it shows the conversation.
    /// Set only by the app's voice context
    /// (``ZenVoiceRequest/readingSourceChanged(agentID:host:)``), in order
    /// with the reads.
    var readingAgentID: String?

    /// Sets ``modelStub`` from outside the voice context, for tests.
    func setModelStub(_ stub: ModelStub?) {
        modelStub = stub
    }

    nonisolated init(windowID: UUID, voice: ZenAppVoice) {
        self.windowID = windowID
        self.sink = voice.sink
    }

    /// Posts `request` into the app's voice context, without waiting.
    nonisolated func post(_ request: ZenVoiceRequest) {
        sink.post(request)
    }

    // MARK: Texts

    func voiceModeShowSystemMessage(_ text: String) async {
        await window.value?.showVoiceMessage(text, isFailure: false)
    }

    func voiceModeShowFailureMessage(_ text: String) async {
        await window.value?.showVoiceMessage(text, isFailure: true)
    }

    // MARK: Lifecycle

    func voiceModeDidStart() async {}

    func voiceModeDidStop() async {
        // Nothing is spoken for this window any more.
        sink.update(.speaking(false))
    }

    // MARK: Live voice

    /// Whether this window's current session uses live voice.
    func voiceModeUsesRealtimeModel() async -> Bool {
        if let modelStub { return modelStub.isLive }
        return await window.value?.usesRealtimeVoiceModel() ?? false
    }

    /// Attaches live voice through this window's current session.
    func voiceModeAttachRealtimeVoice() async throws -> RealtimeVoiceLink? {
        if modelStub != nil {
            stubbedAttachRequests += 1
            return nil
        }
        return try await window.value?.attachRealtimeVoice()
    }

    /// The model of this window's current session.
    func voiceModeModelIdentifier() async -> String? {
        if let modelStub { return modelStub.identifier }
        return await window.value?.voiceModelIdentifier()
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
