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
        // Both followers are over, so nothing else can start but the task of
        // the controller they created: once it is over there is nothing left
        // to wait for.
        await harness.session.controllerStart?.value
        #expect(harness.created.realtime.count == 1)
        #expect(await controller.starts == 1)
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

    // MARK: - A host always follows its own model

    @Test("A host on a live model starts live voice when it becomes the host of a session that is off")
    func setHostStartsLiveVoiceFromATextHost() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: false)
        let live = await FakeVoiceModeHost(usesRealtimeModel: true)

        await harness.session.setHost(live, announcingMessagesSince: .now)

        // Created by the switch itself; only its start is a task of its own.
        #expect(harness.created.realtime.count == 1)
        let controller = try #require(harness.created.realtime.first)
        #expect(await Self.waitUntil { await controller.starts == 1 })
        #expect(await live.attachRequests == 1)
        #expect(await live.starts == 1)
        #expect(await harness.host.attachRequests == 0)
        #expect(harness.created.dictation.isEmpty)
        #expect(await harness.session.host === live)
        #expect(await harness.session.state.isOn)
    }

    @Test("A host whose model is loaded after it became the host starts live voice when the model is followed")
    func activationBeforeTheModelIsLive() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: false)
        let window = await FakeVoiceModeHost(usesRealtimeModel: false)

        // The window comes to the front before its model is loaded: nothing
        // runs on a model that is not live.
        await harness.session.setHost(window, announcingMessagesSince: .now)
        #expect(harness.created.realtime.isEmpty)
        #expect(harness.created.dictation.isEmpty)
        #expect(await window.attachRequests == 0)
        #expect(await harness.session.state.isOn == false)

        // Its model loads, and the host follows it.
        await window.setUsesRealtimeModel(true)
        await harness.session.followSessionModel(sessionChanged: true)

        #expect(harness.created.realtime.count == 1)
        let controller = try #require(harness.created.realtime.first)
        #expect(await Self.waitUntil { await controller.starts == 1 })
        #expect(await window.attachRequests == 1)
        #expect(await harness.session.state.isOn)
    }

    @Test("A host whose model was loaded before it became the host starts live voice with the switch")
    func activationAfterTheModelIsLive() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: false)
        let window = await FakeVoiceModeHost(usesRealtimeModel: true)

        // The window's model loads while another window is the host: the
        // session follows the host it has, so nothing starts.
        await harness.session.followSessionModel(sessionChanged: true)
        #expect(harness.created.realtime.isEmpty)
        #expect(await window.attachRequests == 0)

        await harness.session.setHost(window, announcingMessagesSince: .now)

        #expect(harness.created.realtime.count == 1)
        let controller = try #require(harness.created.realtime.first)
        #expect(await Self.waitUntil { await controller.starts == 1 })
        #expect(await window.attachRequests == 1)
        #expect(await harness.session.state.isOn)
    }

    @Test("Going back from a live host to a text host stops live voice and starts nothing")
    func setHostRoundTrip() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: false)
        let live = await FakeVoiceModeHost(usesRealtimeModel: true)
        await harness.session.setHost(live, announcingMessagesSince: .now)
        let first = try #require(harness.created.realtime.first)
        #expect(await Self.waitUntil { await first.starts == 1 })

        await harness.session.setHost(harness.host, announcingMessagesSince: .now)

        #expect(await first.stops == 1)
        #expect(await live.stops == 1)
        #expect(await harness.session.controller == nil)
        #expect(await harness.session.state.isOn == false)
        #expect(harness.created.dictation.isEmpty)
        #expect(await harness.host.starts == 0)
        #expect(await harness.host.attachRequests == 0)

        // And again to the live one: it follows its model once more.
        await harness.session.setHost(live, announcingMessagesSince: .now)

        #expect(harness.created.realtime.count == 2)
        let second = try #require(harness.created.realtime.last)
        #expect(await Self.waitUntil { await second.starts == 1 })
        #expect(await live.attachRequests == 2)
    }

    @Test("Dictation keeps running across a switch to a host without live voice")
    func setHostKeepsDictationOnATextHost() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: false)
        await harness.session.handleCommand("/voice on")
        #expect(await Self.waitUntil { harness.created.dictation.count == 1 })
        let dictation = try #require(harness.created.dictation.first)
        #expect(await Self.waitUntil { await dictation.starts == 1 })
        let other = await FakeVoiceModeHost(usesRealtimeModel: false)

        await harness.session.setHost(other, announcingMessagesSince: .now)

        #expect(await dictation.stops == 0)
        #expect(harness.created.dictation.count == 1)
        #expect(harness.created.realtime.isEmpty)
        #expect(await harness.host.stops == 1)
        #expect(await other.starts == 1)
        #expect(await other.attachRequests == 0)
        #expect(await harness.session.state.isOn)
    }

    @Test("Dictation gives way to live voice when the new host runs a live model")
    func setHostReplacesDictationOnALiveHost() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: false)
        await harness.session.handleCommand("/voice on")
        #expect(await Self.waitUntil { harness.created.dictation.count == 1 })
        let dictation = try #require(harness.created.dictation.first)
        #expect(await Self.waitUntil { await dictation.starts == 1 })
        let live = await FakeVoiceModeHost(usesRealtimeModel: true)

        await harness.session.setHost(live, announcingMessagesSince: .now)

        #expect(await dictation.stops == 1)
        #expect(harness.created.realtime.count == 1)
        let controller = try #require(harness.created.realtime.first)
        #expect(await Self.waitUntil { await controller.starts == 1 })
        #expect(await live.attachRequests == 1)
        #expect(await harness.session.state.isOn)
    }

    @Test("A switch that asks not to follow the model starts nothing")
    func setHostWithoutFollowingStartsNothing() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: false)
        let live = await FakeVoiceModeHost(usesRealtimeModel: true)

        await harness.session.setHost(live, announcingMessagesSince: .now, followingSessionModel: false)

        #expect(await harness.session.host === live)
        #expect(harness.created.realtime.isEmpty)
        #expect(await live.attachRequests == 0)
        #expect(await harness.session.state.isOn == false)
    }

    // MARK: - Voice mode that was switched off stays off

    @Test("Voice mode switched off with /voice off is not started again by following the model")
    func voiceOffStaysOff() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: true, modelIdentifier: "live-a")
        await harness.session.handleCommand("/voice on")
        let live = try await Self.startedLive(harness, count: 1)

        await harness.session.handleCommand("/voice off")
        #expect(await live.stops == 1)
        #expect(await harness.session.isOptedOut)

        // A new session, the tools, an agent, a preload and the panel loop
        // all follow the model: none of them is a request for the microphone.
        await harness.session.followSessionModel(sessionChanged: true)
        await harness.session.followSessionModel(sessionChanged: true)
        await harness.session.followSessionModel()

        #expect(harness.created.realtime.count == 1)
        #expect(await harness.host.attachRequests == 1)
        #expect(await harness.session.controller == nil)
        #expect(await harness.session.state.isOn == false)
        #expect(await harness.host.failureMessages.isEmpty)
    }

    @Test("Voice mode switched off while it was off already is remembered too")
    func voiceOffRemembersAnOffVoiceMode() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: true, modelIdentifier: "live-a")

        await harness.session.handleCommand("/voice off")
        await harness.session.followSessionModel(sessionChanged: true)

        #expect(await harness.host.systemMessages == ["Voice: already off.\n"])
        #expect(harness.created.realtime.isEmpty)
        #expect(await harness.host.attachRequests == 0)
    }

    @Test("/voice on ends the opt-out, and the model is followed again")
    func voiceOnEndsTheOptOut() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: true, modelIdentifier: "live-a")
        await harness.session.handleCommand("/voice on")
        _ = try await Self.startedLive(harness, count: 1)
        await harness.session.handleCommand("/voice off")
        await harness.session.followSessionModel(sessionChanged: true)
        #expect(harness.created.realtime.count == 1)

        await harness.session.handleCommand("/voice on")

        let second = try await Self.startedLive(harness, count: 2)
        #expect(await harness.session.isOptedOut == false)
        #expect(await harness.session.state.isOn)
        // On again, a followed session change restarts live voice as usual.
        await harness.session.followSessionModel(sessionChanged: true)
        #expect(await second.stops == 1)
        #expect(harness.created.realtime.count == 3)
    }

    @Test("Another live model ends the opt-out")
    func anotherLiveModelEndsTheOptOut() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: true, modelIdentifier: "live-a")
        await harness.session.handleCommand("/voice on")
        _ = try await Self.startedLive(harness, count: 1)
        await harness.session.handleCommand("/voice off")
        await harness.session.followSessionModel(sessionChanged: true)
        #expect(harness.created.realtime.count == 1)

        await harness.host.setModelIdentifier("live-b")
        await harness.session.followSessionModel(sessionChanged: true)

        _ = try await Self.startedLive(harness, count: 2)
        #expect(await harness.session.isOptedOut == false)
        #expect(await harness.session.state.isOn)
        #expect(await harness.host.attachRequests == 2)
    }

    @Test("A model without live voice in between neither starts voice mode nor ends the opt-out")
    func aTextModelDoesNotEndTheOptOut() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: true, modelIdentifier: "live-a")
        await harness.session.handleCommand("/voice on")
        _ = try await Self.startedLive(harness, count: 1)
        await harness.session.handleCommand("/voice off")

        // The user tries a text model and goes back to the live one.
        await harness.host.setUsesRealtimeModel(false)
        await harness.host.setModelIdentifier("text-z")
        await harness.session.followSessionModel(sessionChanged: true)
        #expect(harness.created.dictation.isEmpty)
        #expect(await harness.session.isOptedOut)
        await harness.host.setUsesRealtimeModel(true)
        await harness.host.setModelIdentifier("live-a")
        await harness.session.followSessionModel(sessionChanged: true)
        #expect(harness.created.realtime.count == 1)
        #expect(await harness.session.isOptedOut)

        // Another live model is the user's choice of a voice.
        await harness.host.setModelIdentifier("live-b")
        await harness.session.followSessionModel(sessionChanged: true)

        _ = try await Self.startedLive(harness, count: 2)
        #expect(await harness.session.isOptedOut == false)
    }

    @Test("A model that cannot be told apart never ends the opt-out")
    func anUnknownModelNeverEndsTheOptOut() async throws {
        // A host that names no model: only /voice on starts voice mode again.
        let unnamed = await Self.makeHarness(usesRealtimeModel: true)
        await unnamed.session.handleCommand("/voice on")
        _ = try await Self.startedLive(unnamed, count: 1)
        await unnamed.session.handleCommand("/voice off")
        await unnamed.session.followSessionModel(sessionChanged: true)
        #expect(unnamed.created.realtime.count == 1)

        // A host that stops naming it does not end it either.
        let named = await Self.makeHarness(usesRealtimeModel: true, modelIdentifier: "live-a")
        await named.session.handleCommand("/voice on")
        _ = try await Self.startedLive(named, count: 1)
        await named.session.handleCommand("/voice off")
        await named.host.setModelIdentifier(nil)
        await named.session.followSessionModel(sessionChanged: true)
        #expect(named.created.realtime.count == 1)
        #expect(await named.session.isOptedOut)
    }

    @Test("Voice mode off in a window stays off in the others on the same model")
    func voiceOffStaysOffOnAnotherHostWithTheSameModel() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: true, modelIdentifier: "live-a")
        await harness.session.handleCommand("/voice on")
        _ = try await Self.startedLive(harness, count: 1)
        await harness.session.handleCommand("/voice off")
        let sameModel = await FakeVoiceModeHost(usesRealtimeModel: true, modelIdentifier: "live-a")
        let otherModel = await FakeVoiceModeHost(usesRealtimeModel: true, modelIdentifier: "live-b")

        await harness.session.setHost(sameModel, announcingMessagesSince: .now)
        #expect(harness.created.realtime.count == 1)
        #expect(await sameModel.attachRequests == 0)
        #expect(await harness.session.state.isOn == false)

        await harness.session.setHost(otherModel, announcingMessagesSince: .now)
        _ = try await Self.startedLive(harness, count: 2)
        #expect(await otherModel.attachRequests == 1)
    }

    // MARK: - Live voice that paused itself

    static let inactivityPauseMessage = "Voice: live voice paused after 5 minutes without speech. Running tools and agents are not interrupted. /voice resume resumes it.\n"

    @Test("Live voice that paused itself after inactivity leaves voice mode on and paused")
    func aControllerThatPausedItselfIsPaused() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: true, modelIdentifier: "live-a")
        await harness.session.handleCommand("/voice on")
        let live = try await Self.startedLive(harness, count: 1)
        let link = try #require(harness.created.links.first)

        await live.pauseOnItsOwn(Self.inactivityPauseMessage)

        let state = await harness.session.state
        #expect(state.isOn)
        #expect(state.isPaused)
        #expect(await harness.host.systemMessages.last == Self.inactivityPauseMessage)
        // A pause is not a stop: no opt-out, the controller and its link live on,
        // and the host is not told that voice mode ended.
        #expect(await harness.session.isOptedOut == false)
        #expect(await harness.session.controller === live)
        #expect(await live.stops == 0)
        #expect(link.isOpen)
        #expect(await harness.host.stops == 0)
        // Following the model neither replaces it nor resumes it.
        await harness.session.followSessionModel(sessionChanged: false)
        #expect(harness.created.realtime.count == 1)
        #expect(await harness.session.state.isPaused)
    }

    @Test("Voice mode paused for inactivity resumes on command, by the function and by /voice")
    func anAutoPausedSessionResumesOnCommand() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: true, modelIdentifier: "live-a")
        await harness.session.handleCommand("/voice on")
        let live = try await Self.startedLive(harness, count: 1)

        await live.pauseOnItsOwn(Self.inactivityPauseMessage)
        await harness.session.resume()

        #expect(await live.isPaused == false)
        #expect(await harness.session.state.isOn)
        #expect(await harness.session.state.isPaused == false)
        #expect(await harness.host.systemMessages.last == "Voice: resumed.\n")
        #expect(await live.stops == 0)

        // Paused for inactivity again: the commands resume it as well.
        await live.pauseOnItsOwn(Self.inactivityPauseMessage)
        #expect(await harness.session.state.isPaused)
        await harness.session.handleCommand("/voice resume")
        #expect(await harness.session.state.isPaused == false)
        #expect(await live.isPaused == false)

        await live.pauseOnItsOwn(Self.inactivityPauseMessage)
        await harness.session.handleCommand("/voice")
        #expect(await harness.session.state.isPaused == false)
        #expect(await live.isPaused == false)
        #expect(harness.created.realtime.count == 1)
    }

    @Test("Resuming voice mode that is not paused or is off says so and starts nothing")
    func resumeWithoutAPauseChangesNothing() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: true, modelIdentifier: "live-a")

        await harness.session.resume()
        #expect(await harness.host.failureMessages == ["ZenCODE: voice mode is off. Run /voice on to start it.\n"])
        #expect(harness.created.realtime.isEmpty)

        await harness.session.handleCommand("/voice on")
        _ = try await Self.startedLive(harness, count: 1)
        await harness.session.resume()
        #expect(await harness.host.systemMessages.last == "Voice: already listening.\n")
        #expect(await harness.session.state.isPaused == false)
    }

    @Test("A pause report of a replaced controller, or of one resumed meanwhile, changes nothing")
    func aStalePauseReportChangesNothing() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: true, modelIdentifier: "live-a")
        await harness.session.handleCommand("/voice on")
        let first = try await Self.startedLive(harness, count: 1)
        await harness.session.handleCommand("/voice off")
        await harness.session.handleCommand("/voice on")
        let second = try await Self.startedLive(harness, count: 2)
        let messages = await harness.host.systemMessages

        // The controller of an older generation.
        await first.pauseOnItsOwn(Self.inactivityPauseMessage)
        #expect(await harness.session.state.isPaused == false)
        #expect(await harness.host.systemMessages == messages)

        // The current one was resumed before the report arrived.
        await second.reportAutoPause(Self.inactivityPauseMessage)
        #expect(await harness.session.state.isPaused == false)
        #expect(await harness.host.systemMessages == messages)
    }

    // MARK: - Voice mode that stopped by itself stays off

    @Test("Live voice that stopped on its own, as after an error, is not started again by following the model")
    func aControllerThatStoppedOnItsOwnStaysOff() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: true, modelIdentifier: "live-a")
        await harness.session.handleCommand("/voice on")
        let live = try await Self.startedLive(harness, count: 1)

        await live.stopOnItsOwn()
        await harness.session.followSessionModel(sessionChanged: true)

        // Noticed once: the host heard it stop, and nothing replaced it.
        #expect(await harness.host.stops == 1)
        #expect(await live.stops == 0)
        #expect(await harness.session.isOptedOut)
        #expect(await harness.session.controller == nil)
        #expect(await harness.session.state.isOn == false)
        await harness.session.followSessionModel(sessionChanged: true)
        #expect(harness.created.realtime.count == 1)
        #expect(await harness.host.attachRequests == 1)
    }

    @Test("/voice on starts voice mode again after it stopped on its own")
    func voiceOnReplacesAControllerThatStoppedOnItsOwn() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: true, modelIdentifier: "live-a")
        await harness.session.handleCommand("/voice on")
        let live = try await Self.startedLive(harness, count: 1)
        await live.stopOnItsOwn()

        await harness.session.handleCommand("/voice on")

        _ = try await Self.startedLive(harness, count: 2)
        #expect(await harness.session.isOptedOut == false)
        #expect(await harness.session.state.isOn)
        // The command did not read the stopped controller as a running one.
        #expect(await harness.host.systemMessages.contains { $0.hasPrefix("Voice: already on") } == false)
    }

    @Test("Another live model replaces live voice that stopped on its own")
    func anotherLiveModelReplacesAControllerThatStoppedOnItsOwn() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: true, modelIdentifier: "live-a")
        await harness.session.handleCommand("/voice on")
        let live = try await Self.startedLive(harness, count: 1)
        await live.stopOnItsOwn()

        await harness.host.setModelIdentifier("live-b")
        await harness.session.followSessionModel(sessionChanged: true)

        _ = try await Self.startedLive(harness, count: 2)
        #expect(await harness.session.isOptedOut == false)
    }

    @Test("A controller that stopped on its own is noticed on the model it ran on when the host changes")
    func aControllerThatStoppedOnItsOwnOptsOutOnItsOwnModel() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: true, modelIdentifier: "live-a")
        await harness.session.handleCommand("/voice on")
        let live = try await Self.startedLive(harness, count: 1)
        await live.stopOnItsOwn()

        // The same model in another window: still off.
        let sameModel = await FakeVoiceModeHost(usesRealtimeModel: true, modelIdentifier: "live-a")
        await harness.session.setHost(sameModel, announcingMessagesSince: .now)
        #expect(harness.created.realtime.count == 1)
        #expect(await harness.host.stops == 1)
        #expect(await sameModel.attachRequests == 0)

        // Another live model: it starts.
        let otherModel = await FakeVoiceModeHost(usesRealtimeModel: true, modelIdentifier: "live-b")
        await harness.session.setHost(otherModel, announcingMessagesSince: .now)
        _ = try await Self.startedLive(harness, count: 2)
        #expect(await otherModel.attachRequests == 1)
    }

    @Test("Switching host does not make voice mode opt out: only live voice that the switch stops restarts")
    func switchingHostIsNotAnOptOut() async throws {
        let harness = await Self.makeHarness(usesRealtimeModel: true, modelIdentifier: "live-a")
        await harness.session.handleCommand("/voice on")
        _ = try await Self.startedLive(harness, count: 1)
        let sameModel = await FakeVoiceModeHost(usesRealtimeModel: true, modelIdentifier: "live-a")

        await harness.session.setHost(sameModel, announcingMessagesSince: .now)

        #expect(await harness.session.isOptedOut == false)
        _ = try await Self.startedLive(harness, count: 2)
        #expect(await sameModel.attachRequests == 1)
    }

    /// The `count`th live controller the session created, once it started.
    static func startedLive(_ harness: Harness, count: Int) async throws -> FakeVoiceController {
        #expect(await waitUntil { harness.created.realtime.count == count })
        let controller = try #require(harness.created.realtime.last)
        #expect(await waitUntil { await controller.starts == 1 })
        return controller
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
        modelIdentifier: String? = nil,
        attach: FakeVoiceModeHost.Attach = .link,
        liveFactory: LiveFactory = .controller
    ) async -> Harness {
        let created = CreatedControllers()
        let host = await FakeVoiceModeHost(
            usesRealtimeModel: usesRealtimeModel,
            modelIdentifier: modelIdentifier,
            attach: attach
        )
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

        /// The controller stops by itself: an error. Nobody told it to, so it
        /// is no `stop()`.
        func stopOnItsOwn() {
            isActive = false
        }

        /// The controller pauses itself, as live voice does after a long
        /// inactivity: nobody told it to, so the session hears it only through
        /// the callback.
        func pauseOnItsOwn(_ message: String) async {
            isPaused = true
            await callbacks.autoPaused(message)
        }

        /// The report of a pause without the pause: it was resumed meanwhile.
        func reportAutoPause(_ message: String) async {
            await callbacks.autoPaused(message)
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
        private(set) var modelIdentifier: String?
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

        init(usesRealtimeModel: Bool, modelIdentifier: String? = nil, attach: Attach = .link) {
            self.usesRealtimeModel = usesRealtimeModel
            self.modelIdentifier = modelIdentifier
            self.attach = attach
        }

        func setUsesRealtimeModel(_ usesRealtimeModel: Bool) {
            self.usesRealtimeModel = usesRealtimeModel
        }

        func setModelIdentifier(_ modelIdentifier: String?) {
            self.modelIdentifier = modelIdentifier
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

        func voiceModeModelIdentifier() async -> String? {
            modelIdentifier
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
