//
//  VoiceModeSession.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The coordinator of live voice, the same in every channel: the `/voice`
//  and `/live` commands, the controller's lifetime, and following the session
//  model. One session serves one microphone: the terminal runs one for its
//  chat, a host app one for all its windows, pointed at the active one
//  (`setHost`). What only a channel can do (its texts, its model, its
//  serialized context) is behind `VoiceModeSessionHost`. Transient: nothing of
//  it is persisted.
//

import Foundation
import Synchronization

/// Live voice for a channel (see `Docs/voice.md`): on a model that runs on a
/// live voice provider (see
/// ``VoiceModeSessionHost/voiceModeUsesRealtimeModel()``) the provider hears
/// the microphone and speaks its answers, and the session follows the model
/// with ``followSessionModel()``. Following starts live voice by itself, but
/// never against the user: `/voice off`, or live voice that stopped on its own
/// (an error), is remembered, and the microphone stays off until `/voice on`
/// or until the host selects another live model. With any other model
/// `/voice on` enables local text-to-speech for assistant messages, without a microphone.
///
/// A live voice that stays quiet pauses itself after the live model's
/// inactivity pause, 5 minutes unless its settings choose another or none (see
/// ``VoiceModeCallbacks/autoPaused``): live voice stays on, only the audio is
/// suspended, and the conversation, its tools and the agents it started run
/// on. ``resume()``, `/voice resume` or a bare `/voice` listens again.
///
/// `/live` is a call with GPT-Live about the chat session of the host
/// (``VoiceModeSessionHost/voiceModeChatSession()``), whose model keeps working
/// in the chat: it starts on command only, on any model that is not live, and
/// it follows the session the host shows. `/voice` and `/live` are never on
/// together, and one starts only once the other released the microphone.
///
/// One session drives one controller, so an app runs one session for the
/// whole process (one microphone) and points it at the active window with
/// ``setHost(_:followingSessionModel:)``. Live voice is independent of the
/// agent and of the session the host shows, and it is never persisted.
///
/// Every call runs on the chat actor. The host hands
/// ``speakingChanged(_:)`` back from its serialized context, in the order the
/// events happened. The session never waits there for room in a queue: what
/// the controller reports reaches the host through its `nonisolated`
/// requirement.
@ChatSessionActor
public final class VoiceModeSession {
    /// Builds the controller of a live voice model: the link the host attached
    /// and the session's callbacks. `/voice on` closes the link when the
    /// factory has no controller for it.
    public typealias RealtimeControllerFactory = @Sendable (RealtimeVoiceLink, VoiceModeCallbacks) -> VoiceModeControllerCreation

    /// For hosts that restrict `/voice` to live models.
    public nonisolated static let liveModelRequiredMessage = "ZenCODE: /voice needs a live voice model. Select one with /models: live voice then starts by itself.\n"
    /// What `/voice on` shows when the live voice of the selected model cannot
    /// start, before the reason.
    static let liveVoiceFailurePrefix = "ZenCODE: live voice could not start: "
    /// Why a live model has no live voice: the host attached no link.
    static let liveVoiceUnsupportedReason = "the selected model does not support live voice."
    /// Shown when the selected model stops being a live one while live voice
    /// runs.
    static let liveVoiceStoppedMessage = "Voice: live voice stopped; the selected model is not a live model.\n"

    /// What the session does now; every change is also delivered by
    /// ``stateUpdates()``.
    public private(set) var state = VoiceModeSessionState.off

    let makeRealtimeController: RealtimeControllerFactory
    var makeTextToSpeechController: @Sendable (VoiceModeCallbacks) -> VoiceModeControllerCreation = TextToSpeechController.creation
    /// Builds the controller of a live call about a chat session, which makes its
    /// requests with the submission it is given.
    var makeLiveCallController: @Sendable (
        ChatSessionController, @escaping LiveCallController.RequestSubmission, VoiceModeCallbacks
    ) -> VoiceModeControllerCreation = LiveCallController.creation(session:submitRequest:callbacks:)
    nonisolated let relay = VoiceModeSessionRelay()
    private var stateStreams: [UUID: AsyncStream<VoiceModeSessionState>.Continuation] = [:]
    /// What the session knows of its current controller; ``state`` is
    /// computed from it (see `publishState()`).
    var facts = ControllerFacts()
    /// Advanced for every controller the session creates; its callbacks
    /// carry it, so what a replaced controller still reports is ignored.
    private var lastGeneration: UInt64 = 0
    /// The generation of the last controller that ran; `nil` once it was
    /// stopped, unlike one that failed, which may still have to tell why.
    var controllerGeneration: UInt64?
    /// The release of the microphone by the last controller that ended, in
    /// progress or over.
    private var releasing: Task<Void, Never>?
    /// The live call that waits for the microphone to start; whoever changes
    /// it calls that start off.
    var pendingLiveCall: UInt64?
    /// The session the last live call is about.
    weak var liveCallSession: ChatSessionController?
    /// Serializes model following and coalesces requests that arrive while it runs.
    private var isFollowingSessionModel = false
    private var pendingFollowSessionChanged: Bool?
    /// The start of the last controller the session created, awaited by the
    /// tests.
    var controllerStart: Task<Void, Never>?
    /// Live voice is off against the host's own wish to run it: the user ran
    /// `/voice off`, or the controller stopped on its own. Following the model
    /// starts nothing while it stands; `/voice on` and another live model end
    /// it.
    var optOut: OptOut?
    /// The model of the host as the session last read it, which an opt-out
    /// remembers when the controller stops on its own.
    var lastModelIdentifier: String?

    /// What an opt-out remembers: the model live voice was off on.
    struct OptOut {
        let modelIdentifier: String?
    }

    /// A session that runs this platform's live voice controller (see
    /// `RealtimeVoiceModeController`).
    public nonisolated convenience init() {
        self.init(makeRealtimeController: { link, callbacks in
            RealtimeVoiceModeController.creation(link: link, callbacks: callbacks)
        })
    }

    /// A session whose `/voice on` creates its controller with
    /// `makeRealtimeController`, on the link the host attaches for its live
    /// model, e.g. a test controller that records nothing and asks for no
    /// permission.
    public nonisolated init(makeRealtimeController: @escaping RealtimeControllerFactory) {
        self.makeRealtimeController = makeRealtimeController
    }

    /// A released session ends the streams of its state.
    deinit {
        for continuation in stateStreams.values {
            continuation.finish()
        }
    }

    // MARK: Host

    /// The channel the session speaks for, held weakly.
    public var host: (any VoiceModeSessionHost)? {
        relay.host
    }

    /// Points the session at `host`, e.g. the window that became active. Live
    /// voice runs on the model of the host it was started for, and a live call
    /// is about the session of that host, so a running controller always stops
    /// before the switch, and the previous host is told
    /// ``VoiceModeSessionHost/voiceModeDidStop()``. The new host then
    /// follows its own model (see ``followSessionModel()``): a live model
    /// starts live voice, unless the user switched it off (or it stopped by
    /// itself) on that model, and any other model starts nothing. A channel
    /// that decides on live voice right after the switch (a `/voice` line)
    /// passes `followingSessionModel: false`, so the switch does not start
    /// live voice only to stop it. Nothing happens when `host` is already the
    /// session's host.
    public func setHost(
        _ host: (any VoiceModeSessionHost)?,
        followingSessionModel: Bool = true
    ) async {
        let previous = relay.host
        guard previous !== host else { return }
        // A controller that stopped on its own meanwhile is noticed before
        // the switch, as an opt-out on the model it ran on.
        _ = await activeController()
        // A live voice controller belongs to the provider of the model the
        // previous host selected: it stops with it, and the previous host
        // hears it.
        await stop()
        relay.host = host
        if host != nil, followingSessionModel {
            await followSessionModel()
        }
    }

    /// Follows the model of the session's host: live voice runs while a live
    /// model is selected and stops when the model is no longer live. The
    /// channel calls it when the model changes, also while live voice is off.
    /// A live model starts live voice; live voice that already runs on a live
    /// model is left alone, unless `sessionChanged` replaces it with one
    /// attached to the new session; any other model starts nothing. Calls
    /// arriving while another runs are coalesced and followed afterwards, so
    /// two controllers never start.
    ///
    /// Live voice that is off because the user ran `/voice off`, or because its
    /// controller stopped on its own (an error), is not started again by
    /// following: not for a new session, a tool or agent change, a preload,
    /// nor a switch of host on the same model. That ends with `/voice on`, or
    /// when the host selects another live model, told apart by
    /// ``VoiceModeSessionHost/voiceModeModelIdentifier()``; a model without
    /// live voice in between starts nothing and does not end it.
    ///
    /// A live call ends when a live model is selected, and never because of
    /// another model, agent, or tool selection, nor of `sessionChanged`: it is
    /// opened again only when ``VoiceModeSessionHost/voiceModeChatSession()``
    /// is another session, and stays paused if it was. Its end is no opt-out.
    public func followSessionModel(sessionChanged: Bool = false) async {
        guard !isFollowingSessionModel else {
            pendingFollowSessionChanged = (pendingFollowSessionChanged ?? false) || sessionChanged
            return
        }
        isFollowingSessionModel = true
        defer { isFollowingSessionModel = false }
        var changed = sessionChanged
        while true {
            await followSessionModelOnce(sessionChanged: changed)
            guard let pending = pendingFollowSessionChanged else { return }
            pendingFollowSessionChanged = nil
            changed = pending
        }
    }

    private func followSessionModelOnce(sessionChanged: Bool) async {
        let usesRealtime = await followLiveCall()
        let modelIdentifier = await host?.voiceModeModelIdentifier()
        // A controller that stopped on its own is noticed here, and opts out
        // on the model it ran on: `lastModelIdentifier` still names that one.
        let active = await activeController()
        lastModelIdentifier = modelIdentifier
        guard !isRunning(.live) else { return }
        if active is TextToSpeechController {
            guard usesRealtime else {
                if sessionChanged { await interruptPlayback() }
                return
            }
            // Stop the reader before following the live model, respecting any live opt-out.
            await stop()
        }
        guard controller != nil else {
            // Live voice is off: a live model starts it, unless the user
            // switched it off, or it stopped by itself, on that very model.
            guard usesRealtime else { return }
            endOptOut(ifSelected: modelIdentifier)
            guard optOut == nil else { return }
            await turnOn(requestedByUser: false)
            return
        }
        guard !usesRealtime || sessionChanged else { return }
        await stop()
        if usesRealtime {
            await turnOn(requestedByUser: false)
        } else {
            await showSystemMessage(Self.liveVoiceStoppedMessage)
        }
    }

    /// Ends the opt-out when the host now selects a live model other than the
    /// one live voice was off on. A model that cannot be told apart never ends
    /// it.
    private func endOptOut(ifSelected modelIdentifier: String?) {
        guard let remembered = optOut?.modelIdentifier,
              let modelIdentifier,
              remembered != modelIdentifier else {
            return
        }
        optOut = nil
    }

    /// The host now shows another session or room (a new or loaded session,
    /// an observation that restarted): the spoken answer stops.
    public func targetDidChange() async {
        await interruptPlayback()
    }

    /// Installs the first host without the semantics of a new target, for a
    /// channel that creates its session with it.
    package func attachHost(_ host: any VoiceModeSessionHost) {
        relay.host = host
    }

    // MARK: State

    /// The state now, then each change, newest first: a slow reader skips
    /// the states it did not take yet. The stream ends when the session is
    /// released or the task reading it is cancelled.
    public func stateUpdates() -> AsyncStream<VoiceModeSessionState> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: VoiceModeSessionState.self,
            bufferingPolicy: .bufferingNewest(1)
        )
        continuation.yield(state)
        let token = UUID()
        stateStreams[token] = continuation
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            Task { @ChatSessionActor in
                self.stateStreams[token] = nil
            }
        }
        return stream
    }

    /// What the session knows of its current controller, reset whenever the
    /// controller changes. A controller installed without `/voice on` (the
    /// terminal's tests) is taken to listen.
    struct ControllerFacts {
        /// The controller is a live call, which `/live` controls.
        var isLiveCall = false
        var isPaused = false
        var isSpeaking = false
        /// `start()` has not returned yet.
        var isStartPending: Bool
        /// What the controller last reported through
        /// ``VoiceModeCallbacks/listeningChanged``; `nil` before it did.
        var listeningReport: Bool?

        init(isStartPending: Bool = false) {
            self.isStartPending = isStartPending
            self.listeningReport = nil
        }

        /// The controller does not hear the microphone: its start did not
        /// return yet, or it last reported that it does not.
        var isStarting: Bool {
            isStartPending || listeningReport == false
        }
    }

    /// The one place the state changes: computed from the controller and
    /// `facts`, so `isStarting` always agrees with the pause and the spoken
    /// answer. Every change reaches ``stateUpdates()``.
    func publishState() {
        var newState: VoiceModeSessionState
        if let controller {
            newState = VoiceModeSessionState(
                isOn: true,
                isPaused: facts.isPaused,
                isSpeaking: facts.isSpeaking,
                isStarting: !facts.isPaused && !facts.isSpeaking && facts.isStarting
            )
            newState.isTextToSpeech = controller is TextToSpeechController
            newState.isLiveCall = facts.isLiveCall
        } else {
            newState = .off
        }
        guard newState != state else { return }
        state = newState
        for continuation in stateStreams.values {
            continuation.yield(newState)
        }
    }

    // MARK: Controller

    /// The controller live voice runs, or `nil` while it is off. A controller
    /// that failed stays until the session notices it (see
    /// `activeController()`), which forgets it. Settable by the terminal's
    /// tests, which install a controller without starting it; such a
    /// controller is taken to listen.
    package var controller: (any VoiceModeController)? {
        get { relay.controller }
        set { relay.controller = newValue }
    }

    /// The running controller, or `nil` when live voice is off or its
    /// controller failed. Live voice is off once its controller failed on its
    /// own: only that is read from the controller, since the session itself
    /// pauses, resumes, starts and stops it, and `isActive` never comes back.
    /// A failed controller is forgotten (see `controllerDidFail(_:)`).
    package func activeController() async -> (any VoiceModeController)? {
        guard let controller else { return nil }
        guard await controller.isActive else {
            await controllerDidFail(controller)
            return nil
        }
        return controller
    }

    /// Whether the controller that runs, failed or not, is the one of `mode`.
    func isRunning(_ mode: VoiceModeCommand.Mode) -> Bool {
        controller != nil && facts.isLiveCall == (mode == .live)
    }

    /// The running controller when it is the one of `mode`.
    func activeController(of mode: VoiceModeCommand.Mode) async -> (any VoiceModeController)? {
        guard await activeController() != nil, isRunning(mode) else { return nil }
        return controller
    }

    /// A number for the callbacks of a controller about to be created.
    func newGeneration() -> UInt64 {
        lastGeneration &+= 1
        return lastGeneration
    }

    /// Stops the controller that runs, if any, and tells the host. Returns once
    /// it released the microphone, and so did the one before it.
    func endController() async {
        guard let controller else {
            await releasing?.value
            return
        }
        self.controller = nil
        controllerGeneration = nil
        facts = ControllerFacts()
        publishState()
        release(controller)
        await releasing?.value
        await host?.voiceModeDidStop()
    }

    /// Stops whatever runs, also what starts meanwhile. Nothing holds the
    /// microphone when it returns, so the caller may start a controller then,
    /// before it suspends.
    func freeMicrophone() async {
        var released: Task<Void, Never>?
        while controller != nil || released != releasing {
            released = releasing
            await endController()
        }
    }

    /// Stops `controller`, which the session already forgot. In a task of its
    /// own, which whoever starts next awaits, and which no cancellation of the
    /// caller cuts short.
    private func release(_ controller: any VoiceModeController) {
        releasing = Task(name: "ZenCODE.voice-stop") { [previous = releasing] in
            await controller.stop()
            await previous?.value
        }
    }

    /// `failed` stopped on its own: live voice is off, as after ``stop()``,
    /// but the controller is not stopped again, since a failed one already
    /// released what it held; only a live call may still be releasing it, and
    /// its `stop()` tells when it did. Callers race here (the start, the failure
    /// callback, the commands): only the first one that finds `failed` still
    /// current tears down, and it forgets the controller before its first
    /// suspension, so the host hears
    /// ``VoiceModeSessionHost/voiceModeDidStop()`` once for it. Nobody asked
    /// for that: it is an opt-out like `/voice off`, so following the model
    /// does not start live voice again by itself. The end of a live call is not,
    /// since no live model ran.
    private func controllerDidFail(_ failed: any VoiceModeController) async {
        guard controller === failed else { return }
        let wasLiveCall = facts.isLiveCall
        controller = nil
        facts = ControllerFacts()
        if wasLiveCall {
            release(failed)
        } else if !(failed is TextToSpeechController) {
            optOut = OptOut(modelIdentifier: lastModelIdentifier)
        }
        publishState()
        await host?.voiceModeDidStop()
    }

    /// The `start()` of controller `generation` returned. A start that
    /// failed turns live voice off; one that listens ends `isStarting`,
    /// unless the controller last reported that it does not hear the
    /// microphone yet.
    func controllerDidStart(generation: UInt64) async {
        guard await activeController() != nil,
              generation == controllerGeneration,
              controller != nil else {
            return
        }
        facts.isStartPending = false
        publishState()
    }

    /// Controller `generation` reported whether it hears the microphone; a
    /// report of a replaced or stopped controller changes nothing.
    private func listeningChanged(_ isListening: Bool, generation: UInt64) {
        guard generation == controllerGeneration, controller != nil else {
            return
        }
        facts.listeningReport = isListening
        publishState()
    }

    /// Controller `generation` paused itself, e.g. after a long inactivity: the
    /// state is paused from now on, as after `/voice pause` or `/live pause`,
    /// and `message` says why. Live voice stays on and nothing else is touched:
    /// the host, the turn in progress and the agents keep running, and
    /// `/voice resume` or `/live resume` (see ``resume()``) listens again. A
    /// report of a replaced or stopped controller, or of one that was resumed
    /// meanwhile, changes nothing.
    private func controllerDidAutoPause(_ message: String, generation: UInt64) async {
        guard generation == controllerGeneration,
              let controller,
              await controller.isPaused,
              // Rechecked after the suspension above: live voice may have been
              // stopped, replaced or paused by hand meanwhile.
              self.controller === controller,
              generation == controllerGeneration,
              !facts.isPaused else {
            return
        }
        facts.isPaused = true
        publishState()
        await showSystemMessage(message)
    }

    // MARK: Playback

    /// Queues a completed assistant block (intermediate or final) of `/voice`
    /// on a model that is not live. Live models supply their own audio, and
    /// nothing is read during a live call.
    public func readAnswerAloud(_ text: String) async {
        await (controller as? TextToSpeechController)?.read(text)
    }

    /// Stops the answer being spoken, e.g. after `Esc`.
    public func interruptPlayback() async {
        await controller?.interruptPlayback()
    }

    /// Stops the local reading of a model that is not live and drops the
    /// blocks queued after it, e.g. when a sub-agent detail that reads aloud
    /// closes or shows another agent. Voice stays on, and live voice is never
    /// interrupted.
    public func interruptReading() async {
        await (controller as? TextToSpeechController)?.interruptPlayback()
    }

    /// The controller reported that it started (`true`) or stopped
    /// (`false`) speaking an answer. A late report of a stopped controller
    /// changes nothing.
    public func speakingChanged(_ isSpeaking: Bool) async {
        guard controller != nil else { return }
        facts.isSpeaking = isSpeaking
        publishState()
    }

    // MARK: Callbacks

    /// The callbacks of controller `generation`: its texts and whether it
    /// listens are handled on the chat actor, the spoken answer goes straight
    /// to the current host's `nonisolated` requirement, never through the
    /// chat actor.
    ///
    /// A failure and a pause may be reported from a task the controller just
    /// cancelled: they are handled in a task of their own, so that neither the
    /// session nor the host stops halfway.
    func makeCallbacks(generation: UInt64, isLiveCall: Bool = false) -> VoiceModeCallbacks {
        let relay = relay
        return VoiceModeCallbacks(
            systemMessage: { [weak self] text in
                await self?.controllerDidReport(text, generation: isLiveCall ? generation : nil)
            },
            failureMessage: { [weak self] text in
                await Task(name: "ZenCODE.voice-failure") { [weak self] in
                    if isLiveCall {
                        await self?.liveCallDidFail(text, generation: generation)
                        return
                    }
                    await self?.showFailureMessage(text)
                    // A failure may have stopped the controller: live voice is
                    // then off.
                    _ = await self?.activeController()
                }.value
            },
            speakingChanged: { isSpeaking in
                await relay.host?.voiceModeDeliverSpeakingChanged(isSpeaking)
            },
            listeningChanged: { [weak self] isListening in
                await self?.listeningChanged(isListening, generation: generation)
            },
            autoPaused: { [weak self] message in
                await Task(name: "ZenCODE.voice-auto-pause") { [weak self] in
                    await self?.controllerDidAutoPause(message, generation: generation)
                }.value
            }
        )
    }

    /// Shows a notice of the controller; with a `generation`, only while that
    /// one runs.
    private func controllerDidReport(_ text: String, generation: UInt64?) async {
        guard generation == nil || generation == controllerGeneration else { return }
        await showSystemMessage(text)
    }

    func showOffMessage(of mode: VoiceModeCommand.Mode) async {
        await showFailureMessage("ZenCODE: \(mode.rawValue) mode is off. Run \(mode.command) on to start it.\n")
    }

    func showSystemMessage(_ text: String) async {
        await host?.voiceModeShowSystemMessage(text)
    }

    func showFailureMessage(_ text: String) async {
        await host?.voiceModeShowFailureMessage(text)
    }
}

/// The session's host and controller, readable from the controller's
/// callbacks without a hop to the chat actor, so the start or end of a spoken
/// answer reaches the host at once. The host is held weakly.
final class VoiceModeSessionRelay: Sendable {
    private struct Current {
        weak var host: (any VoiceModeSessionHost)?
        var controller: (any VoiceModeController)?
    }

    private let current = Mutex(Current())

    var host: (any VoiceModeSessionHost)? {
        get { current.withLock { $0.host } }
        set { current.withLock { $0.host = newValue } }
    }

    var controller: (any VoiceModeController)? {
        get { current.withLock { $0.controller } }
        set { current.withLock { $0.controller = newValue } }
    }
}
