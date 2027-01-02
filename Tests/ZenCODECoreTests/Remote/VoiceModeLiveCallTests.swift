//
//  VoiceModeLiveCallTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 02/01/27.
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

/// Environment credentials replace every account by design.
private var environmentProvidesNoCredentials: Bool {
    !ProjectSubscriptionSelectionStore.environmentProvidesCredentials(providerID: "chatgpt")
}

/// `/live` and `/voice` in the coordinator they share, on a host and on
/// controllers that only record: nothing opens a microphone, speaks, or reaches
/// the network.
struct VoiceModeLiveCallTests: SubscriptionCredentialFixtures {
    // MARK: - Commands

    @Test("Every form of the two commands has its mode and its action")
    func readsTheCommands() {
        let actions: [(argument: String, action: VoiceModeCommand.Action)] = [
            ("", .toggle), (" on", .turnOn), ("\tOFF ", .turnOff), (" pause", .pause), (" resume", .resume),
            (" on now", .usage)
        ]
        for mode in [VoiceModeCommand.Mode.voice, .live] {
            let name = mode == .voice ? "/voice" : "/live"
            for (argument, action) in actions {
                let command = VoiceModeCommand(line: name + argument)
                #expect(command?.mode == mode)
                #expect(command?.action == action)
            }
            let suggestions = ChannelCommandCompletion.argumentSuggestions(for: name, includingTerminalOnly: false)
            #expect(suggestions.count == 4)
            #expect(suggestions.allSatisfy { VoiceModeCommand(line: "\(name) \($0.command)")?.action != .usage })
        }
        #expect(VoiceModeCommand(line: "/lively") == nil)
    }

    @Test("The two commands answer alike, and only /live alone turns on what is off", arguments: ["voice", "live"])
    func runsEveryForm(name: String) async throws {
        try await ChatFixture.run { fixture in
            let bench = await Bench(session: try fixture.makeController())
            // `/voice` listens on a live model only.
            await bench.selectModel(isLive: name == "voice")
            let command = "/\(name)"
            let label = name == "voice" ? "Voice" : "Live"
            let off = "ZenCODE: \(name) mode is off. Run \(command) on to start it.\n"

            await bench.run("\(command) pause", command, "\(command) on")
            #expect(await bench.voice.state.isOn)
            #expect(await bench.voice.state.isLiveCall == (name == "live"))
            #expect(await bench.takeTexts() == (name == "voice" ? [off, off] : [off, "Live: already on.\n"]))

            await bench.run(command, "\(command) pause", "\(command) on")
            #expect(await bench.voice.state.isPaused)
            await bench.run(command, "\(command) resume", "\(command) now", "\(command) off", "\(command) off")
            #expect(await bench.voice.state == .off)
            #expect(await bench.takeTexts() == [
                "\(label): paused; not listening or reading answers aloud. \(command) resumes it.\n",
                "\(label): already paused.\n",
                "\(label): already on (paused). \(command) resume resumes it.\n",
                "\(label): resumed.\n",
                "\(label): already listening.\n",
                "Usage: \(command) [on|off|pause|resume]\n",
                "\(label): off.\n",
                "\(label): already off.\n"
            ])
        }
    }

    // MARK: - One microphone

    @Test("Each command controls its own mode, and turning one on waits for the other to release the microphone")
    func excludesEachOther() async throws {
        try await ChatFixture.run { fixture in
            let bench = await Bench(session: try fixture.makeController())
            let released = Gate()
            await bench.holdMicrophone(until: released)
            await bench.run("/voice on")
            #expect(await bench.voice.state.isTextToSpeech)
            await bench.run("/live off")
            #expect(await bench.voice.state.isTextToSpeech)

            await bench.run("/live on", "/voice off")
            #expect(await bench.voice.state.isLiveCall)
            #expect(await !bench.voice.state.isTextToSpeech)
            await bench.voice.readAnswerAloud("An answer")
            #expect(bench.spoken.isEmpty)

            let call = try #require(bench.calls.first)
            let switching = Task { await bench.run("/voice on") }
            await call.stopping.pass()
            await released.open()
            await switching.value
            #expect(bench.steps == ["voice", "release", "voice"])
            #expect(await bench.voice.state.isTextToSpeech)
            await bench.voice.stop()
        }
    }

    @Test("Without a feature that carries the call, /live says so and /voice goes on")
    func keepsVoiceWithoutTheFeature() async throws {
        try await ChatFixture.run { fixture in
            let bench = await Bench(session: try fixture.makeController())
            await bench.run("/voice on")
            _ = await bench.takeTexts()
            await bench.removeFeature(answering: "Install the feature.\n")
            await bench.run("/live")
            #expect(await bench.takeTexts() == ["Install the feature.\n"])
            #expect(await bench.voice.state.isTextToSpeech)
            await bench.voice.stop()
        }
    }

    // MARK: - Reports of the call

    @Test("A call that pauses or fails from a cancelled task is shown in full, and its end is no opt-out")
    func takesTheReportsOfTheCall() async throws {
        try await ChatFixture.run { fixture in
            let bench = await Bench(session: try fixture.makeController())
            await bench.run("/live")
            let call = try #require(bench.calls.first)
            await call.pauseItself("Paused.\n")
            #expect(await bench.voice.state.isPaused)
            await bench.voice.resume()
            #expect(await !bench.voice.state.isPaused)
            await call.fail("Failed.\n")
            #expect(await bench.takeTexts() == ["Paused.\n", "Live: resumed.\n", "Failed.\n"])
            #expect(await !bench.host.wasCancelled)
            #expect(await bench.voice.state == .off)

            await bench.selectModel(isLive: true)
            await bench.voice.followSessionModel()
            #expect(await bench.voice.state.isOn)
            #expect(await !bench.voice.state.isLiveCall)
            await bench.voice.stop()
        }
    }

    // MARK: - Host

    @Test("On a live model /live explains and does not start, and selecting one ends the call")
    func givesWayToALiveModel() async throws {
        try await ChatFixture.run { fixture in
            let bench = await Bench(session: try fixture.makeController())
            await bench.selectModel(isLive: true)
            await bench.run("/live")
            #expect(await bench.takeTexts() == [VoiceModeSession.liveCallNotNeededMessage])
            #expect(bench.calls.isEmpty)

            await bench.selectModel(isLive: false)
            await bench.run("/live")
            await bench.selectModel(isLive: true)
            await bench.voice.followSessionModel(sessionChanged: true)
            #expect(await bench.takeTexts() == [VoiceModeSession.liveCallStoppedMessage])
            #expect(await bench.calls.first?.isActive == false)
            #expect(await !bench.voice.state.isLiveCall)
            await bench.voice.stop()
        }
    }

    @Test("The call follows the session of the host, still paused if it was, without a notice of the old one")
    func followsTheSession() async throws {
        try await ChatFixture.run { fixture in
            let sessions = try (0..<4).map { _ in try fixture.makeController() }
            let bench = await Bench(session: sessions[0])
            #expect(await bench.host.voiceModeModelIdentifier() == sessions[0].statusModel().modelID)
            await bench.run("/live")
            // Another model, agent, or tool selection.
            await bench.voice.followSessionModel(sessionChanged: true)
            #expect(bench.calls.count == 1)

            await bench.show(sessions[1])
            await bench.voice.followSessionModel(sessionChanged: true)
            await bench.calls.first?.fail("Ended.\n")
            #expect(await bench.calls.first?.isActive == false)

            // The call finds out before the channel reports the session.
            await bench.show(sessions[2])
            await bench.calls.last?.fail("Ended.\n")
            #expect(await bench.takeTexts().isEmpty)
            #expect(await bench.voice.state.isLiveCall)

            await bench.run("/live pause")
            await bench.show(sessions[3])
            await bench.voice.followSessionModel(sessionChanged: true)
            #expect(await bench.voice.state.isPaused)
            #expect(await bench.calls.last?.isPaused == true)
            #expect(bench.subjects == sessions.map(ObjectIdentifier.init))
            await bench.voice.stop()
        }
    }

    @Test("/live is a command only with a ChatGPT subscription account", .enabled(if: environmentProvidesNoCredentials))
    func isVisibleWithASubscription() async throws {
        try await ChatFixture.run { fixture in
            let session = try fixture.makeController()
            let registry = ChatCommandRegistry(shared: [], channel: [("", [VoiceModeSession.liveCommandDescriptor])])
            let hidden = await session.accountCommandFacts()
            #expect(hidden.isEmpty)
            #expect(registry.message(forHiddenLine: "/live", context: hidden, isGenerating: false)
                == "ZenCODE: unknown command '/live'.\n")

            try AgentSettingsManifestStore.save(AgentSettingsManifest(
                models: [],
                chatGPTSubscriptionCredentials: Self.chatGPT("personal")
            ))
            let facts = await session.accountCommandFacts()
            #if os(macOS)
            #expect(facts == .chatGPTSubscription)
            #expect(registry.visibleDescriptors(in: facts).map(\.command) == ["/live"])
            #else
            #expect(facts.isEmpty)
            #endif
        }
    }
}

// MARK: - Support

/// A coordinator with a host and the controllers it created.
@ChatSessionActor
private final class Bench {
    let host: FakeHost
    let voice = VoiceModeSession(makeRealtimeController: { _, callbacks in .ready(FakeController(callbacks)) })
    private nonisolated let records = Records()

    init(session: ChatSessionController) {
        host = FakeHost(session: session)
        voice.attachHost(host)
        voice.makeTextToSpeechController = { [records] callbacks in
            records.steps.withLock { $0.append("voice") }
            return .ready(TextToSpeechController(callbacks: callbacks) { text in
                records.spoken.withLock { $0.append(text) }
                return true
            })
        }
        voice.makeLiveCallController = { [records] session, _, callbacks in
            let call = FakeController(callbacks) { [released = records.microphone.withLock { $0 }] in
                await released?.pass()
                records.steps.withLock { $0.append("release") }
            }
            records.calls.withLock { $0.append((ObjectIdentifier(session), call)) }
            return .ready(call)
        }
    }

    /// The controllers of `/live`, and the sessions they are about.
    nonisolated var calls: [FakeController] { records.calls.withLock { $0.map(\.call) } }
    nonisolated var subjects: [ObjectIdentifier] { records.calls.withLock { $0.map(\.subject) } }
    /// What the text-to-speech read.
    nonisolated var spoken: [String] { records.spoken.withLock { $0 } }
    /// The starts of `/voice` and the releases of the microphone by `/live`.
    nonisolated var steps: [String] { records.steps.withLock { $0 } }

    /// Runs each line, and waits for what it started.
    func run(_ lines: String...) async {
        for line in lines {
            await voice.handleCommand(line)
            await voice.controllerStart?.value
        }
    }

    /// The texts shown since the last time.
    func takeTexts() -> [String] {
        defer { host.texts = [] }
        return host.texts
    }

    func selectModel(isLive: Bool) {
        host.isModelLive = isLive
    }

    func show(_ session: ChatSessionController) {
        host.session = session
    }

    /// The calls created from now on stop only once `gate` opens.
    func holdMicrophone(until gate: Gate) {
        records.microphone.withLock { $0 = gate }
    }

    func removeFeature(answering message: String) {
        voice.makeLiveCallController = { _, _, _ in .unavailable(message) }
    }
}

private final class Records: Sendable {
    let spoken = Mutex([String]())
    let steps = Mutex([String]())
    let calls = Mutex([(subject: ObjectIdentifier, call: FakeController)]())
    /// What the calls wait for before they release the microphone.
    let microphone = Mutex<Gate?>(nil)
}

/// A host that offers its session, and says itself whether the model is live.
@ChatSessionActor
private final class FakeHost: VoiceModeSessionHost {
    var session: ChatSessionController
    var isModelLive = false
    var texts: [String] = []
    /// Whether a text arrived in a cancelled task, where a host may drop it.
    private(set) var wasCancelled = false

    init(session: ChatSessionController) {
        self.session = session
    }

    func voiceModeShowSystemMessage(_ text: String) async { show(text) }
    func voiceModeShowFailureMessage(_ text: String) async { show(text) }
    func voiceModeDidStart() async {}
    func voiceModeDidStop() async {}
    func voiceModeChatSession() async -> ChatSessionController? { session }
    func voiceModeUsesRealtimeModel() async -> Bool { isModelLive }

    func voiceModeAttachRealtimeVoice() async throws -> RealtimeVoiceLink? {
        RealtimeVoiceLink(providerDisplayName: "", modelDisplayName: "", sendAudio: { _ in }, endAudioStream: {})
    }

    nonisolated func voiceModeDeliverSpeakingChanged(_ isSpeaking: Bool) async {}

    private func show(_ text: String) {
        wasCancelled = wasCancelled || Task.isCancelled
        texts.append(text)
    }
}

private actor FakeController: VoiceModeController {
    /// Opens when the controller is asked to stop.
    let stopping = Gate()
    private let release: @Sendable () async -> Void
    private let callbacks: VoiceModeCallbacks
    private(set) var isActive = true
    private(set) var isPaused = false
    let isSpeaking = false

    init(_ callbacks: VoiceModeCallbacks, release: @escaping @Sendable () async -> Void = {}) {
        self.callbacks = callbacks
        self.release = release
    }

    func start() async {}

    func stop() async {
        isActive = false
        await stopping.open()
        await release()
    }

    func interruptPlayback() async {}

    func setPaused(_ paused: Bool) async -> Bool {
        defer { isPaused = paused }
        return isPaused != paused
    }

    func fail(_ message: String) async {
        isActive = false
        await Self.runCancelled { [callbacks] in await callbacks.failureMessage(message) }
    }

    func pauseItself(_ message: String) async {
        isPaused = true
        await Self.runCancelled { [callbacks] in await callbacks.autoPaused(message) }
    }

    /// The tasks of a call report its end and its pause after they were
    /// cancelled with it.
    private static func runCancelled(_ report: @escaping @Sendable () async -> Void) async {
        await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await report()
        }.value
    }
}
