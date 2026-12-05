//
//  VoiceModeSessionRealtimeTests.swift
//  ZenCODECoreTests
//
//  Live voice in the voice mode session: `/voice on` on a live model attaches
//  the link of the host and runs the live controller, the model the host
//  selects is followed, and live voice neither instructs the model nor
//  announces the shared chat. The host and the controllers are fakes: no
//  microphone, speaker, network or settings file is involved.
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODERuntime

@Suite("VoiceModeSessionRealtime")
struct VoiceModeSessionRealtimeTests {
    static let failurePrefix = "ZenCODE: live voice could not start: "
    static let unsupportedMessage = failurePrefix + "the selected model does not support live voice.\n"
    static let stoppedMessage = "Voice: live voice stopped; the selected model is not a live model.\n"

    // MARK: - `/voice on`

    @Test("A live model starts live voice on the link of the host")
    func turnOnAttachesTheLiveVoice() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: true)
        await harness.session.handleCommand("/voice on")

        #expect(await Self.waitUntil { harness.created.realtime.count == 1 })
        let controller = try #require(harness.created.realtime.first)
        #expect(await Self.waitUntil { await controller.starts == 1 })
        let attached = try #require(await harness.host.links.first)
        #expect(harness.created.links.first === attached)
        #expect(harness.created.dictation.isEmpty)
        #expect(await harness.host.attachRequests == 1)
        #expect(await harness.host.starts == 1)
        #expect(await harness.session.state.isOn)
    }

    @Test("A model without live voice starts dictation")
    func turnOnUsesDictationWithoutLiveModel() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: false)
        await harness.session.handleCommand("/voice on")

        #expect(await Self.waitUntil { harness.created.dictation.count == 1 })
        let controller = try #require(harness.created.dictation.first)
        #expect(await Self.waitUntil { await controller.starts == 1 })
        #expect(harness.created.realtime.isEmpty)
        #expect(await harness.host.attachRequests == 0)
        #expect(await harness.session.state.isOn)
    }

    @Test("A live voice that cannot attach shows the reason and starts nothing")
    func attachFailureIsShown() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: true, attach: .failure)
        await harness.session.handleCommand("/voice on")

        #expect(await harness.host.failureMessages == [
            Self.failurePrefix + "the live voice provider refused the attachment\n"
        ])
        #expect(await harness.host.attachRequests == 1)
        #expect(harness.created.realtime.isEmpty)
        #expect(await harness.session.controller == nil)
        #expect(await harness.session.state.isOn == false)
        #expect(await harness.host.starts == 0)
    }

    @Test("A host that attaches no link shows that the model has no live voice")
    func attachWithoutLinkIsShown() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: true, attach: .unsupported)
        await harness.session.handleCommand("/voice on")

        #expect(await harness.host.failureMessages == [Self.unsupportedMessage])
        #expect(harness.created.realtime.isEmpty)
        #expect(await harness.session.controller == nil)
        #expect(await harness.session.state.isOn == false)
    }

    @Test("A live voice that cannot run here closes the link and shows its message")
    func unavailableLiveVoiceClosesTheLink() async throws {
        let message = "ZenCODE: live voice is not available on this platform; this model still answers typed prompts.\n"
        let harness = await Self.makeHarness(
            usesRealtimeModel: true,
            liveFactory: .unavailable(message)
        )
        await harness.session.handleCommand("/voice on")

        let link = try #require(harness.created.links.first)
        #expect(!link.isOpen)
        #expect(await harness.host.failureMessages == [message])
        #expect(harness.created.realtime.isEmpty)
        #expect(await harness.session.controller == nil)
        #expect(await harness.session.state.isOn == false)
    }

    // MARK: - Following the model

    @Test("Following a live model starts live voice while voice mode is off")
    func followStartsLiveVoice() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: true)
        await harness.session.followSessionModel()

        #expect(await Self.waitUntil { harness.created.realtime.count == 1 })
        let controller = try #require(harness.created.realtime.first)
        #expect(await Self.waitUntil { await controller.starts == 1 })
        #expect(await harness.session.state.isOn)
    }

    @Test("Following a live model replaces dictation")
    func followReplacesDictation() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: false)
        await harness.session.handleCommand("/voice on")
        #expect(await Self.waitUntil { harness.created.dictation.count == 1 })
        let dictation = try #require(harness.created.dictation.first)
        #expect(await Self.waitUntil { await dictation.starts == 1 })

        await harness.host.setUsesRealtimeModel(true)
        await harness.session.followSessionModel()

        #expect(await Self.waitUntil { await dictation.stops == 1 })
        #expect(await Self.waitUntil { harness.created.realtime.count == 1 })
        let live = try #require(harness.created.realtime.first)
        #expect(await Self.waitUntil { await live.starts == 1 })
        #expect(harness.created.dictation.count == 1)
        #expect(await harness.host.attachRequests == 1)
    }

    @Test("A model that is no longer live stops live voice with a message")
    func followStopsLiveVoice() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: true)
        await harness.session.handleCommand("/voice on")
        #expect(await Self.waitUntil { harness.created.realtime.count == 1 })
        let live = try #require(harness.created.realtime.first)
        #expect(await Self.waitUntil { await live.starts == 1 })

        await harness.host.setUsesRealtimeModel(false)
        await harness.session.followSessionModel()

        #expect(await live.stops == 1)
        #expect(await harness.session.controller == nil)
        #expect(await harness.session.state.isOn == false)
        let messages = await harness.host.systemMessages
        #expect(messages.last == Self.stoppedMessage)
    }

    @Test("Following a model that voice mode already matches changes nothing")
    func followWithoutChangeDoesNothing() async throws {
        // Dictation on a model without live voice stays as it is.
        let dictation = await Self.makeHarness(usesRealtimeModel: false)
        await dictation.session.handleCommand("/voice on")
        #expect(await Self.waitUntil { dictation.created.dictation.count == 1 })
        let controller = try #require(dictation.created.dictation.first)
        #expect(await Self.waitUntil { await controller.starts == 1 })

        await dictation.session.followSessionModel()

        #expect(await controller.stops == 0)
        #expect(dictation.created.dictation.count == 1)
        #expect(dictation.created.realtime.isEmpty)
        #expect(await dictation.host.stops == 0)

        // Live voice on a live model stays as it is.
        let live = await Self.makeHarness(usesRealtimeModel: true)
        await live.session.handleCommand("/voice on")
        #expect(await Self.waitUntil { live.created.realtime.count == 1 })
        let liveController = try #require(live.created.realtime.first)
        #expect(await Self.waitUntil { await liveController.starts == 1 })

        await live.session.followSessionModel(sessionChanged: false)

        #expect(await liveController.stops == 0)
        #expect(live.created.realtime.count == 1)
        #expect(await live.host.attachRequests == 1)

        // Voice mode off on a model without live voice starts nothing.
        let off = await Self.makeHarness(usesRealtimeModel: false)
        await off.session.followSessionModel()

        #expect(off.created.dictation.isEmpty)
        #expect(off.created.realtime.isEmpty)
        #expect(await off.host.attachRequests == 0)
    }

    @Test("A changed session restarts live voice on a new link")
    func followChangedSessionRestartsLiveVoice() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: true)
        await harness.session.followSessionModel()
        let first = try #require(harness.created.realtime.first)
        #expect(await Self.waitUntil { await first.starts == 1 })
        let firstLink = try #require(harness.created.links.first)

        await harness.session.followSessionModel(sessionChanged: true)

        #expect(await first.stops == 1)
        #expect(!firstLink.isOpen)
        #expect(harness.created.realtime.count == 2)
        let second = try #require(harness.created.realtime.last)
        #expect(await Self.waitUntil { await second.starts == 1 })
        #expect(await second.stops == 0)
        #expect(await harness.host.attachRequests == 2)
        let secondLink = try #require(harness.created.links.last)
        #expect(firstLink !== secondLink)
        #expect(secondLink === (await harness.host.links.last))
        #expect(await harness.host.failureMessages.isEmpty)
        #expect(await harness.host.systemMessages == [
            FakeVoiceController.liveListeningMessage, FakeVoiceController.liveListeningMessage
        ])
    }

    @Test("Concurrent followers coalesce a session change and run it afterwards")
    func followQueuesConcurrentSessionChange() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: true)
        await harness.session.followSessionModel()
        let first = try #require(harness.created.realtime.first)
        #expect(await Self.waitUntil { await first.starts == 1 })

        await harness.host.suspendNextModelQuery()
        let following = Task { await harness.session.followSessionModel() }
        let suspended = await Self.waitUntil { await harness.host.isModelQuerySuspended }
        if suspended {
            await harness.session.followSessionModel(sessionChanged: true)
            await harness.session.followSessionModel(sessionChanged: false)
        }
        await harness.host.resumeModelQuery()
        await following.value
        #expect(suspended)

        #expect(await first.stops == 1)
        #expect(harness.created.realtime.count == 2)
        let second = try #require(harness.created.realtime.last)
        #expect(await Self.waitUntil { await second.starts == 1 })
        #expect(await second.stops == 0)
        #expect(await harness.host.attachRequests == 2)
    }

    @Test("Two followers at once start one live controller")
    func followIsNotReentrant() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: true)
        async let first: Void = harness.session.followSessionModel()
        async let second: Void = harness.session.followSessionModel()
        _ = await (first, second)

        #expect(await Self.waitUntil { harness.created.realtime.count == 1 })
        let controller = try #require(harness.created.realtime.first)
        #expect(await Self.waitUntil { await controller.starts == 1 })
        // Nothing else starts once both are over.
        try await Task.sleep(for: .milliseconds(100))
        #expect(harness.created.realtime.count == 1)
        #expect(await harness.host.attachRequests == 1)
    }

    // MARK: - What live voice does not do

    @Test("Live voice sends no turn instruction")
    func liveVoiceHasNoTurnInstruction() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: true)
        await harness.session.handleCommand("/voice on")
        #expect(await Self.waitUntil { harness.created.realtime.count == 1 })
        let live = try #require(harness.created.realtime.first)
        #expect(await Self.waitUntil { await live.starts == 1 })

        #expect(await harness.session.turnInstruction() == nil)
    }

    @Test("Dictation still sends the turn instruction")
    func dictationSendsTheTurnInstruction() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: false)
        await harness.session.handleCommand("/voice on")

        #expect(await Self.waitUntil { await harness.session.turnInstruction() != nil })
    }

    @Test("Live voice announces nothing of the shared chat")
    func liveVoiceDoesNotAnnounceTheSharedChat() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: true)
        await harness.session.handleCommand("/voice on")
        #expect(await Self.waitUntil { harness.created.realtime.count == 1 })
        let live = try #require(harness.created.realtime.first)
        #expect(await Self.waitUntil { await live.starts == 1 })

        await harness.session.handleSharedChatMessages([Self.message("a message for the operator")])

        #expect(await harness.session.dialogue.pending.isEmpty)
        #expect(await live.spoken.isEmpty)

        // Dictation announces it: the message is not ignored wholesale.
        let dictation = await Self.makeHarness(usesRealtimeModel: false)
        await dictation.session.handleCommand("/voice on")
        #expect(await Self.waitUntil { dictation.created.dictation.count == 1 })
        let controller = try #require(dictation.created.dictation.first)
        #expect(await Self.waitUntil { await controller.starts == 1 })

        await dictation.session.handleSharedChatMessages([Self.message("a message for the operator")])

        #expect(await Self.waitUntil { await !controller.spoken.isEmpty })
    }

    // MARK: - Another host

    @Test("Another host stops the live voice of the previous one and follows its model")
    func setHostFollowsTheNewHost() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: true)
        await harness.session.handleCommand("/voice on")
        #expect(await Self.waitUntil { harness.created.realtime.count == 1 })
        let previous = try #require(harness.created.realtime.first)
        #expect(await Self.waitUntil { await previous.starts == 1 })

        let other = await FakeVoiceModeHost(usesRealtimeModel: true)
        await harness.session.setHost(other, announcingMessagesSince: .now)

        #expect(await Self.waitUntil { await previous.stops == 1 })
        #expect(await harness.host.stops == 1)
        #expect(await Self.waitUntil { harness.created.realtime.count == 2 })
        let next = try #require(harness.created.realtime.last)
        #expect(await Self.waitUntil { await next.starts == 1 })
        #expect(await other.attachRequests == 1)
        #expect(await other.starts == 1)
        #expect(await harness.session.host === other)
        #expect(await harness.session.state.isOn)
    }

    @Test("A new host without live voice does not start it again")
    func setHostWithoutLiveVoiceStopsLiveVoice() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: true)
        await harness.session.handleCommand("/voice on")
        #expect(await Self.waitUntil { harness.created.realtime.count == 1 })
        let previous = try #require(harness.created.realtime.first)
        #expect(await Self.waitUntil { await previous.starts == 1 })

        let other = await FakeVoiceModeHost(usesRealtimeModel: false)
        await harness.session.setHost(other, announcingMessagesSince: .now)

        #expect(await Self.waitUntil { await previous.stops == 1 })
        #expect(harness.created.realtime.count == 1)
        #expect(await harness.session.controller == nil)
        #expect(await harness.session.state.isOn == false)
        #expect(await other.systemMessages.isEmpty)
        #expect(await other.starts == 0)
    }

    // MARK: - Fakes

    /// What the session's live voice factory returns.
    enum LiveFactory: Sendable {
        /// A controller that runs the link.
        case controller
        /// Live voice cannot run here.
        case unavailable(String)
    }

    /// The session, its host and the controllers it created.
    struct Harness: Sendable {
        let session: VoiceModeSession
        let host: FakeVoiceModeHost
        let created: CreatedControllers
    }

    static func makeHarness(
        usesRealtimeModel: Bool,
        attach: FakeVoiceModeHost.Attach = .link,
        liveFactory: LiveFactory = .controller
    ) async -> Harness {
        let created = CreatedControllers()
        let host = await FakeVoiceModeHost(usesRealtimeModel: usesRealtimeModel, attach: attach)
        let session = VoiceModeSession(
            makeController: { callbacks in
                created.makeDictation(callbacks: callbacks)
            },
            makeRealtimeController: { link, callbacks in
                created.makeRealtime(link: link, callbacks: callbacks, factory: liveFactory)
            }
        )
        await session.attachHost(host)
        return Harness(session: session, host: host, created: created)
    }

    /// A message of the shared chat for the operator.
    static func message(_ text: String) -> AgentSharedChat.Message {
        AgentSharedChat.Message(
            roomID: "default",
            sender: AgentSharedChat.Participant(
                id: AgentSharedChat.coordinatorID(for: "default"),
                name: "Coordinator",
                kind: .coordinator
            ),
            recipientIDs: ["operator:default"],
            text: text
        )
    }

    /// Polls `condition` until it holds, up to `timeout`.
    static func waitUntil(
        timeout: Duration = .seconds(30),
        _ condition: () async -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while true {
            if await condition() {
                return true
            }
            guard ContinuousClock.now < deadline else {
                return false
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// The controllers the session created, in order, with the links their
    /// factory was given.
    final class CreatedControllers: Sendable {
        private struct State: Sendable {
            var dictation: [FakeVoiceController] = []
            var realtime: [FakeVoiceController] = []
            var links: [RealtimeVoiceLink] = []
        }

        private let state = Mutex(State())

        var dictation: [FakeVoiceController] { state.withLock { $0.dictation } }
        var realtime: [FakeVoiceController] { state.withLock { $0.realtime } }
        var links: [RealtimeVoiceLink] { state.withLock { $0.links } }

        /// The factory of the platform's controller.
        func makeDictation(callbacks: VoiceModeCallbacks) -> VoiceModeControllerCreation {
            let controller = FakeVoiceController(isRealtime: false, callbacks: callbacks)
            state.withLock { $0.dictation.append(controller) }
            return .ready(controller)
        }

        /// The factory of a live model's controller.
        func makeRealtime(
            link: RealtimeVoiceLink,
            callbacks: VoiceModeCallbacks,
            factory: LiveFactory
        ) -> VoiceModeControllerCreation {
            state.withLock { $0.links.append(link) }
            switch factory {
            case .controller:
                let controller = FakeVoiceController(
                    isRealtime: true,
                    link: link,
                    callbacks: callbacks
                )
                state.withLock { $0.realtime.append(controller) }
                return .ready(controller)
            case let .unavailable(message):
                return .unavailable(message)
            }
        }
    }

    /// The session's controller in the tests: a dictation controller that reads
    /// aloud, or a live one that runs a link and reads nothing, as the provider
    /// speaks by itself.
    actor FakeVoiceController: VoiceModeController {
        static let liveListeningMessage = "Voice: listening (live voice).\n"
        static let dictationListeningMessage = "Voice: listening (test).\n"

        nonisolated let isRealtime: Bool
        nonisolated let languageCode = "en"
        let link: RealtimeVoiceLink?
        private let callbacks: VoiceModeCallbacks
        private(set) var starts = 0
        private(set) var stops = 0
        private(set) var spoken: [String] = []
        private(set) var isActive = true
        private(set) var isPaused = false
        private(set) var isSpeaking = false

        init(isRealtime: Bool, link: RealtimeVoiceLink? = nil, callbacks: VoiceModeCallbacks) {
            self.isRealtime = isRealtime
            self.link = link
            self.callbacks = callbacks
        }

        func start() async {
            starts += 1
            await callbacks.systemMessage(
                isRealtime ? Self.liveListeningMessage : Self.dictationListeningMessage
            )
        }

        func stop() async {
            stops += 1
            isActive = false
            await link?.close()
        }

        func speak(_ text: String, rendering: VoiceModeSpeechRendering) async -> Bool {
            spoken.append(text)
            // The provider speaks its answers by itself on live voice.
            return !isRealtime
        }

        func interruptPlayback() async {}

        @discardableResult
        func setPaused(_ paused: Bool) async -> Bool {
            guard paused != isPaused else { return false }
            isPaused = paused
            return true
        }

        func setAwaitingShortAnswer(_ awaiting: Bool) async {}

        func discardDictation(through id: UInt64) async {}
    }

    /// Why the fake host refuses to attach the live voice.
    enum FakeAttachError: LocalizedError, Sendable {
        case refused

        var errorDescription: String? {
            "the live voice provider refused the attachment"
        }
    }

    /// The session's host in the tests: it tells whether its model is a live
    /// one, attaches a link nobody writes to, and records what the session
    /// showed it.
    @ChatSessionActor
    final class FakeVoiceModeHost: VoiceModeSessionHost {
        /// What `voiceModeAttachRealtimeVoice()` does.
        enum Attach: Sendable {
            /// Attaches a link.
            case link
            /// The selected model has no live voice after all.
            case unsupported
            /// The provider refuses the attachment.
            case failure
        }

        private(set) var usesRealtimeModel: Bool
        private(set) var attach: Attach
        private(set) var systemMessages: [String] = []
        private(set) var failureMessages: [String] = []
        private(set) var starts = 0
        private(set) var stops = 0
        private(set) var attachRequests = 0
        private var shouldSuspendModelQuery = false
        private var modelQueryContinuation: CheckedContinuation<Void, Never>?
        var isModelQuerySuspended: Bool { modelQueryContinuation != nil }
        /// The links it attached, in order.
        private(set) var links: [RealtimeVoiceLink] = []

        init(usesRealtimeModel: Bool, attach: Attach = .link) {
            self.usesRealtimeModel = usesRealtimeModel
            self.attach = attach
        }

        func setUsesRealtimeModel(_ usesRealtimeModel: Bool) {
            self.usesRealtimeModel = usesRealtimeModel
        }

        static func makeLink() -> RealtimeVoiceLink {
            RealtimeVoiceLink(
                providerDisplayName: "Gemini live",
                modelDisplayName: "gemini-live",
                sendAudio: { _ in },
                endAudioStream: {}
            )
        }

        // MARK: Texts

        func voiceModeShowSystemMessage(_ text: String) async {
            systemMessages.append(text)
        }

        func voiceModeShowFailureMessage(_ text: String) async {
            failureMessages.append(text)
        }

        // MARK: Lifecycle

        func voiceModeDidStart() async {
            starts += 1
        }

        func voiceModeDidStop() async {
            stops += 1
        }

        // MARK: Live voice

        func suspendNextModelQuery() {
            shouldSuspendModelQuery = true
        }

        func resumeModelQuery() {
            shouldSuspendModelQuery = false
            let continuation = modelQueryContinuation
            modelQueryContinuation = nil
            continuation?.resume()
        }

        func voiceModeUsesRealtimeModel() async -> Bool {
            if shouldSuspendModelQuery {
                shouldSuspendModelQuery = false
                await withCheckedContinuation { continuation in
                    modelQueryContinuation = continuation
                }
            }
            return usesRealtimeModel
        }

        func voiceModeAttachRealtimeVoice() async throws -> RealtimeVoiceLink? {
            attachRequests += 1
            switch attach {
            case .link:
                let link = Self.makeLink()
                links.append(link)
                return link
            case .unsupported:
                return nil
            case .failure:
                throw FakeAttachError.refused
            }
        }

        // MARK: Dictation

        func voiceModeSubmitDictation(_ input: VoiceModeDictatedInput) async -> Bool {
            true
        }

        // MARK: Shared chat

        func voiceModeSharedChatParticipants() async -> [AgentSharedChat.Participant] {
            []
        }

        func voiceModeIsSharedChatMessageUnread(_ id: UUID) async -> Bool {
            true
        }

        func voiceModeMarkSharedChatMessageRead(_ id: UUID) async {}

        func voiceModeAdmitsInput() async -> Bool {
            true
        }

        func voiceModeIsActiveSharedChatDestination(
            _ destination: AgentSharedChat.Destination
        ) async -> Bool {
            true
        }

        func voiceModeSendSharedChatMessage(
            _ text: String,
            to destination: AgentSharedChat.Destination
        ) async -> Bool {
            true
        }

        // MARK: From the controller's context

        nonisolated func voiceModeDictationChanged(id: UInt64, text: String) async {}

        nonisolated func voiceModeTakeDictation(id: UInt64, text: String) async -> String? {
            nil
        }

        nonisolated func voiceModeDeliverUtterance(_ text: String) async {}

        nonisolated func voiceModeDeliverSpeakingChanged(_ isSpeaking: Bool) async {}

        nonisolated func voiceModeDeliverAnswerDeadline(_ token: UUID) async {}
    }
}
