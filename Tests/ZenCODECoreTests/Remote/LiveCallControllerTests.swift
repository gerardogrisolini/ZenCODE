//
//  LiveCallControllerTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 02/01/27.
//

import FeatureKit
import Foundation
import Synchronization
import Testing
@testable import ZenCODERuntime

/// The live call of a session, on media, calls, and a control channel that the
/// test scripts: nothing opens a microphone or reaches the network.
struct LiveCallControllerTests {
    // MARK: - Creation

    @Test("Without a feature that carries live calls, the user is told which one to install")
    func namesTheFeatureToInstall() async throws {
        try await ChatFixture.run { fixture in
            let callbacks = LiveCallReports().callbacks
            let creation = LiveCallController.creation(
                session: try fixture.makeController(),
                bundles: [],
                submitRequest: { _ in .started },
                callbacks: callbacks
            )
            guard case let .unavailable(message) = creation else {
                Issue.record("A call without media was created")
                return
            }
            #expect(message.contains("the GPT Live feature with `zen --setup`"))
        }
    }

    @Test("Only the confirmed share of the session itself is read")
    func readsTheConfirmedShare() async throws {
        let features = SwiftFeatureRuntime(features: [])
        let runtime: any ChatSessionManagementRuntime =
            AgentCoreSessionRunner(swiftFeatureRuntime: features, taskGraphStore: nil)
        let owner = SwiftFeatureScreenShare.Owner(executorID: UUID(), sessionID: "shared")
        let capture = try #require(features.screenShare.begin(owner: owner, awaitingStart: true))
        features.screenShare.receive(.event(FeaturePersistentEvent(
            event: SwiftFeatureScreenShare.frameEventName,
            attributes: [
                "captureID": capture.id.uuidString, "sequence": "7", "width": "768", "height": "432",
                "capturedAt": "2001-01-01T00:00:00Z", "contentType": SwiftFeatureScreenShare.jpegContentType
            ],
            data: SampleScreen.jpeg
        )))
        #expect(await runtime.sharedScreen(sessionID: "shared") == nil)
        #expect(features.screenShare.confirmStart(capture))
        #expect(await runtime.sharedScreen(sessionID: "shared") == LiveCallScreen(sequence: 7, jpeg: SampleScreen.jpeg))
        #expect(await runtime.sharedScreen(sessionID: "other") == nil)
    }

    // MARK: - Opening

    @Test("A call starts from the recent conversation, and the notice says what GPT-Live gets")
    func opensTheCall() async throws {
        let long = String(repeating: "è", count: 1_000)
        // The session is never read again: only the server names the model.
        let bench = LiveCallBench(transcript: [AgentRuntimeMessage(role: .system, content: "Hidden")]
            + (1...50).map { AgentRuntimeMessage(role: $0.isMultiple(of: 2) ? .assistant : .user, content: "\($0)") }
            + [AgentRuntimeMessage(role: .tool, content: "Hidden"), AgentRuntimeMessage(role: .user, content: long)],
            timing: .test(polling: .seconds(3_600)))
        await bench.start()
        let channel = try await bench.channel(0)
        channel.emit(.sessionStarted(model: "gpt-live-test"))
        #expect(await eventuallyHolds { bench.reports.notices.count == 1 })
        #expect(bench.reports.listening == [false, true])
        #expect(bench.media.offers == [true])

        let session = try #require(bench.calls.requests.first?.session)
        #expect(session.instructions == "Be brief.")
        #expect(session.initialItems.count == 40)
        #expect(session.initialItems.first == .init(role: .assistant, text: "12"))
        #expect(session.initialItems.last?.text.utf8.count == 1_499)
        let full = Array(repeating: AgentRuntimeMessage(role: .user, content: long), count: 40)
        #expect(LiveCallController.initialItems(transcript: full, spokenTurns: []).count == 8)

        let notice = try #require(bench.reports.notices.first)
        #expect(notice.contains("gpt-live-test") && notice.contains("sees the screen") && notice.contains("OpenAI"))
        let instructions = LiveCallController.instructions(projectName: "Demo", language: "Italian")
        #expect(instructions.contains("\"Demo\"") && instructions.contains("Speak Italian"))
        for rule in ["about the project or the computer", "about current facts", "every correction",
                     "request to stop it", "a question that ZenCODE asked", "until ZenCODE reports it",
                     "on the screen only"] {
            #expect(instructions.contains(rule))
        }
        #expect(await eventuallyHolds { channel.allNotes == [.commentary(LiveCallController.videoNote)] })
        await bench.controller.stop()
        #expect(!bench.media.isMicrophoneOpen)
        #expect(channel.isClosed)
    }

    @Test("The time to answer the permission request does not count, and the rest of the opening has a limit")
    func limitsTheOpening() async throws {
        let bench = LiveCallBench(timing: .test(opening: .milliseconds(20)), asksPermission: true, channelsOpen: false)
        await bench.start()
        #expect(await eventuallyHolds { bench.media.offers.count == 1 })
        try await Task.sleep(for: .milliseconds(60))
        #expect(bench.reports.failures.isEmpty)
        bench.media.grantPermission()
        #expect(await eventuallyHolds { bench.reports.failures.count == 1 })
        #expect(bench.reports.failures.first?.contains("not responding") == true)
        #expect(!bench.media.isMicrophoneOpen)
        #expect(await !bench.controller.isActive)
        #expect(try await bench.channel(0).isClosed)
    }

    @Test("A refused offer is made once more without video, and the later calls offer none")
    func fallsBackToACallWithoutVideo() async throws {
        let support = LiveCallVideoSupport()
        let bench = LiveCallBench(videoSupport: support, callFailures: [.http(status: 400, message: nil)])
        await bench.start()
        let channel = try await bench.channel(0)
        #expect(bench.media.offers == [true, false])
        bench.share(LiveCallScreen(sequence: 1, jpeg: SampleScreen.jpeg))
        #expect(await eventuallyHolds { !channel.notes.isEmpty })
        #expect(channel.allNotes == [
            .commentary(LiveCallController.noVideoNote), .commentary(LiveCallController.unseenSharingNote)
        ])
        #expect(bench.media.shown.isEmpty)
        #expect(bench.reports.notices.first?.contains("does not see your screen") == true)
        await bench.controller.stop()

        let later = LiveCallBench(videoSupport: support)
        await later.start()
        _ = try await later.channel(0)
        #expect(later.media.offers == [false])
        await later.controller.stop()
    }

    @Test("Stopping or pausing during the permission request never lets the microphone open", arguments: [true, false])
    func abandonsThePermissionRequest(pauses: Bool) async throws {
        let bench = LiveCallBench(asksPermission: true)
        await bench.start()
        #expect(await eventuallyHolds { bench.media.offers.count == 1 })
        if pauses {
            await bench.controller.setPaused(true)
        } else {
            await bench.controller.stop()
        }
        bench.media.grantPermission()
        #expect(!bench.media.isMicrophoneOpen)
        #expect(bench.calls.requests.isEmpty)
        #expect(bench.reports.failures.isEmpty)
        #expect(await bench.controller.isActive == pauses)
        await bench.controller.stop()
    }

    // MARK: - Session

    @Test("The images of the shared screen reach the call once each, and the model knows when they start and end")
    func showsTheSharedScreen() async throws {
        let bench = LiveCallBench()
        await bench.start()
        let channel = try await bench.channel(0)
        bench.share(LiveCallScreen(sequence: 1, jpeg: Data([1])))
        #expect(await eventuallyHolds { channel.notes.count == 1 })
        bench.share(LiveCallScreen(sequence: 2, jpeg: Data([2])))
        #expect(await eventuallyHolds { bench.media.shown.count == 2 })
        let reading = bench.readings
        #expect(await eventuallyHolds { bench.readings > reading + 2 })
        bench.share(nil)
        #expect(await eventuallyHolds { channel.notes.count == 2 })
        #expect(bench.media.shown == [Data([1]), Data([2]), nil])
        #expect(channel.notes == [
            .commentary(LiveCallController.sharingStartedNote), .commentary(LiveCallController.sharingEndedNote)
        ])
        await bench.controller.stop()
    }

    @Test("The call ends with a notice when Telegram drives the session")
    func endsWhenTelegramTakesOver() async throws {
        let bench = LiveCallBench()
        await bench.start()
        let channel = try await bench.channel(0)
        bench.session.withLock { $0?.isDrivenByTelegram = true }
        #expect(await eventuallyHolds { !bench.reports.failures.isEmpty })
        #expect(bench.reports.failures == [LiveCallController.telegramMessage])
        #expect(await !bench.controller.isActive)
        #expect(!bench.media.isMicrophoneOpen)
        #expect(channel.isClosed)
    }

    // MARK: - Conversation

    @Test("An interrupted answer is silent until it ends, or until no more of it arrives, and a result waits for that")
    func interruptsTheAnswer() async throws {
        let bench = LiveCallBench()
        await bench.start()
        let channel = try await bench.channel(0)
        await bench.controller.interruptPlayback()
        #expect(bench.media.playback.isEmpty)

        bench.media.emit(.speaking(true))
        #expect(await eventuallyHolds { bench.reports.speaking == [true] })
        await bench.controller.interruptPlayback()
        #expect(bench.media.playback == [false])
        #expect(bench.reports.speaking == [true, false])
        bench.controller.receive(.finalAnswer("Green"))
        let reading = bench.readings
        #expect(await eventuallyHolds { bench.readings > reading + 2 })
        #expect(channel.notes == [.commentary(LiveCallController.interruptionNote)])
        bench.media.emit(.speaking(false))
        channel.emit(.turnDone(.assistant, transcript: "Well"))
        #expect(await eventuallyHolds { channel.notes.count == 2 })
        #expect(channel.notes.last?.channel == .speakable)
        #expect(bench.media.playback == [false, true])
        await bench.controller.stop()

        let unfinished = LiveCallBench(timing: .test(silence: .milliseconds(20)))
        await unfinished.start()
        _ = try await unfinished.channel(0)
        unfinished.media.emit(.speaking(true))
        #expect(await eventuallyHolds { unfinished.reports.speaking == [true] })
        await unfinished.controller.interruptPlayback()
        #expect(await eventuallyHolds { unfinished.media.playback == [false, true] })
        await unfinished.controller.stop()
    }

    @Test("A problem of the server is shown once")
    func showsTheProblemsOfTheServer() async throws {
        let bench = LiveCallBench()
        await bench.start()
        let channel = try await bench.channel(0)
        channel.emit(.sessionStarted(model: nil))
        for event in [LiveCallSidebandEvent.error(message: nil, code: nil), .error(message: "Limit", code: "x"),
                      .error(message: "Limit", code: "x"), .delegationCreated(id: "d1", text: "Run the tests")] {
            channel.emit(event)
        }
        #expect(await eventuallyHolds { !channel.notes.isEmpty })
        #expect(bench.reports.notices.dropFirst() == [LiveCallController.problemMessage("Limit")])
        #expect(await bench.controller.isActive)
        await bench.controller.stop()
    }

    // MARK: - Requests

    @Test("Each delegation is one request, made after the one before it, with what was said since then")
    func passesTheRequestsOn() async throws {
        let bench = LiveCallBench()
        await bench.start()
        let channel = try await bench.channel(0)
        channel.emit(.turnDone(.user, transcript: "Is it green?"))
        channel.emit(.turnDone(.assistant, transcript: "I do not know."))
        // The model delegates before the user ended the turn.
        channel.emit(.transcriptAdded(.user, text: "Run all the tests, "))
        channel.emit(.transcriptAdded(.user, text: "no, one"))
        channel.emit(.delegationCreated(id: "d1", text: " "))
        channel.emit(.delegationCreated(id: "d1", text: "Again"))
        channel.emit(.transcriptAdded(.user, text: " and fast"))
        channel.emit(.turnDone(.user, transcript: "Run all the tests, no, one and fast"))
        channel.emit(.delegationCreated(id: "d2", text: "Be fast"))
        #expect(await eventuallyHolds { channel.notes.count == 2 })

        #expect(bench.session.requests.map(\.text) == ["Run all the tests, no, one", "Be fast"])
        #expect(!bench.session.requestsOverlapped)
        let instructions = bench.session.requests.map(\.turnInstruction)
        #expect(instructions.first?.contains("""
            User: Is it green?
            Voice assistant: I do not know.
            User: Run all the tests, no, one
            """) == true)
        #expect(instructions.first?.contains("the last correction counts") == true)
        #expect(instructions.first?.contains("at most three simple sentences") == true)
        #expect(instructions.last?.contains("User: and fast\n") == true)
        #expect(instructions.last?.contains("green") == false)
        await bench.controller.stop()
    }

    @Test("GPT-Live only knows that a request started, waits, or joined the running turn, and says a refusal")
    func tellsWhatBecameOfTheRequests() async throws {
        let bench = LiveCallBench(outcomes: [.started, .queued(position: 2), .forwarded, .refused(reason: "No model.")])
        await bench.start()
        let channel = try await bench.channel(0)
        for id in ["d1", "d2", "d3", "d4"] {
            channel.emit(.delegationCreated(id: id, text: "Work"))
        }
        #expect(await eventuallyHolds { channel.notes.count == 4 })
        #expect(channel.notes == [
            .init(text: LiveCallController.startedNote, channel: .commentary, delegationID: "d1"),
            .init(text: LiveCallController.queuedNote(position: 2), channel: .commentary, delegationID: "d2"),
            .init(text: LiveCallController.forwardedNote, channel: .commentary, delegationID: "d3"),
            .init(text: LiveCallController.refusedNote(reason: "No model."), channel: .speakable, delegationID: "d4")
        ])

        // One that waits may be refused before it starts: it is said, and no longer awaited.
        let queued = bench.session.requests[1]
        bench.controller.receive(.requestReturned(requestID: queued.id, outcome: .refused(reason: "Not now.")))
        bench.controller.receive(.turnStarted(requestID: queued.id))
        #expect(await eventuallyHolds { channel.notes.count == 6 })
        #expect(channel.notes.dropFirst(4) == [
            .init(text: LiveCallController.refusedNote(reason: "Not now."), channel: .speakable, delegationID: "d2"),
            .commentary(LiveCallController.turnStartedNote)
        ])
        await bench.controller.stop()
    }

    @Test("What a turn does answers the last delegation that it serves; without one it goes to the session of the call")
    func bindsTheResultsToTheirRequest() async throws {
        let bench = LiveCallBench(outcomes: [.queued(position: 1), .forwarded])
        await bench.start()
        let channel = try await bench.channel(0)
        bench.controller.receive(.turnStarted(requestID: nil))
        #expect(await eventuallyHolds { channel.notes.count == 1 })
        channel.emit(.delegationCreated(id: "d1", text: "Later"))
        #expect(await eventuallyHolds { channel.notes.count == 2 })
        let request = try #require(bench.session.requests.first)
        for event in [LiveCallSessionEvent.textBlock("Reading"), .consentPending(toolName: "local.exec"),
                      .finalAnswer("Typed"), .turnEnded(.completed), .operatorMessage("Hello"),
                      .turnStarted(requestID: request.id)] {
            bench.controller.receive(event)
        }
        #expect(await eventuallyHolds { channel.notes.count == 7 })
        channel.emit(.delegationCreated(id: "d2", text: "Also this"))
        #expect(await eventuallyHolds { channel.notes.count == 8 })
        for event in [LiveCallSessionEvent.finalAnswer("Both"), .turnEnded(.completed),
                      .turnStarted(requestID: nil), .turnEnded(.stoppedByUser),
                      .turnStarted(requestID: nil), .turnEnded(.failed(reason: "No network"))] {
            bench.controller.receive(event)
        }
        #expect(await eventuallyHolds { channel.notes.count == 13 })
        typealias Texts = LiveCallController
        #expect(channel.notes == [
            .commentary(Texts.turnStartedNote),
            .init(text: Texts.queuedNote(position: 1), channel: .commentary, delegationID: "d1"),
            .commentary("\(Texts.textBlockHeading)\nReading"),
            .speakable(Texts.consentNote(toolName: "local.exec")),
            .speakable("\(Texts.finalAnswerHeading)\nTyped"),
            .speakable("\(Texts.operatorMessageHeading)\nHello"),
            .init(text: Texts.startedNote, channel: .commentary, delegationID: "d1"),
            .init(text: Texts.forwardedNote, channel: .commentary, delegationID: "d2"),
            .init(text: "\(Texts.finalAnswerHeading)\nBoth", channel: .speakable, delegationID: "d2"),
            .commentary(Texts.turnStartedNote),
            .commentary(Texts.stoppedNote),
            .commentary(Texts.turnStartedNote),
            .speakable("\(Texts.failureHeading)\nNo network")
        ])
        await bench.controller.stop()
    }

    @Test("A turn that did not read a request it was handed does not answer it; the turn that runs it later does")
    func unbindsARequestThatWasNotRead() async throws {
        let bench = LiveCallBench(outcomes: [.forwarded])
        await bench.start()
        let channel = try await bench.channel(0)
        bench.controller.receive(.turnStarted(requestID: nil))
        channel.emit(.delegationCreated(id: "d1", text: "Also this"))
        #expect(await eventuallyHolds { channel.notes.count == 2 })
        let request = try #require(bench.session.requests.first)
        for event in [LiveCallSessionEvent.requestReturned(requestID: request.id, outcome: .queued(position: 1)),
                      .finalAnswer("Typed"), .turnEnded(.completed), .turnStarted(requestID: request.id)] {
            bench.controller.receive(event)
        }
        #expect(await eventuallyHolds { channel.notes.count == 5 })
        typealias Texts = LiveCallController
        #expect(channel.notes.dropFirst(2) == [
            .init(text: Texts.queuedNote(position: 1), channel: .commentary, delegationID: "d1"),
            .speakable("\(Texts.finalAnswerHeading)\nTyped"),
            .init(text: Texts.startedNote, channel: .commentary, delegationID: "d1")
        ])
        await bench.controller.stop()
    }

    @Test("A long text keeps its beginning and its end, and code stays on the screen")
    func fitsTheTexts() {
        let text = "Begin\n```swift\nlet hidden = 1\n```\n- ~~~\nhidden\n~~~\n"
            + String(repeating: "è", count: 4_000) + "\nEnd"
        let fitted = LiveCallController.fitted(text)
        #expect(fitted.utf8.count <= 4_000)
        #expect(fitted.hasPrefix("Begin\n[code on screen]\n[code on screen]\nè"))
        #expect(fitted.contains("è\n[The rest is on screen.]\nè"))
        #expect(fitted.hasSuffix("è\nEnd"))
        #expect(!fitted.contains("hidden"))
    }

    @Test("A result that comes while the call opens again is said by the next one, and nothing is said of a pause")
    func keepsTheResultsForTheNextCall() async throws {
        let bench = LiveCallBench()
        let controller = bench.controller
        await bench.start()
        let first = try await bench.channel(0)
        first.emit(.delegationCreated(id: "d1", text: "Work"))
        #expect(await eventuallyHolds { first.notes.count == 1 })
        controller.receive(.turnStarted(requestID: bench.session.requests.first?.id))

        bench.media.revokePermission()
        bench.media.emit(.connectionLost)
        #expect(await eventuallyHolds { bench.media.offers.count == 2 })
        controller.receive(.textBlock("Reading"))
        controller.receive(.finalAnswer("Done"))
        try await withDeadline { while await controller.turn?.isAnswered != true { await Task.yield() } }
        bench.media.grantPermission()
        let second = try await bench.channel(1)
        #expect(await eventuallyHolds { second.notes.count == 2 })
        #expect(second.notes == [
            .commentary(LiveCallController.workingNote),
            .speakable("\(LiveCallController.finalAnswerHeading)\nDone")
        ])

        await controller.setPaused(true)
        controller.receive(.operatorMessage("Hello"))
        controller.receive(.turnEnded(.completed))
        try await withDeadline { while await controller.turn != nil { await Task.yield() } }
        await controller.setPaused(false)
        let third = try await bench.channel(2)
        controller.receive(.operatorMessage("Back"))
        #expect(await eventuallyHolds { !third.notes.isEmpty })
        #expect(third.notes == [.speakable("\(LiveCallController.operatorMessageHeading)\nBack")])
        await controller.stop()
    }

    @Test("A text that the control channel does not take is sent later, and the call goes on")
    func sendsARefusedTextLater() async throws {
        let bench = LiveCallBench()
        await bench.start()
        let channel = try await bench.channel(0)
        #expect(await eventuallyHolds { !channel.allNotes.isEmpty })
        channel.refuseNextText(.queueFull)
        bench.controller.receive(.operatorMessage("Hello"))
        #expect(await eventuallyHolds { !channel.notes.isEmpty })
        #expect(channel.notes == [.speakable("\(LiveCallController.operatorMessageHeading)\nHello")])
        #expect(bench.media.offers.count == 1)
        await bench.controller.stop()
    }

    // MARK: - Pause

    @Test("Pausing releases the microphone, and resuming opens a call that knows what was said")
    func pausesAndResumes() async throws {
        let bench = LiveCallBench()
        await bench.start()
        let first = try await bench.channel(0)
        first.emit(.turnDone(.user, transcript: "Is it green?"))
        first.emit(.turnDone(.assistant, transcript: "Yes."))
        first.emit(.delegationCreated(id: "d1", text: ""))
        #expect(await eventuallyHolds { !first.notes.isEmpty })

        #expect(await bench.controller.setPaused(true))
        #expect(await !bench.controller.setPaused(true))
        #expect(!bench.media.isMicrophoneOpen)
        #expect(first.isClosed)

        #expect(await bench.controller.setPaused(false))
        _ = try await bench.channel(1)
        #expect(bench.media.isMicrophoneOpen)
        #expect(bench.reports.listening == [false, true, false, true])
        let spoken = try #require(bench.calls.requests.last?.session.initialItems.last)
        #expect(spoken.role == .developer)
        #expect(spoken.text.hasSuffix("\nUser: Is it green?\nYou: Yes."))
        await bench.controller.stop()
    }

    @Test("A call in which nobody speaks pauses itself, but not while the session works")
    func pausesWhenNobodySpeaks() async throws {
        let bench = LiveCallBench(timing: .test(idlePause: .milliseconds(1)), asksPermission: true)
        let controller = bench.controller
        await bench.start()
        controller.receive(.turnStarted(requestID: nil))
        try await withDeadline { while await controller.turn == nil { await Task.yield() } }
        bench.media.grantPermission()
        _ = try await bench.channel(0)
        let reading = bench.readings
        #expect(await eventuallyHolds { bench.readings > reading + 5 })
        #expect(bench.reports.autoPauses == 0)
        controller.receive(.turnEnded(.stoppedByUser))
        #expect(await eventuallyHolds { bench.reports.autoPauses == 1 })
        #expect(await bench.controller.isPaused)
        #expect(await bench.controller.isActive)
        #expect(!bench.media.isMicrophoneOpen)
        await bench.controller.stop()
    }

    // MARK: - Reopening

    @Test("A call that ends on its own is opened again three times in a row, then the controller fails")
    func opensAgain() async throws {
        let bench = LiveCallBench()
        await bench.start()
        try await bench.channel(0).emit(.ended(.failed(.signInExpired)))
        _ = try await bench.channel(1)
        bench.media.emit(.connectionLost)
        _ = try await bench.channel(2)
        bench.media.emit(.deviceChanged)
        _ = try await bench.channel(3)
        #expect(bench.reports.failures.isEmpty)
        bench.media.emit(.processEnded)
        #expect(await eventuallyHolds { bench.reports.failures.count == 1 })
        #expect(await !bench.controller.isActive)
        #expect(!bench.media.isMicrophoneOpen)
        #expect(bench.media.offers.count == 4)

        // Every one of these calls lasted long enough to start the count over.
        let stable = LiveCallBench(timing: .test(stability: .zero))
        await stable.start()
        for index in 0...LiveCallController.maximumReopenings {
            _ = try await stable.channel(index)
            stable.media.emit(.connectionLost)
        }
        _ = try await stable.channel(LiveCallController.maximumReopenings + 1)
        await stable.controller.stop()
    }

    @Test("Media that stop working while they send the screen are opened again without video")
    func opensAgainWithoutVideo() async throws {
        let bench = LiveCallBench()
        await bench.start()
        _ = try await bench.channel(0)
        bench.share(LiveCallScreen(sequence: 1, jpeg: SampleScreen.jpeg))
        #expect(await eventuallyHolds { bench.media.shown.count == 1 })
        bench.media.emit(.processEnded)
        _ = try await bench.channel(1)
        #expect(bench.media.offers == [true, false])
        #expect(!bench.videoSupport.isRefused)
        await bench.controller.stop()
    }

    @Test("A controller that is dropped without being stopped closes its call, also while it makes a request")
    func closesWhenReleased() async throws {
        var bench: LiveCallBench? = LiveCallBench(holdsRequests: true)
        await bench?.start()
        let channel = try #require(try await bench?.channel(0))
        let media = try #require(bench?.media)
        let session = try #require(bench?.session)
        channel.emit(.delegationCreated(id: "d1", text: "Work"))
        #expect(await eventuallyHolds { session.requests.count == 1 })
        bench = nil
        #expect(await eventuallyHolds { !media.isMicrophoneOpen && channel.isClosed })
        #expect(await eventuallyHolds { !session.isTakingRequest })
    }
}

// MARK: - Support

extension LiveCallController.Timing {
    /// The waits of the tests: those a test does not name never elapse, except
    /// the pace of the readings and the wait before a new call.
    fileprivate static func test(
        opening: Duration = .seconds(30),
        polling: Duration = .milliseconds(2),
        silence: Duration = .seconds(3_600),
        idlePause: Duration = .seconds(3_600),
        stability: Duration = .seconds(3_600)
    ) -> Self {
        Self(
            opening: opening,
            polling: polling,
            silence: silence,
            idlePause: idlePause,
            reopening: .zero,
            stability: stability
        )
    }
}

/// A controller with all that it works with.
private final class LiveCallBench: Sendable {
    let media: FakeLiveMedia
    let calls: FakeLiveCalls
    let reports = LiveCallReports()
    let videoSupport: LiveCallVideoSupport
    let session: SharedSession
    let controller: LiveCallController
    private let channels: FakeLiveChannels

    init(
        transcript: [AgentRuntimeMessage] = [],
        timing: LiveCallController.Timing = .test(),
        videoSupport: LiveCallVideoSupport = LiveCallVideoSupport(),
        callFailures: [LiveCallError] = [],
        asksPermission: Bool = false,
        channelsOpen: Bool = true,
        outcomes: [ChatSpokenRequestOutcome] = [],
        holdsRequests: Bool = false
    ) {
        let media = FakeLiveMedia(asksPermission: asksPermission)
        let calls = FakeLiveCalls(failures: callFailures)
        let channels = FakeLiveChannels(open: channelsOpen)
        let session = SharedSession(
            LiveCallSessionReading(transcript: transcript),
            outcomes: outcomes,
            holdsRequests: holdsRequests
        )
        self.media = media
        self.calls = calls
        self.channels = channels
        self.session = session
        self.videoSupport = videoSupport
        controller = LiveCallController(
            services: LiveCallController.Services(
                media: media,
                calls: calls,
                makeChannel: { _ in channels.make() },
                readSession: { session.read() },
                submitRequest: { await session.submit($0) }
            ),
            instructions: "Be brief.",
            videoSupport: videoSupport,
            timing: timing,
            callbacks: reports.callbacks
        )
    }

    /// How many times the session was read.
    var readings: Int { session.readings.withLock { $0 } }

    func start() async {
        await controller.start()
    }

    func share(_ screen: LiveCallScreen?) {
        session.withLock { $0?.screen = screen }
    }

    /// The control channel of the call `index`, once the call is open, or once
    /// it cannot be.
    func channel(_ index: Int) async throws -> FakeLiveChannel {
        #expect(await eventuallyHolds {
            reports.listening.filter { $0 }.count > index || !reports.failures.isEmpty
        })
        return try #require(channels.made.dropFirst(index).first)
    }
}

/// The session that the controller reads, and asks for work.
private final class SharedSession: Sendable {
    private struct Requests {
        var taken: [ChatSpokenRequest] = []
        var outcomes: [ChatSpokenRequestOutcome]
        var isTaking = false
        var overlapped = false
    }

    let readings = Mutex(0)
    private let reading: Mutex<LiveCallSessionReading?>
    private let state: Mutex<Requests>
    private let holdsRequests: Bool

    /// The first requests have `outcomes`, in order, and the later ones start.
    /// With `holdsRequests` the session takes none, until its caller is
    /// cancelled.
    init(_ reading: LiveCallSessionReading, outcomes: [ChatSpokenRequestOutcome], holdsRequests: Bool) {
        self.reading = Mutex(reading)
        state = Mutex(Requests(outcomes: outcomes))
        self.holdsRequests = holdsRequests
    }

    var requests: [ChatSpokenRequest] { state.withLock { $0.taken } }
    var isTakingRequest: Bool { state.withLock { $0.isTaking } }
    /// Whether a request was made before the session took the one before it.
    var requestsOverlapped: Bool { state.withLock { $0.overlapped } }

    func submit(_ request: ChatSpokenRequest) async -> ChatSpokenRequestOutcome {
        state.withLock { state in
            state.taken.append(request)
            state.overlapped = state.overlapped || state.isTaking
            state.isTaking = true
        }
        if holdsRequests {
            try? await Task.sleep(for: .seconds(3_600))
        }
        for _ in 0..<10 {
            await Task.yield()
        }
        return state.withLock { state in
            state.isTaking = false
            return state.outcomes.isEmpty ? .started : state.outcomes.removeFirst()
        }
    }

    func read() -> LiveCallSessionReading? {
        readings.withLock { $0 += 1 }
        return reading.withLock { $0 }
    }

    func withLock(_ body: (inout LiveCallSessionReading?) -> Void) {
        reading.withLock { body(&$0) }
    }
}

/// What the controller told its session.
private final class LiveCallReports: Sendable {
    private struct State {
        var notices: [String] = []
        var failures: [String] = []
        var speaking: [Bool] = []
        var listening: [Bool] = []
        var autoPauses = 0
    }

    private let state = Mutex(State())

    var notices: [String] { state.withLock { $0.notices } }
    var failures: [String] { state.withLock { $0.failures } }
    var speaking: [Bool] { state.withLock { $0.speaking } }
    var listening: [Bool] { state.withLock { $0.listening } }
    var autoPauses: Int { state.withLock { $0.autoPauses } }

    var callbacks: VoiceModeCallbacks {
        VoiceModeCallbacks(
            systemMessage: { text in self.state.withLock { $0.notices.append(text) } },
            failureMessage: { text in self.state.withLock { $0.failures.append(text) } },
            speakingChanged: { isSpeaking in self.state.withLock { $0.speaking.append(isSpeaking) } },
            listeningChanged: { isListening in self.state.withLock { $0.listening.append(isListening) } },
            autoPaused: { _ in self.state.withLock { $0.autoPauses += 1 } }
        )
    }
}

/// Media whose permission request, like the real one, is not ended by the
/// cancellation of the offer: only closing them keeps the microphone off.
private final class FakeLiveMedia: LiveCallMedia {
    private struct State {
        var offers: [Bool] = []
        var shown: [Data?] = []
        var playback: [Bool] = []
        var isMicrophoneOpen = false
        var hasPermission: Bool
        /// Advanced by every offer and every closing.
        var generation = 0
        var onEvent: (@Sendable (LiveCallMediaEvent) -> Void)?
    }

    private let state: Mutex<State>

    init(asksPermission: Bool) {
        state = Mutex(State(hasPermission: !asksPermission))
    }

    /// Whether each offer had video.
    var offers: [Bool] { state.withLock { $0.offers } }
    var shown: [Data?] { state.withLock { $0.shown } }
    var playback: [Bool] { state.withLock { $0.playback } }
    var isMicrophoneOpen: Bool { state.withLock { $0.isMicrophoneOpen } }

    func grantPermission() {
        state.withLock { $0.hasPermission = true }
    }

    /// The next offer waits for the permission again.
    func revokePermission() {
        state.withLock { $0.hasPermission = false }
    }

    func emit(_ event: LiveCallMediaEvent) {
        state.withLock { $0.onEvent }?(event)
    }

    func offer(
        video: Bool,
        onEvent: @escaping @Sendable (LiveCallMediaEvent) -> Void
    ) async throws -> String {
        let generation = state.withLock { state in
            state.offers.append(video)
            state.generation += 1
            state.onEvent = onEvent
            return state.generation
        }
        while true {
            let isOpen = try state.withLock { state in
                guard state.generation == generation else {
                    throw LiveCallMediaError.unavailable
                }
                state.isMicrophoneOpen = state.hasPermission
                return state.hasPermission
            }
            if isOpen {
                return "offer"
            }
            // Cancelled or not, the request stays on the screen.
            try? await Task.sleep(for: .milliseconds(1))
            await Task.yield()
        }
    }

    func answer(_: String) async throws -> Bool {
        try state.withLock { state in
            guard state.isMicrophoneOpen else {
                throw LiveCallMediaError.unavailable
            }
            return state.offers.last == true
        }
    }

    func show(_ jpeg: Data?) async throws {
        state.withLock { $0.shown.append(jpeg) }
    }

    func setPlayback(enabled: Bool) async throws {
        state.withLock { $0.playback.append(enabled) }
    }

    func close() async {
        state.withLock { state in
            state.generation += 1
            state.isMicrophoneOpen = false
        }
    }
}

private final class FakeLiveCalls: LiveCallCreating {
    struct Request: Sendable {
        let offer: String
        let session: LiveCallSessionConfiguration
    }

    private let state: Mutex<(requests: [Request], failures: [LiveCallError])>

    /// The first calls fail with `failures`, in order.
    init(failures: [LiveCallError]) {
        state = Mutex(([], failures))
    }

    var requests: [Request] { state.withLock { $0.requests } }

    func createCall(sdpOffer: String, session: LiveCallSessionConfiguration) async throws -> LiveCall {
        try state.withLock { state in
            state.requests.append(Request(offer: sdpOffer, session: session))
            if !state.failures.isEmpty {
                throw state.failures.removeFirst()
            }
            return LiveCall(id: "rtc_\(state.requests.count)", sdpAnswer: "answer")
        }
    }
}

private final class FakeLiveChannels: Sendable {
    private let channels = Mutex([FakeLiveChannel]())
    private let open: Bool

    init(open: Bool) {
        self.open = open
    }

    var made: [FakeLiveChannel] { channels.withLock { $0 } }

    func make() -> FakeLiveChannel {
        let channel = FakeLiveChannel(opens: open)
        channels.withLock { $0.append(channel) }
        return channel
    }
}

private final class FakeLiveChannel: LiveCallControlChannel {
    struct Note: Equatable, Sendable {
        let text: String
        let channel: LiveCallTextChannel
        let delegationID: String?

        static func commentary(_ text: String) -> Note {
            Note(text: text, channel: .commentary, delegationID: nil)
        }

        static func speakable(_ text: String) -> Note {
            Note(text: text, channel: .speakable, delegationID: nil)
        }
    }

    let events: AsyncStream<LiveCallSidebandEvent>
    private let continuation: AsyncStream<LiveCallSidebandEvent>.Continuation
    private let state = Mutex((notes: [Note](), refusal: LiveCallError?.none, isClosed: false))
    private let opens: Bool

    /// A channel that does not open waits until it is cancelled.
    init(opens: Bool) {
        self.opens = opens
        (events, continuation) = AsyncStream.makeStream()
    }

    var allNotes: [Note] { state.withLock { $0.notes } }
    /// Without the one that every call starts with, about its video.
    var notes: [Note] {
        allNotes.filter { ![LiveCallController.videoNote, LiveCallController.noVideoNote].contains($0.text) }
    }
    var isClosed: Bool { state.withLock { $0.isClosed } }

    func refuseNextText(_ error: LiveCallError) {
        state.withLock { $0.refusal = error }
    }

    func emit(_ event: LiveCallSidebandEvent) {
        continuation.yield(event)
    }

    func open() async throws {
        if !opens {
            try await Task.sleep(for: .seconds(3_600))
        }
    }

    func append(_ text: String, channel: LiveCallTextChannel, delegationID: String?) async throws {
        try state.withLock { state in
            guard !state.isClosed else {
                throw LiveCallError.channelClosed
            }
            if let refusal = state.refusal {
                state.refusal = nil
                throw refusal
            }
            state.notes.append(Note(text: text, channel: channel, delegationID: delegationID))
        }
    }

    func close() async {
        state.withLock { $0.isClosed = true }
    }
}
