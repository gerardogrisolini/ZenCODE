//
//  VoiceModeSession.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The coordinator of live voice, the same in every channel: the `/voice`
//  command, the controller's lifetime, and following the session model. One
//  session serves one microphone: the terminal runs one for its chat, a host
//  app one for all its windows, pointed at the active one (`setHost`). What
//  only a channel can do (its texts, its model, its serialized context) is
//  behind `VoiceModeSessionHost`. Transient: nothing of it is persisted.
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
/// A live voice that stays quiet pauses itself after 5 minutes (see
/// ``VoiceModeCallbacks/autoPaused``): live voice stays on, only the audio is
/// suspended, and the conversation, its tools and the agents it started run
/// on. ``resume()``, `/voice resume` or a bare `/voice` listens again.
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

    static let offMessage = "ZenCODE: voice mode is off. Run /voice on to start it.\n"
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

    private let makeRealtimeController: RealtimeControllerFactory
    var makeTextToSpeechController: @Sendable (VoiceModeCallbacks) -> VoiceModeControllerCreation = TextToSpeechController.creation
    nonisolated let relay = VoiceModeSessionRelay()
    private var stateStreams: [UUID: AsyncStream<VoiceModeSessionState>.Continuation] = [:]
    /// What the session knows of its current controller; ``state`` is
    /// computed from it (see `publishState()`).
    var facts = ControllerFacts()
    /// Advanced for every controller `/voice on` creates; its callbacks
    /// carry it, so what a replaced controller still reports is ignored.
    private var controllerGeneration: UInt64 = 0
    /// Serializes model following and coalesces requests that arrive while it runs.
    private var isFollowingSessionModel = false
    private var pendingFollowSessionChanged: Bool?
    /// The start of the last controller `/voice on` created, awaited by the
    /// tests.
    private(set) var controllerStart: Task<Void, Never>?
    /// Live voice is off against the host's own wish to run it: the user ran
    /// `/voice off`, or the controller stopped on its own. Following the model
    /// starts nothing while it stands; `/voice on` and another live model end
    /// it.
    private var optOut: OptOut?
    /// The model of the host as the session last read it, which an opt-out
    /// remembers when the controller stops on its own.
    private var lastModelIdentifier: String?

    /// What an opt-out remembers: the model live voice was off on.
    private struct OptOut {
        let modelIdentifier: String?
    }

    /// Whether live voice was switched off, or stopped by itself, and
    /// following the model starts it no more until `/voice on` or another live
    /// model.
    var isOptedOut: Bool {
        optOut != nil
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
    /// voice runs on the model of the host it was started for, so a running
    /// controller always stops before the switch, and the previous host is
    /// told ``VoiceModeSessionHost/voiceModeDidStop()``. The new host then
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
        let usesRealtime = await host?.voiceModeUsesRealtimeModel() == true
        let modelIdentifier = await host?.voiceModeModelIdentifier()
        // A controller that stopped on its own is noticed here, and opts out
        // on the model it ran on: `lastModelIdentifier` still names that one.
        let active = await activeController()
        lastModelIdentifier = modelIdentifier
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

    /// `failed` stopped on its own: live voice is off, as after ``stop()``,
    /// but the controller is not stopped again, since a failed one already
    /// released what it held. Callers race here (the start, the failure
    /// callback, the commands): only the first one that finds `failed` still
    /// current tears down, and it forgets the controller before its first
    /// suspension, so the host hears
    /// ``VoiceModeSessionHost/voiceModeDidStop()`` once for it. Nobody asked
    /// for that: it is an opt-out like `/voice off`, so following the model
    /// does not start live voice again by itself.
    private func controllerDidFail(_ failed: any VoiceModeController) async {
        guard controller === failed else { return }
        controller = nil
        facts = ControllerFacts()
        if !(failed is TextToSpeechController) {
            optOut = OptOut(modelIdentifier: lastModelIdentifier)
        }
        publishState()
        await host?.voiceModeDidStop()
    }

    /// The `start()` of controller `generation` returned. A start that
    /// failed turns live voice off; one that listens ends `isStarting`,
    /// unless the controller last reported that it does not hear the
    /// microphone yet.
    private func controllerDidStart(generation: UInt64) async {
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
    /// state is paused from now on, as after `/voice pause`, and `message` says
    /// why. Live voice stays on and nothing else is touched: the host, the
    /// turn in progress and the agents keep running, and `/voice resume` (see
    /// ``resume()``) listens again. A report of a replaced or stopped
    /// controller, or of one that was resumed meanwhile, changes nothing.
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

    /// Queues a completed assistant block (intermediate or final). Live models supply their own audio.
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

    // MARK: Command

    /// The `/voice` subcommand of `line`.
    package nonisolated static func commandAction(for line: String) -> VoiceModeCommandAction {
        VoiceModeCommandAction(argument: ChatCommandRegistry.arguments(from: line, commandPrefix: "/voice"))
    }

    /// Runs `line`, the whole `/voice [on|off|pause|resume]` command; bare
    /// `/voice` pauses a listening live voice and resumes a paused one. The
    /// outcome is shown through the host, with the terminal's texts.
    /// `/voice off` is remembered: following the model starts live voice
    /// again only after `/voice on`, or on another live model (see
    /// ``followSessionModel(sessionChanged:)``). On other models `/voice on`
    /// enables text-to-speech without changing the live voice opt-out.
    public func handleCommand(_ line: String) async {
        switch Self.commandAction(for: line) {
        case .turnOn:
            await turnOn(requestedByUser: true)
        case .turnOff:
            await turnOff()
        case .pause:
            await setPaused(true)
        case .resume:
            await resume()
        case .togglePause:
            guard let controller = await activeController() else {
                await showOffMessage()
                return
            }
            await setPaused(!(await controller.isPaused))
        case .usage:
            await showSystemMessage(VoiceModeCommandAction.usageMessage)
        }
    }

    /// Following a model can start live voice, but never text-to-speech.
    private func turnOn(requestedByUser: Bool) async {
        if let controller = await activeController() {
            let state = await controller.isPaused ? " (paused). /voice resume resumes it" : ""
            await showSystemMessage("Voice: already on\(state).\n")
            return
        }
        guard let host else { return }
        let usesRealtime = await host.voiceModeUsesRealtimeModel()
        if usesRealtime {
            if requestedByUser { optOut = nil }
            guard optOut == nil else { return }
            lastModelIdentifier = await host.voiceModeModelIdentifier()
        } else if !requestedByUser {
            return
        }
        // A failed controller is replaced.
        await stop()
        controllerGeneration &+= 1
        let generation = controllerGeneration
        let callbacks = makeCallbacks(generation: generation)
        let creation = usesRealtime
            ? await liveVoiceCreation(host: host, callbacks: callbacks)
            : makeTextToSpeechController(callbacks)
        let controller: any VoiceModeController
        switch creation {
        case let .ready(ready):
            controller = ready
        case let .unavailable(message):
            await showFailureMessage(message)
            return
        }
        // The user switched live voice off while the controller was created.
        if !requestedByUser, optOut != nil {
            await controller.stop()
            return
        }
        self.controller = controller
        // On, and starting until `start()` returns.
        facts = ControllerFacts(isStartPending: usesRealtime)
        publishState()
        await self.host?.voiceModeDidStart()
        // Starting may wait on the system permission prompts or on the
        // provider connection; never hold the channel on it. The controller
        // reports when it listens.
        controllerStart = Task(name: "ZenCODE.voice-start") { [weak self] in
            await controller.start()
            await self?.controllerDidStart(generation: generation)
        }
    }

    /// The controller of a live voice model: the host attaches the link of the
    /// provider first, since a live voice controller runs on it. A model whose
    /// host attaches no link, and a link that cannot be attached, are failures
    /// of `/voice on`; so is a link the factory has no controller for, which is
    /// then closed.
    private func liveVoiceCreation(
        host: any VoiceModeSessionHost,
        callbacks: VoiceModeCallbacks
    ) async -> VoiceModeControllerCreation {
        let link: RealtimeVoiceLink
        do {
            guard let attached = try await host.voiceModeAttachRealtimeVoice() else {
                return .unavailable(Self.liveVoiceFailure(reason: Self.liveVoiceUnsupportedReason))
            }
            link = attached
        } catch {
            return .unavailable(Self.liveVoiceFailure(reason: error.localizedDescription))
        }
        let creation = makeRealtimeController(link, callbacks)
        if case .unavailable = creation {
            await link.close()
        }
        return creation
    }

    /// What `/voice on` shows when the live voice of the selected model cannot
    /// start.
    static func liveVoiceFailure(reason: String) -> String {
        "\(liveVoiceFailurePrefix)\(reason)\n"
    }

    /// `/voice off`: stops live voice and remembers it, on the model the host
    /// runs now, so that following the model does not start it again. Also
    /// when live voice was off already, e.g. stopped by itself.
    private func turnOff() async {
        let wasOn = await activeController() != nil
        if await host?.voiceModeUsesRealtimeModel() == true {
            let modelIdentifier = await host?.voiceModeModelIdentifier()
            optOut = OptOut(modelIdentifier: modelIdentifier)
            lastModelIdentifier = modelIdentifier
        }
        await stop()
        await showSystemMessage(wasOn ? "Voice: off.\n" : "Voice: already off.\n")
    }

    /// Resumes a paused live voice on command, whether it was paused with
    /// `/voice pause` or paused itself after a long inactivity: the controller
    /// listens and hears the provider again, and the host is shown the result
    /// like for `/voice resume`, which runs this. Live voice that is off is
    /// not started: that is `/voice on`.
    public func resume() async {
        await setPaused(false)
    }

    private func setPaused(_ paused: Bool) async {
        guard let controller = await activeController() else {
            await showOffMessage()
            return
        }
        let changed = await controller.setPaused(paused)
        if self.controller === controller {
            facts.isPaused = paused
            publishState()
        }
        switch (paused, changed) {
        case (true, true):
            await showSystemMessage("Voice: paused; not listening or reading answers aloud. /voice resumes it.\n")
        case (true, false):
            await showSystemMessage("Voice: already paused.\n")
        case (false, true):
            await showSystemMessage("Voice: resumed.\n")
        case (false, false):
            await showSystemMessage(state.isTextToSpeech ? "Voice: already on.\n" : "Voice: already listening.\n")
        }
    }

    /// Stops live voice, without a message: the controller is stopped and the
    /// host told ``VoiceModeSessionHost/voiceModeDidStop()``. `/voice on`
    /// starts it again.
    public func stop() async {
        guard let controller else {
            return
        }
        self.controller = nil
        facts = ControllerFacts()
        publishState()
        await controller.stop()
        await host?.voiceModeDidStop()
    }

    /// Forgets the controller without awaiting anything, and returns it for
    /// the caller to stop: the synchronous fallback of a channel's teardown.
    package func detachController() -> (any VoiceModeController)? {
        let controller = self.controller
        self.controller = nil
        facts = ControllerFacts()
        publishState()
        return controller
    }

    // MARK: Callbacks

    /// The callbacks of controller `generation`: its texts and whether it
    /// listens are handled on the chat actor, the spoken answer goes straight
    /// to the current host's `nonisolated` requirement, never through the
    /// chat actor.
    private func makeCallbacks(generation: UInt64) -> VoiceModeCallbacks {
        let relay = relay
        return VoiceModeCallbacks(
            systemMessage: { [weak self] text in
                await self?.showSystemMessage(text)
            },
            failureMessage: { [weak self] text in
                await self?.showFailureMessage(text)
                // A failure may have stopped the controller: live voice is
                // then off.
                _ = await self?.activeController()
            },
            speakingChanged: { isSpeaking in
                await relay.host?.voiceModeDeliverSpeakingChanged(isSpeaking)
            },
            listeningChanged: { [weak self] isListening in
                await self?.listeningChanged(isListening, generation: generation)
            },
            autoPaused: { [weak self] message in
                await self?.controllerDidAutoPause(message, generation: generation)
            }
        )
    }

    private func showOffMessage() async {
        await showFailureMessage(Self.offMessage)
    }

    private func showSystemMessage(_ text: String) async {
        await host?.voiceModeShowSystemMessage(text)
    }

    private func showFailureMessage(_ text: String) async {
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
