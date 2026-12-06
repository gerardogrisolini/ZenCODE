//
//  ZenAppVoice.swift
//  ZenApp
//
//  The app's voice mode: one `VoiceModeSession` for the whole app (one
//  microphone), owned by the runtime and pointed at the active window, and
//  the app's serialized voice context, where everything voice mode is handed
//  runs one at a time, in order. Each window is a `VoiceModeSessionHost`
//  (`ZenWindowVoiceHost`). Transient: nothing of it is persisted.
//

import Foundation
import Synchronization
import ZenCODECore

/// One request of the app's serialized voice context (``ZenAppVoice``).
enum ZenVoiceRequest: Sendable {
    // From the voice controller, through a window's host.

    /// A recognized utterance the host took from its draft or the dialogue
    /// awaits.
    case utterance(String, host: ZenWindowVoiceHost)
    /// The controller started or stopped reading aloud.
    case speakingChanged(Bool)
    /// A spoken live-chat question waited too long for its answer.
    case answerDeadline(UUID)

    // From a window.

    /// New messages of the room the window shows.
    case sharedChatMessages([AgentSharedChat.Message], host: ZenWindowVoiceHost)
    /// A turn of the window started: its own, a coordinator turn, or one
    /// adopted from Telegram.
    case turnStarted(host: ZenWindowVoiceHost)
    /// The text the main agent wrote before a tool call of the window's
    /// turn.
    case commentary(String, host: ZenWindowVoiceHost)
    /// The comment a delegated agent wrote before a tool call, while its tab
    /// was the one the window showed: `generation` is the tab source's when
    /// it was presented (``ZenVoiceTabSource``), so a request that a later
    /// change of the tab made stale is dropped, also one that went back to
    /// the same tab.
    case subAgentCommentary(ZenSubAgentCommentary, generation: UInt64, host: ZenWindowVoiceHost)
    /// The window's turn ended, with the answer to read (`nil` when it
    /// failed or was stopped).
    case turnEnded(finalAnswer: String?, host: ZenWindowVoiceHost)
    /// What the window shows changed: another sub-agent tab or the
    /// conversation was selected, a tab closed, the session was replaced, or
    /// the window closed. A reading of the previous source stops.
    case sourceDidChange(host: ZenWindowVoiceHost)
    /// Esc in the window, while voice reads or a line runs.
    case interruptPlayback(host: ZenWindowVoiceHost)
    /// An edit of a window's draft ended the dictation it showed, through
    /// `id`: the controller's id, whichever window showed it.
    case dictationEnded(through: UInt64)
    /// The window shows another session: its room is observed from `since`.
    case targetDidChange(since: Date, host: ZenWindowVoiceHost)
    /// The model of the session the window runs was loaded again, or the
    /// window runs another session: the model decides how voice mode runs
    /// (live voice, else dictation), as in the terminal. Followed only while
    /// the window is the active one.
    case followModel(host: ZenWindowVoiceHost)

    // From the runtime.

    /// The window became the active one; `nil` when no window is.
    case activate(ZenWindowVoiceHost?)
    /// The window closed; `fallback` is the most recent active window left.
    case windowClosed(ZenWindowVoiceHost, fallback: ZenWindowVoiceHost?)
    /// A `/voice` line the window runs: the window becomes the active one
    /// first.
    case command(String, host: ZenWindowVoiceHost)
    /// The runtime shuts down: voice mode stops and the context ends.
    case shutdown
    /// Nothing: done once every request before it was handled, for tests.
    case flush
}

/// What the app's voice context tells the main actor, in order.
enum ZenVoiceUpdate: Sendable {
    /// The controller started (`true`) or stopped reading aloud, as it
    /// reported it, before the session hears of it.
    case speaking(Bool)
    /// The window voice mode follows now; `nil` when none.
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

/// The app's voice mode, one per runtime: one ``VoiceModeSession`` (one
/// microphone) for every window, pointed at the active one, and the
/// serialized context where everything handed to the session runs, one
/// request at a time, in the order the requests were posted
/// (``ZenVoiceRequestSink``): the controller's deliveries from every window,
/// the windows' turns, comments, room messages, Esc, and the edits that end a
/// dictation, the switches of the active window, and the `/voice` lines.
///
/// Everything follows the active window: dictation, the answers and comments
/// read aloud, the live-chat announcements, and the per-turn instruction
/// (``ZenWindowVoiceHost/turnInstruction()``). What another window reports is
/// dropped, except a recognized utterance it already took from its draft,
/// which goes back there as ordinary text.
///
/// The model of the active window decides how voice mode runs, as in the
/// terminal: a window reports a model preload, or that it runs another
/// session, and voice follows its model while it is the active one
/// (``ZenVoiceRequest/followModel(host:)``). Pointing voice at another window
/// follows that window's model too, whichever window it leaves
/// (``VoiceModeSession/setHost(_:announcingMessagesSince:followingSessionModel:)``):
/// a window on a live model starts live voice as it becomes the active one,
/// whether its model was loaded before or after. Voice mode switched off with
/// `/voice off`, or stopped by itself, stays off for every window until
/// `/voice on` or a window with another live model, as in the terminal.
///
/// What is read in a window depends on what it shows (``ZenVoiceTabSource``).
/// With the conversation shown, the comments and the final answers of the
/// coordinator are read. With a sub-agent tab shown, the comments of that
/// agent are read as it writes them, whatever the coordinator's turn does,
/// and the coordinator's are not (the turn is still counted, and the
/// live-chat dialogue goes on); nothing is read again once the conversation
/// is shown again. A change of what the window shows stops the reading, as
/// Esc does, and drops the requests the change made stale.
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
    /// The highest dictation an edit or a switch of the active window ended:
    /// the window that takes voice mode over ignores it and every older
    /// one, since their previews may still be on their way
    /// (``ZenWindowVoiceHost/voiceModeDidStart()``). Raised before voice
    /// forgets the dictation, so a switch asked after the edit already
    /// sees it. Back to 0 when a `/voice` line runs while voice mode is off,
    /// since the controller it may start numbers its dictations from 1
    /// again; a `/voice on` that finds voice mode on keeps it.
    private(set) var dictationFloor: UInt64 = 0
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

    /// The window voice mode follows now, or `nil`.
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
        case let .utterance(text, host):
            if isActive(host) {
                // A window never ends because of an utterance.
                _ = await session.handleUtterance(text)
            } else {
                // Taken from the draft of a window that is no longer the
                // active one: the words go back there as ordinary text,
                // unsent, like a dictation the switch ended.
                await host.restoreUtterance(text)
            }
        case let .speakingChanged(isSpeaking):
            // The controller's, whichever window reported it.
            await session.speakingChanged(isSpeaking)
        case let .answerDeadline(token):
            await session.answerDeadlineElapsed(token)
        case let .sharedChatMessages(messages, host):
            guard isActive(host) else { return }
            await session.handleSharedChatMessages(messages)
        case let .turnStarted(host):
            host.runningTurns += 1
        case let .commentary(text, host):
            // With a sub-agent tab shown the coordinator is not read: its
            // comment stays on screen only.
            guard isActive(host), !host.tabSource.isDetailSelected else { return }
            await session.speakCommentary(text, duringTurn: host.isTurnRunning)
        case let .subAgentCommentary(commentary, generation, host):
            // Stale once what the window shows changed since it was
            // presented, even if it shows the same tab again. The agent works
            // by itself: its comment is read whether or not a turn of the
            // coordinator runs.
            guard isActive(host), host.tabSource.admits(generation: generation) else { return }
            await session.speakCommentary(commentary.text, duringTurn: true)
        case let .turnEnded(finalAnswer, host):
            host.runningTurns = max(0, host.runningTurns - 1)
            guard isActive(host) else { return }
            // The turn ends either way, and the live-chat dialogue goes on;
            // only the answer is not read while a sub-agent tab is shown, and
            // not later either.
            let answer = host.tabSource.isDetailSelected ? nil : finalAnswer
            await session.turnDidEnd(finalAnswer: answer)
        case let .sourceDidChange(host):
            // The reading of the source the window showed before is obsolete:
            // it stops as after Esc, whatever it was. What comes after is not
            // touched: the announcements of the room still come as they did.
            guard isActive(host) else { return }
            await session.interruptPlayback()
        case let .interruptPlayback(host):
            guard isActive(host) else { return }
            await session.interruptPlayback()
        case let .dictationEnded(id):
            endDictation(through: id)
        case let .targetDidChange(since, host):
            guard isActive(host) else { return }
            await session.targetDidChange(announcingMessagesSince: since)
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
            // The line decides on voice mode itself: the switch does not
            // follow the window's model first, which would start a live voice
            // that `/voice off` stops at once.
            await activate(host, followingModel: false)
            if !session.state.isOn {
                // No controller runs: the one the line may start numbers
                // its dictations from 1.
                dictationFloor = 0
            }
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

    /// Points voice mode at `host`. The dictation the previous window shows
    /// is first turned into ordinary text of its draft, and voice forgets
    /// it; only then does the session move, with the semantics of a new
    /// target (the reading stops, the live-chat question and the queued
    /// announcements are dropped), so the previous window has no preview
    /// left to remove. The model of the new window is followed, whatever the
    /// previous window ran (live voice starts on a live model, unless voice
    /// mode was switched off on it), unless `followingModel` is `false`.
    private func activate(_ host: ZenWindowVoiceHost?, followingModel: Bool = true) async {
        let previous = activeHost
        guard previous !== host else { return }
        if let previous, let id = await previous.endDictationForSwitch() {
            endDictation(through: id)
        }
        await session.setHost(host, followingSessionModel: followingModel)
        sink.update(.activeWindow(host?.windowID))
    }

    /// A window ended the dictation it showed, through `id`: no window takes
    /// its previews any more, then voice forgets it.
    private func endDictation(through id: UInt64) {
        dictationFloor = max(dictationFloor, id)
        session.dictationEnded(through: id)
    }
}

/// A window as the host of the app's voice session. The window holds it
/// (the session holds it weakly) and it holds the window weakly. Its texts
/// become message rows, dictation goes to and from the window's draft
/// (``ZenWindowSession/draft``), and the controller's deliveries go into the
/// app's voice context (``ZenAppVoice``), never waiting.
@ChatSessionActor
final class ZenWindowVoiceHost: VoiceModeSessionHost {
    nonisolated let windowID: UUID
    nonisolated let window = ZenWeakWindow()
    nonisolated let sink: ZenVoiceRequestSink
    /// What the window shows, for what voice reads: written by the window,
    /// read by the chat actor and the voice context.
    nonisolated let tabSource = ZenVoiceTabSource()
    private weak var voice: ZenAppVoice?
    /// The turns of the window that run, as the voice context last heard
    /// (``ZenVoiceRequest/turnStarted(host:)``): a comment is read only
    /// while one does.
    var runningTurns = 0

    var isTurnRunning: Bool {
        runningTurns > 0
    }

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

    /// Sets ``modelStub`` from outside the voice context, for tests.
    func setModelStub(_ stub: ModelStub?) {
        modelStub = stub
    }

    nonisolated init(windowID: UUID, voice: ZenAppVoice) {
        self.windowID = windowID
        self.sink = voice.sink
        self.voice = voice
    }

    /// Posts `request` into the app's voice context, without waiting.
    nonisolated func post(_ request: ZenVoiceRequest) {
        sink.post(request)
    }

    /// Offers the comment a delegated agent wrote before a tool call to the
    /// app's voice context, without waiting, stamped with what the window
    /// shows now. Nothing is posted unless the agent's tab, in the
    /// incarnation the comment was written in, is the one shown.
    nonisolated func postSubAgentCommentary(_ commentary: ZenSubAgentCommentary) {
        guard let generation = tabSource.generation(admitting: commentary) else { return }
        post(.subAgentCommentary(commentary, generation: generation, host: self))
    }

    /// The instruction that goes out with a prompt of the window: voice
    /// mode's while it listens and the window is the active one, else `nil`.
    /// Asked for every request.
    func turnInstruction() async -> String? {
        guard let voice, voice.session.host === self else { return nil }
        return await voice.session.turnInstruction()
    }

    /// Turns the dictation the window shows into ordinary text; its id.
    func endDictationForSwitch() async -> UInt64? {
        await window.value?.endVoiceDictationForSwitch()
    }

    /// Puts `text`, an utterance taken from the window's draft, back there.
    func restoreUtterance(_ text: String) async {
        await window.value?.restoreVoiceUtterance(text)
    }

    // MARK: Texts

    func voiceModeShowSystemMessage(_ text: String) async {
        await window.value?.showVoiceMessage(text, isFailure: false)
    }

    func voiceModeShowFailureMessage(_ text: String) async {
        await window.value?.showVoiceMessage(text, isFailure: true)
    }

    // MARK: Lifecycle

    func voiceModeDidStart() async {
        await window.value?.voiceModeDidStart(ignoringDictationsThrough: voice?.dictationFloor ?? 0)
    }

    func voiceModeDidStop() async {
        // Nothing is read for this window any more.
        sink.update(.speaking(false))
        await window.value?.voiceModeDidStop()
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

    // MARK: Dictation

    func voiceModeSubmitDictation(_ input: VoiceModeDictatedInput) async -> Bool {
        await window.value?.submitVoiceDictation(input)
        // A dictation never closes the window.
        return true
    }

    // MARK: Shared chat

    func voiceModeSharedChatParticipants() async -> [AgentSharedChat.Participant] {
        await window.value?.voiceSharedChatParticipants() ?? []
    }

    func voiceModeIsSharedChatMessageUnread(_ id: UUID) async -> Bool {
        await window.value?.isSharedChatMessageUnread(id) ?? true
    }

    func voiceModeMarkSharedChatMessageRead(_ id: UUID) async {
        await window.value?.markSharedChatMessageRead(id)
    }

    func voiceModeAdmitsInput() async -> Bool {
        await window.value?.admitsVoiceInput() ?? false
    }

    func voiceModeIsActiveSharedChatDestination(_ destination: AgentSharedChat.Destination) async -> Bool {
        await window.value?.isActiveSharedChatDestination(destination) ?? false
    }

    func voiceModeSendSharedChatMessage(_ text: String, to destination: AgentSharedChat.Destination) async -> Bool {
        await window.value?.sendVoiceSharedChatMessage(text, to: destination) ?? false
    }

    // MARK: From the controller's context

    nonisolated func voiceModeDictationChanged(id: UInt64, text: String) async {
        // Straight to the draft, not through the voice context: a preview
        // must reach the draft before the send that takes it, and it is
        // reported from inside `/voice pause` and `/voice off`, which the
        // context itself awaits.
        await window.value?.showVoiceDictation(id: id, text: text)
    }

    nonisolated func voiceModeTakeDictation(id: UInt64, text: String) async -> String? {
        await window.value?.takeVoiceDictation(id: id, text: text)
    }

    nonisolated func voiceModeDeliverUtterance(_ text: String) async {
        sink.post(.utterance(text, host: self))
    }

    nonisolated func voiceModeDeliverSpeakingChanged(_ isSpeaking: Bool) async {
        // Shown at once (Esc stops a reading), then handed to the session in
        // order; neither waits.
        sink.update(.speaking(isSpeaking))
        sink.post(.speakingChanged(isSpeaking))
    }

    nonisolated func voiceModeDeliverAnswerDeadline(_ token: UUID) async {
        sink.post(.answerDeadline(token))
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
